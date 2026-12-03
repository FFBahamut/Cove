import Foundation

/// Makes a visualizer move with the music instead of sitting full. The
/// analyzer's levels sit on a wide decibel scale, and its auto-gain keeps the
/// loudest band near the top, so with any real mix nearly every bar is high
/// all the time and the visualizer reads as a block that merely fills its
/// space. Both the closed capsule and the open island's visualizer go
/// through this, each with its own `Tuning`.
///
/// Four stages, per frame:
///
/// 0. **Window.** Loud, mastered music puts nearly every band within a few
///    decibels of the loudest, so the bars differ by little and scaling them
///    down only gives a flat band. Each level is measured from a slow floor
///    that follows the quieter bars (the lower quartile) instead of from
///    zero, which brings the spectrum's shape back.
/// 1. **Body.** Each level goes through a power curve. When the song is
///    loud overall, the body is scaled down so the average bar rests around
///    `restingLevel`. Loud music is judged against itself, so the shape
///    across the bars is kept but no longer fills the space. Quiet music
///    isn't boosted.
/// 2. **Hits.** Per bar, a slow average (~0.7 s) stands for the sustained
///    sound; what rises above it (a kick, a snare, a new chord) is added on
///    top, and a kick from the beat detector lifts the bass bars (the
///    middle, for mirror-symmetric levels).
/// 3. **Fullness limit.** If the bars have stayed fuller than `fillCeiling`
///    on average over the last ~0.6 s (dense, loud music where something
///    is always hitting), everything is scaled down until they aren't. A
///    single hit still reaches the top; only *staying* full is prevented.
///
/// Rises show at once, falls take about a tenth of a second, so hits snap
/// up and drop back between them. Allocation-free after `init`; runs on the
/// main actor's render tick.
public struct LevelDynamics: Sendable {
    public struct Tuning: Sendable, Equatable {
        /// Levels are drawn through `level^curve`.
        public var curve: Float
        /// Where the average bar rests when the music is loud and steady.
        public var restingLevel: Float
        /// How much rising above the average adds, past a small threshold
        /// (ordinary flicker isn't a hit).
        public var onsetGain: Float
        public var onsetThreshold: Float
        /// How much a full kick lifts the bass bar (less further away).
        public var beatLift: Float
        /// The average bar height, over time, stays at or under this.
        public var fillCeiling: Float

        public init(
            curve: Float, restingLevel: Float, onsetGain: Float, onsetThreshold: Float,
            beatLift: Float, fillCeiling: Float
        ) {
            self.curve = curve
            self.restingLevel = restingLevel
            self.onsetGain = onsetGain
            self.onsetThreshold = onsetThreshold
            self.beatLift = beatLift
            self.fillCeiling = fillCeiling
        }

        /// The closed capsule: a thin strip, so mostly a line that jumps on
        /// hits.
        public static let capsule = Tuning(
            curve: 1.6, restingLevel: 0.22, onsetGain: 1.4, onsetThreshold: 0.05,
            beatLift: 0.3, fillCeiling: 0.22)
        /// The open island: more room, so more of the spectrum's shape, but
        /// still with headroom above it for the hits.
        public static let panel = Tuning(
            curve: 1.5, restingLevel: 0.3, onsetGain: 1.2, onsetThreshold: 0.05,
            beatLift: 0.22, fillCeiling: 0.32)
    }

    /// Time constants, seconds.
    public static let averageTime: Float = 0.7
    public static let releaseTime: Float = 0.1
    public static let loudnessAttack: Float = 0.3
    public static let loudnessRelease: Float = 1.5
    public static let fillTime: Float = 0.6

    /// The window's floor follows this quantile of the frame's levels...
    public static let floorQuantile: Float = 0.25
    /// ...scaled by this, so the quietest bars stay a little visible.
    public static let floorScale: Float = 0.9
    /// The floor rises slowly (a loud passage keeps its shape for a while)
    /// and falls quickly (a quiet passage shows at once).
    public static let floorRiseTime: Float = 1.5
    public static let floorFallTime: Float = 0.3

    public let tuning: Tuning
    public private(set) var output: [Float]
    private var average: [Float]
    private var target: [Float]
    private var raw: [Float]
    /// Scratch for the quantile (sorted in place, no allocation).
    private var sorted: [Float]
    private var floor: Float = 0
    /// Slow average of the frame's mean body (how loud the song is).
    private var loudness: Float = 0
    /// Slow average of the frame's mean target (how full the bars run).
    private var fill: Float = 0

    public init(count: Int, tuning: Tuning) {
        let n = max(count, 0)
        self.tuning = tuning
        output = Array(repeating: 0, count: n)
        average = Array(repeating: 0, count: n)
        target = Array(repeating: 0, count: n)
        raw = Array(repeating: 0, count: n)
        sorted = Array(repeating: 0, count: n)
    }

    public var count: Int { output.count }

    /// Feeds one frame of mirror-symmetric levels (`count` of them; extra or
    /// missing values are ignored / read as silence). NaN and out-of-range
    /// inputs are clamped; a bad `deltaTime` counts as one 60 Hz frame.
    public mutating func process(_ levels: UnsafeBufferPointer<Float>, beat: Float, deltaTime: Float) {
        let n = output.count
        guard n > 0 else { return }
        let dt = deltaTime.isFinite && deltaTime > 0 ? min(deltaTime, 0.25) : 1.0 / 60
        let kick = beat.isFinite ? min(max(beat, 0), 1) : 0
        let middle = Float(n - 1) / 2

        // Window: measure from a floor under the quieter bars.
        for i in 0..<n {
            let value = i < levels.count ? levels[i] : 0
            let level = value.isFinite ? min(max(value, 0), 1) : 0
            raw[i] = level
            sorted[i] = level
        }
        Self.insertionSort(&sorted)
        let quiet = sorted[min(Int(Float(n) * Self.floorQuantile), n - 1)]
        let floorTime = quiet > floor ? Self.floorRiseTime : Self.floorFallTime
        floor += (quiet - floor) * (1 - exp(-dt / floorTime))
        let base = min(max(floor * Self.floorScale, 0), 0.9)

        // Body, and how loud the song runs.
        var bodySum: Float = 0
        for i in 0..<n {
            let level = max(raw[i] - base, 0) / (1 - base)
            target[i] = level
            bodySum += pow(level, tuning.curve)
        }
        let bodyMean = bodySum / Float(n)
        let loudnessTime = bodyMean > loudness ? Self.loudnessAttack : Self.loudnessRelease
        loudness += (bodyMean - loudness) * (1 - exp(-dt / loudnessTime))
        let bodyGain = loudness > tuning.restingLevel ? tuning.restingLevel / loudness : 1

        // Hits on top.
        let follow = 1 - exp(-dt / Self.averageTime)
        var targetSum: Float = 0
        for i in 0..<n {
            let level = target[i]
            average[i] += (level - average[i]) * follow
            let onset = max(level - average[i] - tuning.onsetThreshold, 0)
            // 1 in the middle (bass, where the kick lives), 0.35 at the ends.
            let centred = middle > 0 ? 1 - abs(Float(i) - middle) / middle : 1
            // The kick lifts by how loud the bar really is, so it shows even
            // when the spectrum is flat.
            let lift = kick * tuning.beatLift * (0.35 + 0.65 * centred) * raw[i].squareRoot()
            let value = min(pow(level, tuning.curve) * bodyGain + onset * tuning.onsetGain + lift, 1)
            target[i] = value
            targetSum += value
        }

        // Never stay full.
        fill += (targetSum / Float(n) - fill) * (1 - exp(-dt / Self.fillTime))
        let fillGain = fill > tuning.fillCeiling ? tuning.fillCeiling / fill : 1

        let release = 1 - exp(-dt / Self.releaseTime)
        for i in 0..<n {
            let value = target[i] * fillGain
            if value >= output[i] {
                output[i] = value
            } else {
                output[i] -= (output[i] - value) * release
            }
        }
    }

    public mutating func process(_ levels: [Float], beat: Float, deltaTime: Float) {
        levels.withUnsafeBufferPointer { process($0, beat: beat, deltaTime: deltaTime) }
    }

    /// Scales everything towards silence (the pipeline's fade-out).
    public mutating func decay(factor: Float) {
        let f = factor.isFinite ? min(max(factor, 0), 1) : 0
        for i in output.indices {
            output[i] *= f
            average[i] *= f
        }
        loudness *= f
        fill *= f
        floor *= f
    }

    /// In place, ascending. The arrays are at most a few dozen long.
    private static func insertionSort(_ values: inout [Float]) {
        guard values.count > 1 else { return }
        for i in 1..<values.count {
            let value = values[i]
            var j = i - 1
            while j >= 0, values[j] > value {
                values[j + 1] = values[j]
                j -= 1
            }
            values[j + 1] = value
        }
    }
}

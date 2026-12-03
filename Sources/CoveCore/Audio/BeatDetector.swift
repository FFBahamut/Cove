import Foundation

/// Kick detector and tempo estimate.
///
/// Compares bass energy (lowest bands, roughly 60-210 Hz) against a running
/// mean and variance; a beat is a rising edge above both thresholds outside a
/// refractory window. Tempo is the median of recent beat intervals folded into
/// 70-180 BPM, and is only reported when the intervals agree.
public struct BeatDetector: Sendable {
    public struct Configuration: Sendable, Equatable {
        public var bassBands: Range<Int> = 0..<9
        public var sensitivity: Float = 1.45
        public var deviations: Float = 1.25
        public var minimumEnergy: Float = 2e-5
        public var refractory: TimeInterval = 0.28
        public var statisticsTimeConstant: TimeInterval = 1.2
        public var pulseTimeConstant: TimeInterval = 0.16
        public var warmUp: TimeInterval = 0.35
        public var tempoWindow: Int = 8
        public var resetAfterSilence: TimeInterval = 2.5
        public init() {}
    }

    public let configuration: Configuration
    /// Beat envelope: jumps towards 1 on a beat, decays exponentially.
    public private(set) var pulse: Float = 0
    /// Estimated tempo, 0 when unknown / unstable.
    public private(set) var bpm: Double = 0
    public private(set) var beatCount = 0

    private var mean: Float = 0
    private var variance: Float = 0
    private var previousEnergy: Float = 0
    private var elapsedSinceReset: TimeInterval = 0
    private var hasStatistics = false
    private var lastBeatTime: TimeInterval?
    private var intervals: [Double]
    private var intervalCount = 0
    private var intervalCursor = 0

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        intervals = Array(repeating: 0, count: max(configuration.tempoWindow, 2))
    }

    public mutating func reset() {
        pulse = 0
        bpm = 0
        mean = 0
        variance = 0
        previousEnergy = 0
        elapsedSinceReset = 0
        hasStatistics = false
        lastBeatTime = nil
        intervalCount = 0
        intervalCursor = 0
    }

    /// Bass energy: mean squared amplitude over the configured bands.
    public func bassEnergy(of amplitudes: UnsafeBufferPointer<Float>) -> Float {
        let lower = min(max(configuration.bassBands.lowerBound, 0), amplitudes.count)
        let upper = min(max(configuration.bassBands.upperBound, lower), amplitudes.count)
        guard upper > lower else { return 0 }
        var sum: Float = 0
        for i in lower..<upper {
            let a = amplitudes[i]
            if a.isFinite { sum += a * a }
        }
        let energy = sum / Float(upper - lower)
        return energy.isFinite ? energy : 0
    }

    /// Processes one analysis frame. Returns true when a beat fires.
    @discardableResult
    public mutating func process(amplitudes: UnsafeBufferPointer<Float>, deltaTime: TimeInterval, now: TimeInterval)
        -> Bool
    {
        process(energy: bassEnergy(of: amplitudes), deltaTime: deltaTime, now: now)
    }

    @discardableResult
    public mutating func process(amplitudes: [Float], deltaTime: TimeInterval, now: TimeInterval) -> Bool {
        amplitudes.withUnsafeBufferPointer { process(amplitudes: $0, deltaTime: deltaTime, now: now) }
    }

    /// Core detector on a precomputed bass energy.
    @discardableResult
    public mutating func process(energy rawEnergy: Float, deltaTime rawDelta: TimeInterval, now: TimeInterval) -> Bool {
        let dt = rawDelta.isFinite ? min(max(rawDelta, 0), 0.5) : 0
        let energy = rawEnergy.isFinite ? max(rawEnergy, 0) : 0
        elapsedSinceReset += dt
        // Seed the statistics with the first observation: starting from 0
        // would make any steady signal look like a beat during warm-up.
        if !hasStatistics {
            mean = energy
            variance = 0
            previousEnergy = energy
            hasStatistics = true
        }

        // Pulse decay.
        if dt > 0 {
            pulse *= Float(exp(-dt / configuration.pulseTimeConstant))
            if pulse < 1e-4 { pulse = 0 }
        }

        // Long silence -> forget tempo.
        if let last = lastBeatTime, now - last > configuration.resetAfterSilence {
            lastBeatTime = nil
            intervalCount = 0
            intervalCursor = 0
            bpm = 0
        }

        let deviation = variance > 0 ? variance.squareRoot() : 0
        let threshold = max(mean * configuration.sensitivity, mean + configuration.deviations * deviation)
        let rising = energy > previousEnergy
        let refractoryOver = lastBeatTime.map { now - $0 >= configuration.refractory } ?? true
        var isBeat = false
        if elapsedSinceReset >= configuration.warmUp,
            rising, refractoryOver,
            energy > configuration.minimumEnergy,
            energy > threshold
        {
            isBeat = true
            beatCount &+= 1
            let strength = threshold > 0 ? min(max(energy / threshold - 1, 0), 1) : 1
            pulse = max(pulse, 0.55 + 0.45 * strength)
            if let last = lastBeatTime {
                recordInterval(now - last)
            }
            lastBeatTime = now
        }

        // Running statistics (exponential, time-constant based).
        if dt > 0 {
            let alpha = Float(1 - exp(-dt / configuration.statisticsTimeConstant))
            let delta = energy - mean
            mean += alpha * delta
            variance = (1 - alpha) * (variance + alpha * delta * delta)
            if !mean.isFinite || !variance.isFinite {
                mean = 0
                variance = 0
            }
        }
        previousEnergy = energy
        return isBeat
    }

    private mutating func recordInterval(_ interval: Double) {
        guard interval.isFinite, interval >= 0.25, interval <= 2.0 else { return }
        intervals[intervalCursor] = interval
        intervalCursor = (intervalCursor + 1) % intervals.count
        intervalCount = min(intervalCount + 1, intervals.count)
        bpm = Self.estimateTempo(Array(intervals.prefix(intervalCount)))
    }

    /// Median-interval tempo folded into 70...180 BPM; 0 if fewer than 4
    /// intervals or fewer than 60 % of them within 12 % of the median.
    public static func estimateTempo(_ intervals: [Double]) -> Double {
        let valid = intervals.filter { $0.isFinite && $0 > 0 }
        guard valid.count >= 4 else { return 0 }
        let sorted = valid.sorted()
        let median =
            sorted.count % 2 == 1
            ? sorted[sorted.count / 2]
            : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        let agreeing = sorted.filter { abs($0 - median) <= 0.12 * median }
        guard Double(agreeing.count) >= 0.6 * Double(sorted.count) else { return 0 }
        let refined = agreeing.reduce(0, +) / Double(agreeing.count)
        var tempo = 60 / refined
        while tempo < 70 { tempo *= 2 }
        while tempo > 180 { tempo /= 2 }
        return tempo
    }
}

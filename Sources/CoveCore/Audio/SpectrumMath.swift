import Foundation

/// Tunables for the spectral pipeline. Defaults match the Cove spec:
/// 512-point FFT @ 48 kHz, 40 logarithmic bands from 60 Hz to 16 kHz.
public struct SpectrumConfiguration: Sendable, Equatable {
    public var fftSize: Int
    public var sampleRate: Double
    public var bandCount: Int
    public var minFrequency: Double
    public var maxFrequency: Double
    /// Smoothing coefficient used when a band rises (fast attack).
    public var attack: Float
    /// Smoothing coefficient used when a band falls (slow decay).
    public var decay: Float
    /// Level mapped to 0.0 (dBFS, after tilt).
    public var floorDecibels: Float
    /// Level mapped to 1.0 (dBFS, after tilt).
    public var ceilingDecibels: Float
    /// Spectral tilt compensating music's ~pink spectrum so treble bars move.
    public var tiltDecibelsPerOctave: Float
    /// Slide the floor/ceiling window down for quiet audio (`AutoGain`).
    public var autoGain: Bool

    public init(
        fftSize: Int = 512,
        sampleRate: Double = 48_000,
        bandCount: Int = 40,
        minFrequency: Double = 60,
        maxFrequency: Double = 16_000,
        attack: Float = 0.6,
        decay: Float = 0.14,
        floorDecibels: Float = -70,
        ceilingDecibels: Float = -10,
        tiltDecibelsPerOctave: Float = 3,
        autoGain: Bool = false
    ) {
        self.fftSize = fftSize
        self.sampleRate = sampleRate
        self.bandCount = bandCount
        self.minFrequency = minFrequency
        self.maxFrequency = maxFrequency
        self.attack = attack
        self.decay = decay
        self.floorDecibels = floorDecibels
        self.ceilingDecibels = ceilingDecibels
        self.tiltDecibelsPerOctave = tiltDecibelsPerOctave
        self.autoGain = autoGain
    }

    /// Hz per FFT bin.
    public var binWidth: Double { sampleRate / Double(fftSize) }

    /// Number of usable (non-redundant) bins of a real FFT.
    public var halfSize: Int { fftSize / 2 }

    public var isValid: Bool {
        fftSize >= 16
            && fftSize & (fftSize - 1) == 0
            && sampleRate > 0
            && bandCount > 0
            && minFrequency > 0
            && maxFrequency > minFrequency
            && maxFrequency <= sampleRate / 2
            && (0...1).contains(attack) && attack > 0
            && (0...1).contains(decay) && decay > 0
            && ceilingDecibels > floorDecibels
    }
}

/// Keeps the visualizer using its whole height whatever the level. A quiet
/// master, a song at 40 % in the player, or music that macOS turns down
/// while a call is on would otherwise only ever reach the lower half.
///
/// `boost` lowers the floor/ceiling window so the loudest band of recent
/// frames sits just under the top. Louder audio takes the boost back at
/// once (nothing pins at the top); quieter audio earns it slowly, so the
/// bars don't pump between beats. Silence freezes it: noise is never
/// blown up to fill the gap between songs.
public struct AutoGain: Sendable, Equatable {
    /// Most the window may slide down, dB.
    public static let maximumBoost: Float = 24
    /// Frames whose loudest band is below this count as silence.
    public static let silenceDecibels: Float = -66
    /// The peak is kept this far below the ceiling, dB.
    public static let headroom: Float = 4
    /// How fast the boost grows for quieter audio, dB per second.
    public static let release: Float = 6

    public private(set) var boost: Float = 0

    public init() {}

    public mutating func update(peakDecibels: Float, ceiling: Float, deltaTime: Float) {
        guard peakDecibels.isFinite, ceiling.isFinite, deltaTime.isFinite, deltaTime > 0,
            peakDecibels > Self.silenceDecibels
        else { return }
        let wanted = min(max(ceiling - Self.headroom - peakDecibels, 0), Self.maximumBoost)
        if wanted < boost {
            boost = wanted
        } else {
            boost = min(boost + Self.release * min(deltaTime, 0.5), wanted)
        }
    }

    public mutating func reset() {
        boost = 0
    }
}

/// Precomputed mapping from linear FFT bins onto logarithmic display bands.
public struct BandMapping: Sendable, Equatable {
    public struct Band: Sendable, Equatable {
        public let lowerFrequency: Double
        public let upperFrequency: Double
        /// Geometric centre frequency.
        public let centerFrequency: Double
        /// First FFT bin whose centre lies inside the band (>= 1, DC excluded).
        public let firstBin: Int
        /// Last FFT bin whose centre lies inside the band. When
        /// `lastBin < firstBin` the band is narrower than one bin and its level
        /// is linearly interpolated at `interpolationPosition`.
        public let lastBin: Int
        /// `centerFrequency / binWidth` (fractional bin index).
        public let interpolationPosition: Double
        /// Gain (dB) applied by the spectral tilt.
        public let tiltDecibels: Float

        public var containsWholeBin: Bool { lastBin >= firstBin }
    }

    public let bands: [Band]
    public let configuration: SpectrumConfiguration

    public init(configuration: SpectrumConfiguration) {
        self.configuration = configuration
        let count = max(configuration.bandCount, 1)
        let ratio = configuration.maxFrequency / configuration.minFrequency
        let binWidth = configuration.binWidth
        let lastUsableBin = max(configuration.halfSize - 1, 1)

        var result: [Band] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let lower = configuration.minFrequency * pow(ratio, Double(index) / Double(count))
            let upper = configuration.minFrequency * pow(ratio, Double(index + 1) / Double(count))
            let center = (lower * upper).squareRoot()
            let first = max(Int((lower / binWidth).rounded(.up)), 1)
            let last = min(Int((upper / binWidth).rounded(.up)) - 1, lastUsableBin)
            let tilt = Float(Double(configuration.tiltDecibelsPerOctave) * log2(center / 1_000))
            result.append(
                Band(
                    lowerFrequency: lower,
                    upperFrequency: upper,
                    centerFrequency: center,
                    firstBin: first,
                    lastBin: last,
                    interpolationPosition: center / binWidth,
                    tiltDecibels: tilt.isFinite ? tilt : 0
                ))
        }
        bands = result
    }

    /// Index of the logarithmic band containing `frequency`, or `nil` when the
    /// frequency is outside `minFrequency ..< maxFrequency` (or not finite).
    public func bandIndex(forFrequency frequency: Double) -> Int? {
        guard frequency.isFinite,
            frequency >= configuration.minFrequency,
            frequency < configuration.maxFrequency
        else { return nil }
        let ratio = configuration.maxFrequency / configuration.minFrequency
        let position = Double(bands.count) * log(frequency / configuration.minFrequency) / log(ratio)
        guard position.isFinite else { return nil }
        return min(max(Int(position.rounded(.down)), 0), bands.count - 1)
    }
}

/// Pure, allocation-free numeric helpers shared by the analyzer and the UI.
public enum SpectrumMath {
    /// Smallest amplitude considered (~ -180 dBFS). Prevents `log10(0) = -inf`.
    public static let amplitudeFloor: Float = 1e-9

    /// Replaces NaN/+/-Inf with silence and hard-clips to [-1, 1].
    @inlinable
    public static func sanitize(_ sample: Float) -> Float {
        guard sample.isFinite else { return 0 }
        return min(max(sample, -1), 1)
    }

    /// 20,log10(amplitude), guarded against 0, negatives, NaN and Inf.
    @inlinable
    public static func decibels(amplitude: Float) -> Float {
        guard amplitude.isFinite, amplitude > amplitudeFloor else {
            return 20 * log10(amplitudeFloor)
        }
        return 20 * log10(amplitude)
    }

    /// Linearly maps `decibels` from `[floor, ceiling]` onto `[0, 1]`.
    @inlinable
    public static func normalize(decibels: Float, floor: Float, ceiling: Float) -> Float {
        guard decibels.isFinite, ceiling > floor else { return 0 }
        let value = (decibels - floor) / (ceiling - floor)
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    /// Asymmetric exponential smoothing:
    /// `y[t] = α,x[t] + (1 - α),y[t-1]` with `α = attack` when rising and
    /// `α = decay` when falling. Output is clamped to `[0, 1]`, NaN-safe.
    @inlinable
    public static func smooth(previous: Float, target: Float, attack: Float, decay: Float) -> Float {
        let y0 = previous.isFinite ? previous : 0
        let x = target.isFinite ? min(max(target, 0), 1) : 0
        let alpha = x > y0 ? attack : decay
        let y = alpha * x + (1 - alpha) * y0
        guard y.isFinite else { return 0 }
        return min(max(y, 0), 1)
    }

    /// Lays `bands` (low -> high frequency) out as a mirror-symmetric bar row
    /// of `output.count` bars: bass in the centre, treble at both outer edges.
    /// Each half-bar takes the peak of the bands it covers. `output.count`
    /// should be even; for an odd count the unpaired last slot mirrors slot 0.
    public static func fillSymmetric(bands: UnsafeBufferPointer<Float>, into output: UnsafeMutableBufferPointer<Float>)
    {
        let outputCount = output.count
        guard outputCount > 0 else { return }
        guard bands.count > 0 else {
            for i in 0..<outputCount { output[i] = 0 }
            return
        }
        let half = max(outputCount / 2, 1)
        for k in 0..<half {
            let lo = k * bands.count / half
            let hi = max((k + 1) * bands.count / half, lo + 1)
            let value = min(peak(of: bands, from: lo, to: hi), 1)
            let left = half - 1 - k
            let right = half + k
            if left >= 0 && left < outputCount { output[left] = value }
            if right < outputCount { output[right] = value }
        }
        if outputCount == 1 {
            output[0] = min(peak(of: bands, from: 0, to: bands.count), 1)
        } else if outputCount % 2 == 1 {
            // Odd count: the unpaired last slot mirrors the outermost left bar.
            output[outputCount - 1] = output[0]
        }
    }

    /// Collapses `bands` into `output.count` contiguous groups (peak per group)
    /// - used for the 32 px ambient mini-equalizer.
    public static func fillGroups(bands: UnsafeBufferPointer<Float>, into output: UnsafeMutableBufferPointer<Float>) {
        let groups = output.count
        guard groups > 0 else { return }
        guard bands.count > 0 else {
            for i in 0..<groups { output[i] = 0 }
            return
        }
        for g in 0..<groups {
            let lo = g * bands.count / groups
            let hi = max((g + 1) * bands.count / groups, lo + 1)
            output[g] = min(peak(of: bands, from: lo, to: hi), 1)
        }
    }

    /// Largest finite value in `bands[lo..<min(hi, count)]`, at least 0.
    @inline(__always)
    private static func peak(of bands: UnsafeBufferPointer<Float>, from lo: Int, to hi: Int) -> Float {
        var peak: Float = 0
        var b = lo
        while b < min(hi, bands.count) {
            let v = bands[b]
            if v.isFinite && v > peak { peak = v }
            b += 1
        }
        return peak
    }

    /// Peak-hold "afterglow": each peak jumps up to its value instantly, holds
    /// for `holdTime`, then falls with constant acceleration (`gravity`, in
    /// full-scale units per second^2) - the classic hardware-meter feel.
    /// `holds` / `velocities` are per-bar scratch state owned by the caller.
    /// Non-finite inputs are treated as 0; outputs stay within [0, 1].
    public static func updatePeaks(
        values: UnsafeBufferPointer<Float>,
        peaks: UnsafeMutableBufferPointer<Float>,
        holds: UnsafeMutableBufferPointer<Float>,
        velocities: UnsafeMutableBufferPointer<Float>,
        deltaTime: Float,
        holdTime: Float = 0.35,
        gravity: Float = 2.4
    ) {
        let count = min(values.count, peaks.count, holds.count, velocities.count)
        let dt = deltaTime.isFinite ? min(max(deltaTime, 0), 0.25) : 0
        for i in 0..<count {
            let raw = values[i]
            let value = raw.isFinite ? min(max(raw, 0), 1) : 0
            var peak = peaks[i].isFinite ? peaks[i] : 0
            if value >= peak {
                peak = value
                holds[i] = holdTime
                velocities[i] = 0
            } else if holds[i] > 0 {
                holds[i] = max(holds[i] - dt, 0)
            } else {
                velocities[i] += gravity * dt
                peak = max(peak - velocities[i] * dt, value)
            }
            peaks[i] = min(max(peak, 0), 1)
        }
    }
}

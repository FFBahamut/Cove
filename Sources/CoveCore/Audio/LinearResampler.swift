/// Streaming linear-interpolation resampler for the capture path: Core Audio
/// taps deliver audio at the output device's rate (44.1, 48, 96 kHz...),
/// while the analyzer's band layout assumes `outputRate`.
///
/// Linear interpolation is plenty for a visualizer (it only ever sees band
/// energies). Real-time safe: no allocation, no locks. Output is identical
/// however the input is split into blocks.
public struct LinearResampler: Sendable {
    public let inputRate: Double
    public let outputRate: Double
    /// Input samples advanced per output sample.
    private let step: Double
    /// Position of the next output sample, in input samples, relative to
    /// the first sample of the next block. -1 means "at `previous`".
    private var position: Double = 0
    /// Last sample of the previous block.
    private var previous: Float = 0

    public init(inputRate: Double, outputRate: Double) {
        let input = inputRate > 0 && inputRate.isFinite ? inputRate : outputRate
        self.inputRate = input
        self.outputRate = outputRate
        step = input / outputRate
    }

    public var isPassthrough: Bool { inputRate == outputRate }

    /// Most output samples one call can produce for `inputCount` samples.
    public func maximumOutput(forInput inputCount: Int) -> Int {
        Int((Double(inputCount) / step).rounded(.up)) + 1
    }

    /// Resamples `count` input samples into `output`, returning how many
    /// were written. Stops early (dropping the rest of this block) if
    /// `capacity` runs out; size it with `maximumOutput(forInput:)`.
    public mutating func process(
        _ input: UnsafePointer<Float>, count: Int,
        into output: UnsafeMutablePointer<Float>, capacity: Int
    ) -> Int {
        guard count > 0, capacity > 0 else { return 0 }
        if isPassthrough {
            let n = min(count, capacity)
            output.update(from: input, count: n)
            previous = input[count - 1]
            return n
        }
        var written = 0
        let last = Double(count - 1)
        // Interpolate between x[i] and x[i + 1], where x[-1] is `previous`.
        while position < last && written < capacity {
            let base = position.rounded(.down)
            let index = Int(base)
            let fraction = Float(position - base)
            let a = index < 0 ? previous : input[index]
            let b = input[index + 1]
            output[written] = a + (b - a) * fraction
            written += 1
            position += step
        }
        if written == capacity && position < last {
            // Out of room: skip the rest of the block but stay in phase.
            let skipped = ((last - position) / step).rounded(.up)
            position += skipped * step
        }
        position -= Double(count)
        previous = input[count - 1]
        return written
    }

    public mutating func reset() {
        position = 0
        previous = 0
    }
}

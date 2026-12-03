import Foundation

/// Fake music for the "Simulated Test Signal" mode - handy when Screen
/// Recording isn't granted. Only used when picked, and the UI says "Simulated"
/// while it's on.
///
/// 120 BPM kick, a walking bass, an A-major pad and 16th-note hats, peaking at
/// 0.8. Phases wrap at 2π so long sessions don't drift; no allocation after
/// `init`.
public final class TestSignalGenerator {
    public let sampleRate: Double
    public let maxFrameCount: Int

    private let buffer: UnsafeMutablePointer<Float>
    private var frameIndex: Int64 = 0
    private var kickPhase: Double = 0
    private var bassPhase: Double = 0
    private var padPhases: (Double, Double, Double) = (0, 0, 0)
    private var noiseState: UInt32 = 0x1234_5678

    private static let twoPi = 2 * Double.pi
    private static let bassNotes: [Double] = [55.0, 65.41, 73.42, 82.41]  // A1 C2 D2 E2
    private static let padFrequencies: (Double, Double, Double) = (440.0, 554.37, 659.25)

    public init(sampleRate: Double = 48_000, maxFrameCount: Int = 4_096) {
        self.sampleRate = max(sampleRate, 1)
        self.maxFrameCount = max(maxFrameCount, 1)
        buffer = .allocate(capacity: self.maxFrameCount)
        buffer.initialize(repeating: 0, count: self.maxFrameCount)
    }

    deinit {
        buffer.deinitialize(count: maxFrameCount)
        buffer.deallocate()
    }

    /// Renders `frameCount` mono frames (clamped to `maxFrameCount`).
    /// The returned buffer is valid until the next `render` call.
    public func render(frameCount: Int) -> UnsafeBufferPointer<Float> {
        let count = min(max(frameCount, 0), maxFrameCount)
        let beatLength = sampleRate * 0.5  // 120 BPM
        let sixteenth = beatLength / 4
        for i in 0..<count {
            let t = Double(frameIndex)
            let beatPosition = t.truncatingRemainder(dividingBy: beatLength) / sampleRate
            let sixteenthPosition = t.truncatingRemainder(dividingBy: sixteenth) / sampleRate
            let bar = Int((t / (beatLength * 4)).rounded(.down)) % Self.bassNotes.count

            // Kick: pitch-dropping sine with fast exponential decay.
            let kickFrequency = 55.0 + 90.0 * exp(-beatPosition * 30)
            kickPhase = Self.advance(kickPhase, frequency: kickFrequency, sampleRate: sampleRate)
            let kick = sin(kickPhase) * exp(-beatPosition * 9) * 0.45

            // Bass: one note per bar, gently pumped by the kick.
            bassPhase = Self.advance(bassPhase, frequency: Self.bassNotes[bar], sampleRate: sampleRate)
            let bass = sin(bassPhase) * 0.16 * (1 - 0.6 * exp(-beatPosition * 6))

            // Pad: soft triad.
            padPhases.0 = Self.advance(padPhases.0, frequency: Self.padFrequencies.0, sampleRate: sampleRate)
            padPhases.1 = Self.advance(padPhases.1, frequency: Self.padFrequencies.1, sampleRate: sampleRate)
            padPhases.2 = Self.advance(padPhases.2, frequency: Self.padFrequencies.2, sampleRate: sampleRate)
            let pad = (sin(padPhases.0) + sin(padPhases.1) + sin(padPhases.2)) * 0.035

            // Hi-hat: xorshift white noise with a very short envelope.
            noiseState ^= noiseState << 13
            noiseState ^= noiseState >> 17
            noiseState ^= noiseState << 5
            let noise = Double(Int32(bitPattern: noiseState)) / Double(Int32.max)
            let hat = noise * exp(-sixteenthPosition * 220) * 0.07

            let sample = kick + bass + pad + hat
            buffer[i] = Float(min(max(sample, -0.8), 0.8))
            frameIndex &+= 1
        }
        return UnsafeBufferPointer(start: buffer, count: count)
    }

    @inline(__always)
    private static func advance(_ phase: Double, frequency: Double, sampleRate: Double) -> Double {
        let next = phase + twoPi * frequency / sampleRate
        return next >= twoPi ? next - twoPi : next
    }
}

import Foundation
import Testing

@testable import CoveCore

// Tests for the linear resampler: pitch, length, block splits and phase.
extension CoveSuite {
    struct LinearResamplerTests {
        static func sine(frequency: Double, rate: Double, count: Int) -> [Float] {
            (0..<count).map { Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
        }

        static func run(_ resampler: inout LinearResampler, _ input: [Float], chunks: [Int]) -> [Float] {
            var output: [Float] = []
            var offset = 0
            var chunkIndex = 0
            while offset < input.count {
                let n = min(chunks[chunkIndex % chunks.count], input.count - offset)
                chunkIndex += 1
                var buffer = [Float](repeating: 0, count: resampler.maximumOutput(forInput: n))
                let written = input.withUnsafeBufferPointer { source in
                    buffer.withUnsafeMutableBufferPointer { destination in
                        resampler.process(
                            source.baseAddress! + offset, count: n,
                            into: destination.baseAddress!, capacity: destination.count)
                    }
                }
                output += buffer.prefix(written)
                offset += n
            }
            return output
        }

        /// Zero crossings per second of a resampled sine = 2 x frequency.
        static func measuredFrequency(_ samples: [Float], rate: Double) -> Double {
            var crossings = 0
            for i in 1..<samples.count where (samples[i - 1] < 0) != (samples[i] < 0) {
                crossings += 1
            }
            return Double(crossings) / 2 / (Double(samples.count) / rate)
        }

        @Test(arguments: [44_100.0, 48_000.0, 88_200.0, 96_000.0, 22_050.0])
        func testKeepsPitchAndLength(inputRate: Double) {
            var resampler = LinearResampler(inputRate: inputRate, outputRate: 48_000)
            let input = Self.sine(frequency: 1_000, rate: inputRate, count: Int(inputRate))  // 1 s
            let output = Self.run(&resampler, input, chunks: [512])
            XCTAssertEqual(Double(output.count), 48_000, accuracy: 2, "one second in, one second out")
            XCTAssertEqual(Self.measuredFrequency(output, rate: 48_000), 1_000, accuracy: 2)
        }

        @Test func testBlockSplitDoesNotChangeOutput() {
            let input = Self.sine(frequency: 3_317, rate: 44_100, count: 20_000)
            var whole = LinearResampler(inputRate: 44_100, outputRate: 48_000)
            var pieces = LinearResampler(inputRate: 44_100, outputRate: 48_000)
            let a = Self.run(&whole, input, chunks: [20_000])
            let b = Self.run(&pieces, input, chunks: [1, 7, 512, 3, 470, 1_024, 2])
            XCTAssertEqual(a.count, b.count)
            for i in 0..<min(a.count, b.count) {
                XCTAssertEqual(a[i], b[i], accuracy: 1e-6, "sample \(i)")
            }
        }

        @Test func testInterpolatesBetweenSamples() {
            var resampler = LinearResampler(inputRate: 2, outputRate: 4)  // 2x upsample
            let output = Self.run(&resampler, [0, 1, 2, 3], chunks: [4])
            XCTAssertEqual(output, [0, 0.5, 1, 1.5, 2, 2.5])
        }

        @Test func testPassthroughCopies() {
            var resampler = LinearResampler(inputRate: 48_000, outputRate: 48_000)
            XCTAssertTrue(resampler.isPassthrough)
            let input: [Float] = [0.1, -0.2, 0.3]
            XCTAssertEqual(Self.run(&resampler, input, chunks: [2]), input)
        }

        @Test func testSmallCapacityStaysInPhase() {
            let input = Self.sine(frequency: 440, rate: 44_100, count: 4_410)
            var limited = LinearResampler(inputRate: 44_100, outputRate: 48_000)
            var buffer = [Float](repeating: 0, count: 16)
            let written = input.withUnsafeBufferPointer { source in
                buffer.withUnsafeMutableBufferPointer {
                    limited.process(source.baseAddress!, count: 2_000, into: $0.baseAddress!, capacity: 16)
                }
            }
            XCTAssertEqual(written, 16)
            // The next block continues where an unlimited resampler would.
            var reference = LinearResampler(inputRate: 44_100, outputRate: 48_000)
            let full = Self.run(&reference, input, chunks: [2_000, 2_410])
            let rest = Self.run(&limited, Array(input[2_000...]), chunks: [2_410])
            let fullRest = Array(full.suffix(rest.count))
            for i in 0..<rest.count {
                XCTAssertEqual(rest[i], fullRest[i], accuracy: 1e-5)
            }
        }

        @Test func testBadInputRateFallsBackToPassthrough() {
            XCTAssertTrue(LinearResampler(inputRate: 0, outputRate: 48_000).isPassthrough)
            XCTAssertTrue(LinearResampler(inputRate: .nan, outputRate: 48_000).isPassthrough)
        }
    }
}

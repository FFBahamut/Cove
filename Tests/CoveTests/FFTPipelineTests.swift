import Foundation
import Testing

@testable import CoveCore

// Tests for the FFT pipeline: configuration, band mapping and where test tones land.
extension CoveSuite {
    struct FFTPipelineTests {
        private let sampleRate = 48_000.0
        private let fftSize = 512

        private func sine(frequency: Double, amplitude: Float, count: Int? = nil, phase: Double = 0.3) -> [Float] {
            let length = count ?? fftSize
            return (0..<length).map { i in
                amplitude * Float(sin(2 * Double.pi * frequency * Double(i) / sampleRate + phase))
            }
        }

        private func makeAnalyzer(_ configuration: SpectrumConfiguration = SpectrumConfiguration()) throws
            -> SpectrumAnalyzer
        {
            try SpectrumAnalyzer(configuration: configuration)
        }

        private func assertBounded(_ values: [Float], file: StaticString = #filePath, line: UInt = #line) {
            for (index, value) in values.enumerated() {
                XCTAssertTrue(value.isFinite, "value \(index) is not finite: \(value)", file: file, line: line)
                XCTAssertGreaterThanOrEqual(value, 0, "value \(index) below 0", file: file, line: line)
                XCTAssertLessThanOrEqual(value, 1, "value \(index) above 1", file: file, line: line)
            }
        }

        private func peakIndex(_ values: [Float]) -> Int {
            var best = 0
            for i in values.indices where values[i] > values[best] { best = i }
            return best
        }

        // MARK: - Configuration & mapping

        @Test func testDefaultConfigurationMatchesSpec() {
            let config = SpectrumConfiguration()
            XCTAssertEqual(config.fftSize, 512)
            XCTAssertEqual(config.sampleRate, 48_000)
            XCTAssertEqual(config.bandCount, 40)
            XCTAssertEqual(config.minFrequency, 60)
            XCTAssertEqual(config.maxFrequency, 16_000)
            XCTAssertEqual(config.binWidth, 93.75, accuracy: 1e-9)
            XCTAssertEqual(config.halfSize, 256)
            XCTAssertTrue(config.isValid)
            XCTAssertGreaterThan(config.attack, config.decay, "attack must be faster than decay")
        }

        @Test func testInvalidConfigurationThrows() {
            var notPowerOfTwo = SpectrumConfiguration()
            notPowerOfTwo.fftSize = 500
            XCTAssertFalse(notPowerOfTwo.isValid)
            XCTAssertThrowsError(try SpectrumAnalyzer(configuration: notPowerOfTwo)) { error in
                XCTAssertEqual(error as? SpectrumAnalyzerError, .invalidConfiguration)
            }

            var invertedRange = SpectrumConfiguration()
            invertedRange.minFrequency = 8_000
            invertedRange.maxFrequency = 100
            XCTAssertFalse(invertedRange.isValid)
            XCTAssertThrowsError(try SpectrumAnalyzer(configuration: invertedRange))
        }

        @Test func testBandMappingIsLogarithmicContiguousAndInRange() {
            let mapping = BandMapping(configuration: SpectrumConfiguration())
            XCTAssertEqual(mapping.bands.count, 40)
            XCTAssertEqual(mapping.bands.first!.lowerFrequency, 60, accuracy: 1e-6)
            XCTAssertEqual(mapping.bands.last!.upperFrequency, 16_000, accuracy: 1e-3)
            let ratio = mapping.bands[0].upperFrequency / mapping.bands[0].lowerFrequency
            for (index, band) in mapping.bands.enumerated() {
                XCTAssertEqual(
                    band.upperFrequency / band.lowerFrequency, ratio, accuracy: 1e-9, "band \(index) not log-spaced")
                XCTAssertGreaterThan(band.centerFrequency, band.lowerFrequency)
                XCTAssertLessThan(band.centerFrequency, band.upperFrequency)
                if index > 0 {
                    XCTAssertEqual(band.lowerFrequency, mapping.bands[index - 1].upperFrequency, accuracy: 1e-6)
                }
                if band.containsWholeBin {
                    XCTAssertGreaterThanOrEqual(band.firstBin, 1, "DC bin must never be used")
                    XCTAssertLessThanOrEqual(band.lastBin, 255)
                } else {
                    XCTAssertGreaterThanOrEqual(band.interpolationPosition, 0)
                    XCTAssertLessThanOrEqual(band.interpolationPosition, 255)
                }
            }
            // Low bands are narrower than a bin (interpolated), high bands are not.
            XCTAssertFalse(mapping.bands[0].containsWholeBin)
            XCTAssertTrue(mapping.bands[39].containsWholeBin)
        }

        @Test func testBandIndexForFrequency() {
            let mapping = BandMapping(configuration: SpectrumConfiguration())
            XCTAssertNil(mapping.bandIndex(forFrequency: 20))
            XCTAssertNil(mapping.bandIndex(forFrequency: 20_000))
            XCTAssertEqual(mapping.bandIndex(forFrequency: 60), 0)
            XCTAssertEqual(mapping.bandIndex(forFrequency: 1_000), 20)
            XCTAssertEqual(mapping.bandIndex(forFrequency: 15_999), 39)
        }

        // MARK: - Sine placement (expected bars computed with an independent NumPy model)

        private func assertSine(
            _ frequency: Double, expectedBand: Int, file: StaticString = #filePath, line: UInt = #line
        ) throws {
            let analyzer = try makeAnalyzer()
            analyzer.process(sine(frequency: frequency, amplitude: 0.5))
            let raw = analyzer.bandAmplitudes
            let peak = peakIndex(raw)
            XCTAssertLessThanOrEqual(
                abs(peak - expectedBand), 1,
                "\(frequency) Hz peaked in band \(peak), expected \(expectedBand)±1",
                file: file, line: line)
            // Hann-windowed peak amplitude of a 0.5 sine ~ 0.46-0.5.
            XCTAssertGreaterThan(raw[peak], 0.3, file: file, line: line)
            XCTAssertLessThan(raw[peak], 0.55, file: file, line: line)
            // Above ~1 kHz the bands span several bins, so bands far from the
            // peak must be >= 30 dB down (Hann sidelobe bound). Below that the
            // 93.75 Hz bin resolution makes neighbouring bass bands share bins.
            if frequency >= 1_000 {
                for (index, value) in raw.enumerated() where abs(index - peak) > 6 {
                    XCTAssertLessThan(
                        value, raw[peak] * 0.0316, "band \(index) leaked for \(frequency) Hz", file: file, line: line)
                }
            }
            assertBounded(analyzer.bands, file: file, line: line)
            XCTAssertGreaterThan(
                analyzer.bands[peak], 0.4, "normalized peak should be clearly visible", file: file, line: line)
        }

        @Test func testSine120HzLandsInBassBand() throws {
            try assertSine(120, expectedBand: 3)
        }

        @Test func testSine1kHzLandsInMidBand() throws {
            try assertSine(1_000, expectedBand: 20)
        }

        @Test func testSine8kHzLandsInTrebleBand() throws {
            try assertSine(8_000, expectedBand: 35)
        }

        @Test func testAdditionalReferenceFrequencies() throws {
            try assertSine(440, expectedBand: 14)
            try assertSine(3_000, expectedBand: 28)
            try assertSine(15_000, expectedBand: 39)
        }

        @Test func testPeakBandIsMonotonicInFrequency() throws {
            var previous = -1
            for frequency in [150.0, 300, 600, 1_200, 2_400, 4_800, 9_600] {
                let analyzer = try makeAnalyzer()
                analyzer.process(sine(frequency: frequency, amplitude: 0.5))
                let peak = peakIndex(analyzer.bandAmplitudes)
                XCTAssertGreaterThan(peak, previous, "\(frequency) Hz")
                previous = peak
            }
        }

        // MARK: - Edge cases

        @Test func testSilenceProducesZeroBandsAndRMS() throws {
            let analyzer = try makeAnalyzer()
            for _ in 0..<5 { analyzer.process([Float](repeating: 0, count: fftSize)) }
            XCTAssertEqual(analyzer.rms, 0)
            XCTAssertTrue(analyzer.bandAmplitudes.allSatisfy { $0 == 0 })
            XCTAssertTrue(analyzer.bands.allSatisfy { $0 == 0 })
        }

        @Test func testNaNAndInfinityInputIsSanitized() throws {
            let analyzer = try makeAnalyzer()
            var samples = sine(frequency: 1_000, amplitude: 0.5)
            for i in stride(from: 0, to: samples.count, by: 7) { samples[i] = .nan }
            for i in stride(from: 3, to: samples.count, by: 11) { samples[i] = .infinity }
            for i in stride(from: 5, to: samples.count, by: 13) { samples[i] = -.infinity }
            samples[1] = .signalingNaN
            for _ in 0..<4 { analyzer.process(samples) }
            assertBounded(analyzer.bands)
            XCTAssertTrue(analyzer.bandAmplitudes.allSatisfy { $0.isFinite && $0 >= 0 })
            XCTAssertTrue(analyzer.rms.isFinite)
            XCTAssertLessThanOrEqual(analyzer.rms, 1)
        }

        @Test func testAllNaNInputBehavesLikeSilence() throws {
            let analyzer = try makeAnalyzer()
            analyzer.process([Float](repeating: .nan, count: fftSize))
            XCTAssertEqual(analyzer.rms, 0)
            XCTAssertTrue(analyzer.bands.allSatisfy { $0 == 0 })
        }

        @Test func testClippedAndOverRangeInputStaysBounded() throws {
            let analyzer = try makeAnalyzer()
            // +/-40 full scale square wave: hard-clipped to +/-1 by sanitize.
            let square = (0..<fftSize).map { i -> Float in (i / 24) % 2 == 0 ? 40 : -40 }
            for _ in 0..<10 { analyzer.process(square) }
            assertBounded(analyzer.bands)
            XCTAssertLessThanOrEqual(analyzer.rms, 1)
            XCTAssertGreaterThan(analyzer.rms, 0.9)
            XCTAssertTrue(analyzer.bandAmplitudes.allSatisfy { $0.isFinite })
        }

        @Test func testFullScaleWhiteNoiseStaysBounded() throws {
            let analyzer = try makeAnalyzer()
            var generator = SplitMix64(seed: 0xC0FFEE)
            for _ in 0..<20 {
                let noise = (0..<fftSize).map { _ in Float(generator.nextUnit() * 2 - 1) }
                analyzer.process(noise)
                assertBounded(analyzer.bands)
            }
        }

        @Test func testDCOffsetIsIgnored() throws {
            let analyzer = try makeAnalyzer()
            analyzer.process([Float](repeating: 0.9, count: fftSize))
            // Hann leakage of pure DC only reaches bin 1 (93.75 Hz); bands well
            // above that must stay silent.
            for index in 10..<40 {
                XCTAssertLessThan(analyzer.bandAmplitudes[index], 1e-4, "band \(index)")
            }
        }

        @Test func testAsymmetricSmoothingAttacksFastDecaysSlowly() throws {
            let analyzer = try makeAnalyzer()
            let tone = sine(frequency: 1_000, amplitude: 0.5)
            analyzer.process(tone)
            let afterOneFrame = analyzer.bands[20]
            XCTAssertGreaterThan(afterOneFrame, 0.4, "attack (0.6) should reach >40% in one frame")

            for _ in 0..<20 { analyzer.process(tone) }
            let steady = analyzer.bands[20]
            XCTAssertGreaterThan(steady, afterOneFrame)

            analyzer.process([Float](repeating: 0, count: fftSize))
            let afterRelease = analyzer.bands[20]
            XCTAssertGreaterThan(afterRelease, steady * 0.8, "decay (0.14) must fall slowly")
            XCTAssertLessThan(afterRelease, steady)

            for _ in 0..<80 { analyzer.process([Float](repeating: 0, count: fftSize)) }
            XCTAssertLessThan(analyzer.bands[20], 0.01, "bars must eventually fall to zero")
        }

        @Test func testPushSilenceAndResetClearState() throws {
            let analyzer = try makeAnalyzer()
            analyzer.process(sine(frequency: 440, amplitude: 0.7))
            XCTAssertGreaterThan(analyzer.measureLevel(), 0.3)
            analyzer.pushSilence(count: fftSize)
            XCTAssertEqual(analyzer.measureLevel(), 0)
            analyzer.process(sine(frequency: 440, amplitude: 0.7))
            analyzer.reset()
            XCTAssertEqual(analyzer.rms, 0)
            XCTAssertTrue(analyzer.bands.allSatisfy { $0 == 0 })
            XCTAssertTrue(analyzer.bandAmplitudes.allSatisfy { $0 == 0 })
        }

        @Test func testSlidingWindowKeepsNewestSamples() throws {
            let analyzer = try makeAnalyzer()
            // Old loud tone followed by a full window of silence -> silent.
            analyzer.process(sine(frequency: 2_000, amplitude: 0.9, count: 2_048))
            analyzer.pushSilence(count: 100)
            analyzer.process([Float](repeating: 0, count: fftSize - 100))
            XCTAssertEqual(analyzer.rms, 0)
        }

        @Test func testRMSOfKnownSine() throws {
            let analyzer = try makeAnalyzer()
            // 375 Hz = exactly 4 cycles in 512 samples -> RMS = A/sqrt2 exactly.
            analyzer.process(sine(frequency: 375, amplitude: 0.8, phase: 0))
            XCTAssertEqual(analyzer.rms, 0.8 / 2.0.squareRoot().float, accuracy: 1e-3)
        }

        @Test func testPullFromRingBufferUsesNewestSamples() throws {
            let analyzer = try makeAnalyzer()
            let ring = SPSCRingBuffer(minimumCapacity: 4_096)
            let tone = sine(frequency: 1_000, amplitude: 0.5, count: 2_000)
            _ = tone.withUnsafeBufferPointer { ring.write($0) }
            XCTAssertEqual(analyzer.pull(from: ring), fftSize)
            XCTAssertEqual(ring.availableToRead, 0)
            XCTAssertEqual(analyzer.pull(from: ring), 0)
            analyzer.analyze()
            XCTAssertEqual(peakIndex(analyzer.bandAmplitudes), 20, accuracy: 1)
        }

        @Test func testTestSignalGeneratorIsBoundedAndNonSilent() throws {
            let generator = TestSignalGenerator(sampleRate: sampleRate, maxFrameCount: 1_024)
            let analyzer = try makeAnalyzer()
            var peak: Float = 0
            for _ in 0..<200 {
                let block = generator.render(frameCount: 800)
                XCTAssertEqual(block.count, 800)
                for sample in block {
                    XCTAssertTrue(sample.isFinite)
                    peak = max(peak, abs(sample))
                }
                analyzer.push(block)
                analyzer.analyze()
                assertBounded(analyzer.bands)
            }
            XCTAssertLessThanOrEqual(peak, 0.8 + 1e-5)
            XCTAssertGreaterThan(peak, 0.05)
            // Oversized requests are clamped, never overrun.
            XCTAssertLessThanOrEqual(generator.render(frameCount: 10_000).count, 1_024)
            XCTAssertEqual(generator.render(frameCount: 0).count, 0)
        }

        // MARK: - Math helpers

        @Test func testSpectrumMathGuards() {
            XCTAssertEqual(SpectrumMath.sanitize(.nan), 0)
            XCTAssertEqual(SpectrumMath.sanitize(.infinity), 0)
            XCTAssertEqual(SpectrumMath.sanitize(3), 1)
            XCTAssertEqual(SpectrumMath.sanitize(-3), -1)

            let floorDB = 20 * log10(SpectrumMath.amplitudeFloor)
            XCTAssertEqual(SpectrumMath.decibels(amplitude: 0), floorDB)
            XCTAssertEqual(SpectrumMath.decibels(amplitude: -1), floorDB)
            XCTAssertEqual(SpectrumMath.decibels(amplitude: .nan), floorDB)
            XCTAssertEqual(SpectrumMath.decibels(amplitude: 1), 0, accuracy: 1e-6)
            XCTAssertTrue(SpectrumMath.decibels(amplitude: 0).isFinite)

            XCTAssertEqual(SpectrumMath.normalize(decibels: -70, floor: -70, ceiling: -10), 0)
            XCTAssertEqual(SpectrumMath.normalize(decibels: -10, floor: -70, ceiling: -10), 1)
            XCTAssertEqual(SpectrumMath.normalize(decibels: -40, floor: -70, ceiling: -10), 0.5, accuracy: 1e-6)
            XCTAssertEqual(SpectrumMath.normalize(decibels: 50, floor: -70, ceiling: -10), 1)
            XCTAssertEqual(SpectrumMath.normalize(decibels: -.infinity, floor: -70, ceiling: -10), 0)
            XCTAssertEqual(
                SpectrumMath.normalize(decibels: -20, floor: -10, ceiling: -10), 0, "zero range → no division by zero")

            XCTAssertEqual(SpectrumMath.smooth(previous: .nan, target: 1, attack: 0.5, decay: 0.1), 0.5, accuracy: 1e-6)
            XCTAssertEqual(
                SpectrumMath.smooth(previous: 0.5, target: .nan, attack: 0.5, decay: 0.1), 0.45, accuracy: 1e-6)
            XCTAssertEqual(SpectrumMath.smooth(previous: 0, target: 5, attack: 1, decay: 0.1), 1)
        }

        @Test func testSymmetricLayoutPutsBassInCentre() {
            let bands = (0..<40).map { Float($0) / 39 }  // rising with frequency
            let bars = SpectrumMath.symmetricLayout(of: bands, barCount: 40)
            XCTAssertEqual(bars.count, 40)
            for i in 0..<20 {
                XCTAssertEqual(bars[19 - i], bars[20 + i], "bars must mirror around the centre")
            }
            XCTAssertLessThan(bars[19], bars[0], "centre (bass) must be lower than edges (treble) for rising input")
            XCTAssertEqual(SpectrumMath.symmetricLayout(of: bands, barCount: 0), [])
            XCTAssertEqual(SpectrumMath.symmetricLayout(of: [], barCount: 4), [0, 0, 0, 0])
            XCTAssertEqual(SpectrumMath.symmetricLayout(of: [0.2, 0.9], barCount: 1), [0.9])
            let odd = SpectrumMath.symmetricLayout(of: bands, barCount: 5)
            XCTAssertEqual(odd.count, 5)
            XCTAssertEqual(odd[4], odd[0])
            XCTAssertEqual(SpectrumMath.symmetricLayout(of: [.nan, 2, 0.5], barCount: 6).max(), 1)
        }

        @Test func testFillGroups() {
            let bands: [Float] = [0.1, 0.4, 0.2, 0.9, 0.3, 0.0, 0.7, 0.6]
            var out = [Float](repeating: -1, count: 4)
            bands.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { SpectrumMath.fillGroups(bands: src, into: $0) }
            }
            XCTAssertEqual(out, [0.4, 0.9, 0.3, 0.7])
        }
    }
}

extension Double {
    fileprivate var float: Float { Float(self) }
}

/// Deterministic PRNG so the noise test is reproducible.
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
}

extension SpectrumMath {
    /// Array wrapper around `fillSymmetric` for tests.
    static func symmetricLayout(of bands: [Float], barCount: Int) -> [Float] {
        var output = [Float](repeating: 0, count: max(barCount, 0))
        bands.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                fillSymmetric(bands: src, into: dst)
            }
        }
        return output
    }
}

import CCove
import Dispatch
import Foundation
import Testing

@testable import CoveCore

// Tests for the live audio chain: ring buffer to analyzer to bars, overflow recovery.
extension CoveSuite {
    /// Real-time, multi-threaded end-to-end runs of the audio path exactly as the
    /// app wires it: a producer thread (standing in for the ScreenCaptureKit
    /// callback) writes 10 ms chunks into the lock-free SPSC ring buffer, while
    /// the consumer pulls the newest window and analyzes it at 60 Hz.
    struct LivePipelineTests {
        private static let sampleRate = 48_000.0

        /// Generates a sine (or silence) in real time on a background thread.
        private final class Producer: @unchecked Sendable {
            private let ring: SPSCRingBuffer
            private let frequency: Double
            private let amplitude: Float
            private let stopFlag = UnsafeMutablePointer<Int64>.allocate(capacity: 1)
            private let written = UnsafeMutablePointer<Int64>.allocate(capacity: 1)
            private let group = DispatchGroup()

            init(ring: SPSCRingBuffer, frequency: Double, amplitude: Float) {
                self.ring = ring
                self.frequency = frequency
                self.amplitude = amplitude
                stopFlag.initialize(to: 0)
                written.initialize(to: 0)
            }

            deinit {
                stopFlag.deallocate()
                written.deallocate()
            }

            var samplesWritten: Int64 { cove_atomic_load_acquire(written) }

            func start(chunk: Int = 480, period: useconds_t = 10_000) {
                DispatchQueue.global(qos: .userInteractive).async(group: group) { [self] in
                    run(chunk: chunk, period: period)
                }
            }

            /// The producer loop (background thread). The chunk buffer is
            /// allocated once up front: the loop itself allocates nothing.
            private func run(chunk: Int, period: useconds_t) {
                let buffer = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
                defer { buffer.deallocate() }
                var phase = 0.0
                let step = 2 * Double.pi * frequency / LivePipelineTests.sampleRate
                while cove_atomic_load_acquire(stopFlag) == 0 {
                    for i in 0..<chunk {
                        buffer[i] = amplitude * Float(sin(phase))
                        phase += step
                        if phase > 2 * Double.pi { phase -= 2 * Double.pi }
                    }
                    let accepted = ring.write(buffer, count: chunk)
                    _ = cove_atomic_fetch_add_relaxed(written, Int64(accepted))
                    usleep(period)
                }
            }

            func stop() {
                cove_atomic_store_release(stopFlag, 1)
                _ = group.wait(timeout: .now() + 5)
            }
        }

        /// Runs the 60 Hz consumer loop for `seconds`, returning per-frame
        /// analysis cost (ms) and the count of frames that received samples.
        private func consume(_ analyzer: SpectrumAnalyzer, ring: SPSCRingBuffer, seconds: Double) -> (
            costs: [Double], fed: Int
        ) {
            var costs: [Double] = []
            var fed = 0
            let frames = Int(seconds * 60)
            for _ in 0..<frames {
                let start = SelfCPUMeter.monotonicNanoseconds()
                let received = analyzer.pull(from: ring)
                if received == 0 { analyzer.pushSilence(count: analyzer.configuration.fftSize) } else { fed += 1 }
                analyzer.analyze()
                costs.append(Double(SelfCPUMeter.monotonicNanoseconds() - start) / 1_000_000)
                usleep(16_600)
            }
            return (costs, fed)
        }

        /// Synchronizes on sample count rather than wall-clock sleeps so CI VMs
        /// and sanitizers never inject false silence mid-signal when a background
        /// producer thread is preempted.
        private func waitAndConsume(
            _ analyzer: SpectrumAnalyzer, ring: SPSCRingBuffer, producer: Producer,
            targetSamples: Int64, timeoutSeconds: Double = 10
        ) -> (costs: [Double], fed: Int) {
            var costs: [Double] = []
            var fed = 0
            let deadline = SelfCPUMeter.monotonicNanoseconds() + UInt64(timeoutSeconds * 1_000_000_000)
            while producer.samplesWritten < targetSamples && SelfCPUMeter.monotonicNanoseconds() < deadline {
                let received = analyzer.pull(from: ring)
                if received > 0 {
                    fed += 1
                    let start = SelfCPUMeter.monotonicNanoseconds()
                    analyzer.analyze()
                    costs.append(Double(SelfCPUMeter.monotonicNanoseconds() - start) / 1_000_000)
                } else {
                    usleep(2_000)
                }
            }
            producer.stop()
            while analyzer.pull(from: ring) > 0 {
                fed += 1
                let start = SelfCPUMeter.monotonicNanoseconds()
                analyzer.analyze()
                costs.append(Double(SelfCPUMeter.monotonicNanoseconds() - start) / 1_000_000)
            }
            return (costs, fed)
        }

        private func feedSilence(_ analyzer: SpectrumAnalyzer, frames: Int = 90) {
            for _ in 0..<frames {
                analyzer.pushSilence(count: analyzer.configuration.fftSize)
                analyzer.analyze()
            }
        }

        private static func argmax(_ values: [Float]) -> Int {
            values.indices.max { values[$0] < values[$1] } ?? 0
        }

        @Test func testLiveSineIsDetectedInTheRightBarThenDecaysOnSilence() throws {
            let ring = SPSCRingBuffer(minimumCapacity: 32_768)
            let analyzer = try SpectrumAnalyzer()
            let producer = Producer(ring: ring, frequency: 1_000, amplitude: 0.5)
            producer.start()

            let live: (costs: [Double], fed: Int)
            if TestEnvironment.enforceStrictHostBudgets {
                live = consume(analyzer, ring: ring, seconds: 1.0)
                producer.stop()
                XCTAssertGreaterThan(producer.samplesWritten, 30_000, "producer kept up in real time")
                XCTAssertGreaterThan(live.fed, 40, "most frames received fresh audio")
            } else {
                live = waitAndConsume(analyzer, ring: ring, producer: producer, targetSamples: 24_000)
                XCTAssertGreaterThan(producer.samplesWritten, 20_000, "producer delivered full sine buffer")
                XCTAssertGreaterThan(live.fed, 0, "consumer pulled live audio frames")
            }

            let bands = analyzer.bands
            XCTAssertTrue(bands.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            // Peak location is defined on the raw (pre-tilt, pre-normalization)
            // amplitudes: a -6 dBFS pure tone saturates neighbouring display
            // bands at 1.0, so argmax of `bands` would be ambiguous.
            let peak = Self.argmax(analyzer.bandAmplitudes)
            print(
                "[live] 1 kHz → peak band \(peak), raw \(String(format: "%.3f", analyzer.bandAmplitudes[peak])), display \(String(format: "%.2f", bands[peak])), rms \(String(format: "%.3f", analyzer.rms))"
            )
            XCTAssertEqual(peak, 20, "1 kHz must land in band 20 (numpy-verified binning)")
            XCTAssertEqual(
                analyzer.bandAmplitudes[peak], 0.5, accuracy: 0.08, "amplitude calibration: 0.5 sine reads ≈ 0.5")
            XCTAssertGreaterThan(bands[peak], 0.9)
            XCTAssertGreaterThan(analyzer.rms, 0.3, "0.5-amplitude sine has RMS ≈ 0.354")
            XCTAssertLessThan(bands[2], 0.3, "far-away bass band stays low")

            // Source stops (SCK sends nothing during silence): bars must decay.
            if TestEnvironment.enforceStrictHostBudgets {
                let silent = consume(analyzer, ring: ring, seconds: 1.5)
                XCTAssertLessThanOrEqual(silent.fed, 2, "at most the chunk(s) written just before the producer stopped")
            } else {
                feedSilence(analyzer, frames: 90)
            }
            XCTAssertLessThan(analyzer.bands.max() ?? 1, 0.05, "bars decay instead of freezing")
            XCTAssertLessThan(analyzer.rms, 0.0035, "below the app's activity threshold → Ambient can fall back")

            let all = live.costs
            if !all.isEmpty {
                let sorted = all.sorted()
                let p50 = sorted[sorted.count / 2]
                let p99 = sorted[Int(Double(sorted.count) * 0.99)]
                print(
                    "[perf] analyze frame: p50 \(String(format: "%.3f", p50)) ms, p99 \(String(format: "%.3f", p99)) ms (60 Hz budget 16.6 ms)"
                )
                if TestEnvironment.runningUnderSanitizer {
                    print("[skip] LivePipelineTests frame-cost check skipped under \(TestEnvironment.sanitizerName)")
                } else {
                    XCTAssertLessThan(
                        p50, TestEnvironment.scaledBudget(4),
                        "a frame must cost a small fraction of the 16.6 ms budget")
                }
            }
        }

        @Test func testSweepAcrossFrequenciesMovesThePeakMonotonically() throws {
            var peaks: [Int] = []
            for frequency in [120.0, 440, 1_000, 3_000, 8_000, 15_000] {
                let ring = SPSCRingBuffer(minimumCapacity: 32_768)
                let analyzer = try SpectrumAnalyzer()
                let producer = Producer(ring: ring, frequency: frequency, amplitude: 0.5)
                producer.start()
                if TestEnvironment.enforceStrictHostBudgets {
                    _ = consume(analyzer, ring: ring, seconds: 0.4)
                    producer.stop()
                } else {
                    _ = waitAndConsume(analyzer, ring: ring, producer: producer, targetSamples: 19_200)
                }
                peaks.append(Self.argmax(analyzer.bandAmplitudes))
            }
            print("[live] sweep peaks: \(peaks)")
            XCTAssertEqual(peaks, [3, 14, 20, 28, 35, 39], "matches the numpy reference binning")
        }

        @Test func testStalledConsumerOverflowNeverBlocksAndRecovers() throws {
            // The consumer stalls (main thread busy) while the producer floods a
            // small ring: writes must drop (never block the real-time thread),
            // and once the consumer resumes, fresh audio wins within a few frames.
            let ring = SPSCRingBuffer(minimumCapacity: 4_096)
            let analyzer = try SpectrumAnalyzer()
            let low = Producer(ring: ring, frequency: 200, amplitude: 0.5)
            let floodStart = SelfCPUMeter.monotonicNanoseconds()
            low.start(chunk: 1_024, period: 1_000)
            if TestEnvironment.enforceStrictHostBudgets {
                usleep(150_000)
            } else {
                let waitDeadline = floodStart + 5_000_000_000
                while ring.droppedSampleCount == 0 && SelfCPUMeter.monotonicNanoseconds() < waitDeadline {
                    usleep(5_000)
                }
            }
            low.stop()
            let floodMs = Double(SelfCPUMeter.monotonicNanoseconds() - floodStart) / 1_000_000
            XCTAssertGreaterThan(ring.droppedSampleCount, 0, "overflow drops samples instead of blocking")
            if TestEnvironment.runningUnderSanitizer {
                print("[skip] LivePipelineTests flood-timing check skipped under \(TestEnvironment.sanitizerName)")
            } else if TestEnvironment.enforceStrictHostBudgets {
                XCTAssertLessThan(floodMs, 1_000, "producer never stalled on a full ring")
            } else {
                XCTAssertLessThan(floodMs, 5_000, "producer overflowed without stalling on CI")
            }

            let high = Producer(ring: ring, frequency: 8_000, amplitude: 0.5)
            high.start()
            if TestEnvironment.enforceStrictHostBudgets {
                _ = consume(analyzer, ring: ring, seconds: 0.4)
                high.stop()
            } else {
                _ = waitAndConsume(analyzer, ring: ring, producer: high, targetSamples: 19_200)
            }
            let peak = Self.argmax(analyzer.bandAmplitudes)
            XCTAssertEqual(peak, 35, "after resuming, the newest (8 kHz) audio is shown, not stale 200 Hz data")
        }

        @Test func testTestSignalGeneratorDrivesAllBarsLive() throws {
            let generator = TestSignalGenerator(sampleRate: Self.sampleRate, maxFrameCount: 4_096)
            let analyzer = try SpectrumAnalyzer()
            var everActive = [Bool](repeating: false, count: analyzer.configuration.bandCount)
            for _ in 0..<180 {  // 3 s of 60 Hz frames
                analyzer.push(generator.render(frameCount: 800))
                analyzer.analyze()
                for (i, value) in analyzer.bands.enumerated() where value > 0.2 { everActive[i] = true }
            }
            let activeCount = everActive.filter { $0 }.count
            print("[live] simulated signal lit \(activeCount)/\(everActive.count) bands")
            XCTAssertGreaterThan(
                activeCount, everActive.count / 2, "the Simulated Test Signal must animate most of the spectrum")
            XCTAssertTrue(analyzer.bands.allSatisfy { $0.isFinite })
        }
    }
}

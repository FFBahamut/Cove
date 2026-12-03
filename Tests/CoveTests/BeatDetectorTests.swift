import Foundation
import Testing

@testable import CoveCore

// Tests for beat detection: tempo on real drum loops, no false beats, refractory window.
extension CoveSuite {
    struct BeatDetectorTests {
        /// Synthesises a drum loop (pitched-down kick + hi-hat noise + a sustained
        /// pad) and runs it through the real analyzer at 60 Hz, exactly like the app.
        private func runLoop(bpm: Double, seconds: Double, padAmplitude: Float = 0.15) throws -> (
            detector: BeatDetector, expectedBeats: Int
        ) {
            let rate = 48_000.0
            let analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration())
            var detector = BeatDetector()
            let perTick = Int(rate / 60)
            var buffer = [Float](repeating: 0, count: perTick)
            let beatPeriod = 60 / bpm
            var noise: UInt32 = 0x1234_5678
            var sample = 0
            let ticks = Int(seconds * 60)
            for tick in 0..<ticks {
                for i in 0..<perTick {
                    let t = Double(sample) / rate
                    let sinceBeat = t.truncatingRemainder(dividingBy: beatPeriod)
                    let kickFrequency = 50 + 70 * exp(-sinceBeat / 0.03)
                    let kick = 0.8 * exp(-sinceBeat / 0.09) * sin(2 * .pi * kickFrequency * sinceBeat)
                    noise = noise &* 1_664_525 &+ 1_013_904_223
                    let hat = (Float(noise >> 8) / Float(1 << 24) - 0.5) * 0.06
                    let pad = padAmplitude * Float(sin(2 * .pi * 440 * t))
                    buffer[i] = Float(kick) + hat + pad
                    sample += 1
                }
                buffer.withUnsafeBufferPointer { analyzer.push($0) }
                analyzer.analyze()
                detector.process(amplitudes: analyzer.bandAmplitudes, deltaTime: 1.0 / 60, now: Double(tick + 1) / 60)
                XCTAssertTrue(detector.pulse.isFinite && detector.pulse >= 0 && detector.pulse <= 1)
            }
            return (detector, Int(seconds / beatPeriod))
        }

        @Test func testDetectsTempoOfRealDrumLoopsAcrossGenres() throws {
            for bpm in [90.0, 120, 128, 140, 174] {
                let (detector, expected) = try runLoop(bpm: bpm, seconds: 12)
                print(
                    "[beat] \(Int(bpm)) BPM loop → detected \(String(format: "%.1f", detector.bpm)) BPM, \(detector.beatCount)/\(expected) beats"
                )
                XCTAssertEqual(detector.bpm, bpm, accuracy: 3, "tempo for \(bpm) BPM")
                XCTAssertGreaterThanOrEqual(detector.beatCount, expected - 3, "missed beats at \(bpm) BPM")
                XCTAssertLessThanOrEqual(detector.beatCount, expected + 1, "false beats at \(bpm) BPM")
            }
        }

        @Test func testSilenceSteadyToneAndFlatNoiseNeverTriggerBeats() {
            var silent = BeatDetector()
            var tone = BeatDetector()
            var noisy = BeatDetector()
            var seed: UInt32 = 99
            for tick in 0..<600 {
                let t = Double(tick) / 60
                XCTAssertFalse(silent.process(energy: 0, deltaTime: 1.0 / 60, now: t))
                XCTAssertFalse(tone.process(energy: 0.1, deltaTime: 1.0 / 60, now: t))
                seed = seed &* 1_103_515_245 &+ 12_345
                let jitter = Float(seed % 1000) / 1000 * 0.002
                XCTAssertFalse(noisy.process(energy: 0.009 + jitter, deltaTime: 1.0 / 60, now: t))
            }
            XCTAssertEqual(silent.beatCount + tone.beatCount + noisy.beatCount, 0)
            XCTAssertEqual(tone.bpm, 0)
        }

        @Test func testPulseDecaysAndTempoResetsAfterMusicStops() {
            var detector = BeatDetector()
            var t = 0.0
            for frame in 0..<(60 * 6) {
                t = Double(frame) / 60
                let phase = frame % 30  // 120 BPM
                let energy: Float = phase < 4 ? 0.06 * Float(4 - phase) : 0.002
                detector.process(energy: energy, deltaTime: 1.0 / 60, now: t)
            }
            XCTAssertEqual(detector.bpm, 120, accuracy: 2)
            for frame in 1...(60 * 3) {
                detector.process(energy: 0, deltaTime: 1.0 / 60, now: t + Double(frame) / 60)
            }
            XCTAssertEqual(detector.pulse, 0)
            XCTAssertEqual(detector.bpm, 0, "tempo forgotten after 2.5 s without beats")
        }

        @Test func testRefractoryWindowPreventsDoubleTriggers() {
            var detector = BeatDetector()
            for frame in 0..<60 { detector.process(energy: 0.001, deltaTime: 1.0 / 60, now: Double(frame) / 60) }
            var beats = 0
            // Ramp up every frame for 0.25 s (inside the 0.28 s refractory).
            for frame in 0..<15 {
                if detector.process(energy: 0.01 * Float(frame + 1), deltaTime: 1.0 / 60, now: 1 + Double(frame) / 60) {
                    beats += 1
                }
            }
            XCTAssertEqual(beats, 1)
        }

        @Test func testHostileInputsAreSafe() {
            var detector = BeatDetector()
            for (i, energy) in [Float.nan, .infinity, -.infinity, -1, .greatestFiniteMagnitude, 0].enumerated() {
                detector.process(energy: energy, deltaTime: [.nan, -1, 1e9, 0, 1.0 / 60, .infinity][i], now: Double(i))
                XCTAssertTrue(detector.pulse.isFinite)
                XCTAssertTrue(detector.bpm.isFinite)
            }
            XCTAssertEqual(detector.bassEnergy(of: UnsafeBufferPointer(start: nil, count: 0)), 0)
            XCTAssertEqual(
                [Float.nan, .infinity, 0.5].withUnsafeBufferPointer { detector.bassEnergy(of: $0) }, 0.25 / 3,
                accuracy: 1e-7)
            detector.reset()
            XCTAssertEqual(detector.pulse, 0)
            XCTAssertEqual(detector.bpm, 0)
        }

        @Test func testTempoEstimationFoldsAndRejectsInconsistentIntervals() {
            XCTAssertEqual(BeatDetector.estimateTempo([0.5, 0.5, 0.5, 0.5]), 120, accuracy: 1e-9)
            XCTAssertEqual(
                BeatDetector.estimateTempo([0.25, 0.25, 0.26, 0.25]), 118.8, accuracy: 1, "240 → folded to 120")
            XCTAssertEqual(BeatDetector.estimateTempo([1, 1, 1, 1, 1]), 120, accuracy: 1e-9, "60 → doubled to 120")
            XCTAssertEqual(BeatDetector.estimateTempo([0.3, 0.9, 0.5, 1.4, 0.7]), 0, "no agreement")
            XCTAssertEqual(BeatDetector.estimateTempo([0.5, 0.5, 0.5]), 0, "too few")
            XCTAssertEqual(BeatDetector.estimateTempo([.nan, .infinity, -1, 0]), 0)
        }
    }
}

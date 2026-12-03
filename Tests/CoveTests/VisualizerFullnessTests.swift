import Foundation
import Testing

@testable import CoveCore

// Tests that loud music leaves headroom in both visualizers.
extension CoveSuite {
    /// Loud, heavily compressed music through the real chain (analyzer with
    /// auto-gain, beat detector, the mirror layout, `LevelDynamics`): the
    /// visualizers must keep room above them instead of filling up, and
    /// still jump on the hits.
    struct VisualizerFullnessTests {
        /// A deterministic 120 BPM track: kick, bass, chords, snare, hats,
        /// optionally a wall of noise, mastered loud (soft clipped).
        struct LoudTrack {
            let sampleRate: Double = 48_000
            var wall: Bool
            private var seed: UInt32 = 0x2545_F491
            private var bassState: Double = 0
            private var hatPrevious: Double = 0
            private var wallState: Double = 0

            init(wall: Bool) { self.wall = wall }

            private mutating func noise() -> Double {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return Double(seed >> 8) / Double(1 << 23) - 1
            }

            mutating func render(from start: Int, count: Int) -> [Float] {
                var out = [Float](repeating: 0, count: count)
                for k in 0..<count {
                    let t = Double(start + k) / sampleRate
                    let beatTime = t.truncatingRemainder(dividingBy: 0.5)
                    // Kick: a falling sine.
                    let kickFreq = 50 + 70 * exp(-beatTime / 0.03)
                    var x = 0.9 * sin(2 * .pi * kickFreq * beatTime) * exp(-beatTime / 0.12)
                    // Bass: a smoothed saw, A1 then D2.
                    let bassFreq = Int(t / 2) % 2 == 0 ? 55.0 : 73.4
                    let saw = 2 * (t * bassFreq - (t * bassFreq).rounded(.down)) - 1
                    bassState += (saw - bassState) * 0.08
                    x += 0.45 * bassState
                    // Chords.
                    let tremolo = 0.8 + 0.2 * sin(2 * .pi * 0.5 * t)
                    for f in [220.0, 277.2, 329.6, 440, 554.4, 659.3] {
                        x += 0.07 * tremolo * sin(2 * .pi * f * t)
                    }
                    // Snare on 2 and 4.
                    let snareTime = (t + 0.5).truncatingRemainder(dividingBy: 1)
                    if snareTime < 0.25 {
                        let env = exp(-snareTime / 0.07)
                        x += env * (0.45 * noise() + 0.25 * sin(2 * .pi * 190 * snareTime))
                    }
                    // Hats on eighths (differenced noise = bright).
                    let hatTime = t.truncatingRemainder(dividingBy: 0.125)
                    let n = noise()
                    x += 0.3 * (n - hatPrevious) * exp(-hatTime / 0.02)
                    hatPrevious = n
                    // A wall of sound under everything.
                    if wall {
                        wallState += (noise() - wallState) * 0.3
                        x += 0.35 * wallState
                    }
                    // Mastered loud.
                    out[k] = Float(tanh(2.5 * x) / tanh(2.5) * 0.98)
                }
                return out
            }
        }

        struct Stats {
            var rawPanelMean: Float = 0
            var panelMean: Float = 0
            var panelMeanMax: Float = 0
            var panelTallest: Float = 0
            var rawCapsuleMean: Float = 0
            var capsuleMean: Float = 0
            var capsuleMeanMax: Float = 0
            var capsuleMeanMin: Float = 1
            var capsuleTallest: Float = 0
        }

        static func measure(wall: Bool, seconds: Double = 10) throws -> Stats {
            let analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration(autoGain: true))
            var detector = BeatDetector()
            var track = LoudTrack(wall: wall)
            var panel = LevelDynamics(count: 40, tuning: .panel)
            var capsule = LevelDynamics(count: VisualizerGeometry.compactBarCount, tuning: .capsule)
            var panelRaw = [Float](repeating: 0, count: 40)
            var capsuleRaw = [Float](repeating: 0, count: VisualizerGeometry.compactBarCount)
            let hop = 800
            let frames = Int(seconds * 60)
            var stats = Stats()
            var measured = 0
            for frame in 0..<frames {
                let samples = track.render(from: frame * hop, count: hop)
                samples.withUnsafeBufferPointer { analyzer.push($0) }
                analyzer.analyze(deltaTime: 1.0 / 60)
                _ = detector.process(amplitudes: analyzer.bandAmplitudes, deltaTime: 1.0 / 60, now: Double(frame) / 60)
                analyzer.bands.withUnsafeBufferPointer { bands in
                    panelRaw.withUnsafeMutableBufferPointer { SpectrumMath.fillSymmetric(bands: bands, into: $0) }
                    capsuleRaw.withUnsafeMutableBufferPointer { SpectrumMath.fillSymmetric(bands: bands, into: $0) }
                }
                panel.process(panelRaw, beat: detector.pulse, deltaTime: 1.0 / 60)
                capsule.process(capsuleRaw, beat: detector.pulse, deltaTime: 1.0 / 60)
                guard Double(frame) / 60 >= 4 else { continue }
                measured += 1
                let panelMean = panel.output.reduce(0, +) / 40
                let capsuleMean = capsule.output.reduce(0, +) / Float(capsule.count)
                stats.rawPanelMean += panelRaw.reduce(0, +) / 40
                stats.rawCapsuleMean += capsuleRaw.reduce(0, +) / Float(capsule.count)
                stats.panelMean += panelMean
                stats.capsuleMean += capsuleMean
                stats.panelMeanMax = max(stats.panelMeanMax, panelMean)
                stats.capsuleMeanMax = max(stats.capsuleMeanMax, capsuleMean)
                stats.capsuleMeanMin = min(stats.capsuleMeanMin, capsuleMean)
                stats.panelTallest = max(stats.panelTallest, panel.output.max() ?? 0)
                stats.capsuleTallest = max(stats.capsuleTallest, capsule.output.max() ?? 0)
            }
            let n = Float(max(measured, 1))
            stats.rawPanelMean /= n
            stats.rawCapsuleMean /= n
            stats.panelMean /= n
            stats.capsuleMean /= n
            return stats
        }

        @Test func testLoudMusicLeavesRoomAboveBothVisualizers() throws {
            for wall in [false, true] {
                let stats = try Self.measure(wall: wall)
                print(
                    String(
                        format:
                            "[fullness] wall=%@ raw panel %.2f -> %.2f (max %.2f, tallest %.2f); raw capsule %.2f -> %.2f (%.2f...%.2f, tallest %.2f)",
                        wall ? "yes" : "no", stats.rawPanelMean, stats.panelMean, stats.panelMeanMax,
                        stats.panelTallest,
                        stats.rawCapsuleMean, stats.capsuleMean, stats.capsuleMeanMin, stats.capsuleMeanMax,
                        stats.capsuleTallest))
                // What the analyzer gives: most of the height, all the time.
                XCTAssertGreaterThan(stats.rawPanelMean, 0.5, "the problem this guards against")
                // Open island: on average well under half, never stuck high.
                XCTAssertLessThan(stats.panelMean, 0.42)
                XCTAssertLessThan(stats.panelMeanMax, 0.7)
                XCTAssertGreaterThan(stats.panelTallest, 0.7, "hits still reach up")
                // Capsule: mostly a line with room above it, moving.
                XCTAssertLessThan(stats.capsuleMean, 0.32)
                XCTAssertLessThan(stats.capsuleMeanMax, 0.55)
                XCTAssertGreaterThan(stats.capsuleTallest, 0.6, "hits still reach up")
                XCTAssertGreaterThan(stats.capsuleMeanMax - stats.capsuleMeanMin, 0.08, "and it moves")
            }
        }
    }
}

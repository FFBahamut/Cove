import Foundation
import Testing

@testable import CoveCore

// Tests for animation maths: peak hold and fall, and garbage-input guards.
extension CoveSuite {
    /// Peak-hold afterglow used by the 40-bar waveform.
    struct AnimationMathTests {
        private struct Peaks {
            var peaks: [Float]
            var holds: [Float]
            var velocities: [Float]
            init(count: Int) {
                peaks = Array(repeating: 0, count: count)
                holds = Array(repeating: 0, count: count)
                velocities = Array(repeating: 0, count: count)
            }
            mutating func step(_ values: [Float], dt: Float, hold: Float = 0.35, gravity: Float = 2.4) {
                values.withUnsafeBufferPointer { v in
                    peaks.withUnsafeMutableBufferPointer { p in
                        holds.withUnsafeMutableBufferPointer { h in
                            velocities.withUnsafeMutableBufferPointer { vel in
                                SpectrumMath.updatePeaks(
                                    values: v, peaks: p, holds: h, velocities: vel,
                                    deltaTime: dt, holdTime: hold, gravity: gravity)
                            }
                        }
                    }
                }
            }
        }

        @Test func testPeakJumpsInstantlyHoldsThenFallsWithAcceleration() {
            var state = Peaks(count: 1)
            state.step([0.8], dt: 1 / 60)
            XCTAssertEqual(state.peaks[0], 0.8, "attack is instant")
            // Hold period: stays put while the bar drops to 0.
            for _ in 0..<20 { state.step([0], dt: 1 / 60) }  // 0.333 s < 0.35 s
            XCTAssertEqual(state.peaks[0], 0.8, accuracy: 1e-6)
            // Falls, accelerating: second interval drops more than the first.
            var drops: [Float] = []
            var last = state.peaks[0]
            for _ in 0..<3 {
                for _ in 0..<6 { state.step([0], dt: 1 / 60) }
                drops.append(last - state.peaks[0])
                last = state.peaks[0]
            }
            XCTAssertGreaterThan(drops[1], drops[0])
            XCTAssertGreaterThan(drops[2], drops[1])
            // Eventually settles exactly at the bar value, never below it.
            for _ in 0..<600 { state.step([0.1], dt: 1 / 60) }
            XCTAssertEqual(state.peaks[0], 0.1, accuracy: 1e-6)
        }

        @Test func testPeakNeverBelowValueAndRetriggers() {
            var state = Peaks(count: 2)
            state.step([0.5, 0.2], dt: 0.016)
            for _ in 0..<100 { state.step([0.3, 0.9], dt: 0.016) }
            XCTAssertGreaterThanOrEqual(state.peaks[0], 0.3)
            XCTAssertEqual(state.peaks[1], 0.9)
            XCTAssertEqual(state.velocities[1], 0, "re-trigger resets the fall")
        }

        @Test func testGuardsAgainstGarbage() {
            var state = Peaks(count: 4)
            state.step([.nan, .infinity, -3, 7], dt: .nan)
            XCTAssertEqual(state.peaks, [0, 0, 0, 1])
            state.peaks[0] = .nan
            state.step([0.2, 0, 0, 0], dt: 10)  // huge dt is clamped
            XCTAssertTrue(state.peaks.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            XCTAssertEqual(state.peaks[0], 0.2)
        }

        @Test func testMismatchedLengthsAreSafe() {
            var state = Peaks(count: 3)
            state.step([1, 1, 1, 1, 1], dt: 0.016)  // more values than peaks
            XCTAssertEqual(state.peaks, [1, 1, 1])
            state.step([0.5], dt: 0.016)  // fewer values
            XCTAssertEqual(state.peaks, [1, 1, 1])
        }

        @Test func testFrameRateIndependenceOfFall() {
            // Same wall time at 60 Hz vs 120 Hz -> nearly the same peak.
            var a = Peaks(count: 1)
            var b = Peaks(count: 1)
            a.step([1], dt: 0.01)
            b.step([1], dt: 0.01)
            for _ in 0..<60 { a.step([0], dt: 1 / 60) }
            for _ in 0..<120 { b.step([0], dt: 1 / 120) }
            XCTAssertEqual(a.peaks[0], b.peaks[0], accuracy: 0.03)
        }
    }
}

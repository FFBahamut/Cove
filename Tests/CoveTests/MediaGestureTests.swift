import Foundation
import Testing

@testable import CoveCore

// Tests for gestures: scroll classification, volume steps and clamping.
extension CoveSuite {
    struct MediaGestureTests {
        @Test func testVerticalClassification() {
            XCTAssertTrue(MediaGestureMath.isVertical(deltaX: 0, deltaY: 5))
            XCTAssertTrue(MediaGestureMath.isVertical(deltaX: 1, deltaY: -5))
            XCTAssertFalse(MediaGestureMath.isVertical(deltaX: 5, deltaY: 5))
            XCTAssertFalse(MediaGestureMath.isVertical(deltaX: 0, deltaY: 0))
            XCTAssertFalse(MediaGestureMath.isVertical(deltaX: .nan, deltaY: 4))
            XCTAssertFalse(MediaGestureMath.isVertical(deltaX: 0, deltaY: .infinity))
        }

        @Test func testPreciseVolumeCoversFullRangeAndClamps() {
            var volume: Float = 0
            for _ in 0..<22 { volume = MediaGestureMath.volume(after: volume, fingerDeltaUp: 10, precise: true) }
            XCTAssertEqual(volume, 1, accuracy: 0.001)
            volume = MediaGestureMath.volume(after: volume, fingerDeltaUp: 500, precise: true)
            XCTAssertEqual(volume, 1)
            for _ in 0..<30 { volume = MediaGestureMath.volume(after: volume, fingerDeltaUp: -10, precise: true) }
            XCTAssertEqual(volume, 0)
        }

        @Test func testWheelStepsAndAccelerationCap() {
            XCTAssertEqual(
                MediaGestureMath.volume(after: 0.5, fingerDeltaUp: 1, precise: false), 0.5 + 1.0 / 16, accuracy: 1e-6)
            XCTAssertEqual(
                MediaGestureMath.volume(after: 0.5, fingerDeltaUp: -1, precise: false), 0.5 - 1.0 / 16, accuracy: 1e-6)
            XCTAssertEqual(
                MediaGestureMath.volume(after: 0.5, fingerDeltaUp: 40, precise: false), 0.5 + 3.0 / 16, accuracy: 1e-6)
        }

        @Test func testVolumeRejectsGarbage() {
            XCTAssertEqual(MediaGestureMath.volume(after: .nan, fingerDeltaUp: 0, precise: true), 0)
            XCTAssertEqual(MediaGestureMath.volume(after: 2, fingerDeltaUp: 0, precise: true), 1)
            XCTAssertEqual(MediaGestureMath.volume(after: 0.4, fingerDeltaUp: .nan, precise: true), 0.4)
            XCTAssertEqual(MediaGestureMath.volume(after: 0.4, fingerDeltaUp: -.infinity, precise: false), 0.4)
        }

        @Test func testVolumeAllCombinationsStayInRange() {
            let starts: [Float] = [-1, 0, 0.01, 0.5, 0.99, 1, 3, .nan, .infinity]
            let deltas: [Double] = [-1000, -3, -0.5, 0, 0.5, 3, 1000, .nan, .infinity, -.infinity]
            for start in starts {
                for delta in deltas {
                    for precise in [false, true] {
                        let value = MediaGestureMath.volume(after: start, fingerDeltaUp: delta, precise: precise)
                        XCTAssertTrue(
                            value.isFinite && value >= 0 && value <= 1, "\(start) \(delta) \(precise) → \(value)")
                    }
                }
            }
        }

        @Test func testSeekTarget() {
            XCTAssertEqual(MediaGestureMath.seekTarget(fraction: 0.5, duration: 200), 100)
            XCTAssertEqual(MediaGestureMath.seekTarget(fraction: -1, duration: 200), 0)
            XCTAssertEqual(MediaGestureMath.seekTarget(fraction: 1, duration: 200), 199.5)
            XCTAssertEqual(MediaGestureMath.seekTarget(fraction: 7, duration: 200), 199.5)
            XCTAssertEqual(MediaGestureMath.seekTarget(fraction: 1, duration: 0.2), 0)
            XCTAssertNil(MediaGestureMath.seekTarget(fraction: 0.5, duration: nil))
            XCTAssertNil(MediaGestureMath.seekTarget(fraction: 0.5, duration: 0))
            XCTAssertNil(MediaGestureMath.seekTarget(fraction: 0.5, duration: .nan))
            XCTAssertNil(MediaGestureMath.seekTarget(fraction: .nan, duration: 100))
        }

        @Test func testAppleScriptSecondsIsLocaleIndependent() {
            XCTAssertEqual(MediaGestureMath.appleScriptSeconds(0), "0.00")
            XCTAssertEqual(MediaGestureMath.appleScriptSeconds(42.5), "42.50")
            XCTAssertEqual(MediaGestureMath.appleScriptSeconds(61.034), "61.03")
            XCTAssertEqual(MediaGestureMath.appleScriptSeconds(3.999), "4.00")
            XCTAssertEqual(MediaGestureMath.appleScriptSeconds(-5), "0.00")
            XCTAssertEqual(MediaGestureMath.appleScriptSeconds(.nan), "0.00")
            for value in stride(from: 0.0, through: 600, by: 7.31) {
                let text = MediaGestureMath.appleScriptSeconds(value)
                XCTAssertFalse(text.contains(","))
                XCTAssertEqual(Double(text) ?? -1, (value * 100).rounded() / 100, accuracy: 0.0001)
            }
        }
    }
}

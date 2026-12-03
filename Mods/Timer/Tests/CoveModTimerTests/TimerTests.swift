import CoveCore
import Foundation
import Testing

@testable import CoveModTimerCore

// Tests for the Timer mod's countdown.
extension TimerSuite {
    struct TimerTests {
        @Test func testCountdownTimer() {
            let timer = CountdownTimer(duration: 300, now: 100)
            XCTAssertEqual(timer.remaining(at: 100), 300)
            XCTAssertEqual(timer.progress(at: 250), 0.5, accuracy: 1e-9)
            XCTAssertFalse(timer.isFinished(at: 399.9))
            XCTAssertTrue(timer.isFinished(at: 400))
            XCTAssertEqual(timer.remaining(at: 500), 0)
            XCTAssertEqual(CountdownTimer.format(299.2), "5:00")
            XCTAssertEqual(CountdownTimer.format(3723), "1:02:03")
            XCTAssertEqual(CountdownTimer.format(.nan), "0:00")
            XCTAssertEqual(CountdownTimer.label(for: 300), "5 Minute Timer")
            XCTAssertEqual(CountdownTimer.label(for: 3600), "1 Hour Timer")
            XCTAssertEqual(CountdownTimer.label(for: 90), "90 Second Timer")
            XCTAssertEqual(CountdownTimer(duration: -5, now: 0).duration, 1)
            XCTAssertEqual(CountdownTimer(duration: .infinity, now: 0).duration, 60)
        }

        // MARK: Media keys
    }
}

import CoveCore
import Foundation
import Testing

@testable import CoveModCalendarCore

// Tests for the Calendar mod: the event countdown text.
extension CalendarSuite {
    struct CalendarTests {
        @Test func testEventCountdownText() {
            let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
            let event = UpcomingEvent(
                title: "  Standup ", start: now.addingTimeInterval(12 * 60 - 20), end: now.addingTimeInterval(30 * 60))
            XCTAssertEqual(event.title, "Standup")
            XCTAssertEqual(event.countdown(at: now), "in 12 min")
            XCTAssertFalse(event.isImminent(at: now))
            XCTAssertTrue(event.isImminent(at: now.addingTimeInterval(8 * 60)))
            XCTAssertEqual(event.countdown(at: now.addingTimeInterval(12 * 60)), "now · 18 min left")
            XCTAssertEqual(event.countdown(at: now.addingTimeInterval(29 * 60 + 30)), "ending")
            XCTAssertNil(event.countdown(at: now.addingTimeInterval(31 * 60)))
            let later = UpcomingEvent(
                title: "", start: now.addingTimeInterval(65 * 60), end: now.addingTimeInterval(90 * 60))
            XCTAssertEqual(later.title, "Untitled event")
            XCTAssertEqual(later.countdown(at: now), "in 1 h 5 min")
            XCTAssertEqual(UpcomingEvent.span(120), "2 h")
            let past = UpcomingEvent(
                title: "Past", start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-60))
            let far = UpcomingEvent(
                title: "Far", start: now.addingTimeInterval(20 * 3600), end: now.addingTimeInterval(21 * 3600))
            XCTAssertEqual(UpcomingEvent.next(in: [far, later, past, event], now: now)?.title, "Standup")
            XCTAssertNil(UpcomingEvent.next(in: [far, past], now: now))
            XCTAssertEqual(
                UpcomingEvent.callURL(in: "Join: https://us02web.zoom.us/j/123?pwd=x. Thanks")?.host, "us02web.zoom.us")
            XCTAssertEqual(UpcomingEvent.callURL(in: "<https://meet.google.com/abc-defg-hij>")?.host, "meet.google.com")
            XCTAssertNil(UpcomingEvent.callURL(in: "http://zoom.us/j/1 https://example.com"))
            XCTAssertNil(UpcomingEvent.callURL(in: nil))
        }
    }
}

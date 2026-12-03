import CoveCore
import Foundation
import Testing

@testable import CoveModMonitorCore

// Tests for the Monitor mod's views: ring hit-testing and the hover tracker.
extension MonitorSuite {
    struct MonitorTests {
        @Test func testGaugeHitTesting() {
            let frames: [TelemetryGauge: CGRect] = [
                .cpu: CGRect(x: 380, y: 50, width: 44, height: 44),
                .memory: CGRect(x: 440, y: 50, width: 44, height: 44),
            ]
            XCTAssertEqual(NotchInteraction.gauge(at: CGPoint(x: 400, y: 70), frames: frames), .cpu)
            XCTAssertEqual(NotchInteraction.gauge(at: CGPoint(x: 462, y: 70), frames: frames), .memory)
            XCTAssertEqual(NotchInteraction.gauge(at: CGPoint(x: 376, y: 70), frames: frames), .cpu, "padding")
            XCTAssertNil(NotchInteraction.gauge(at: CGPoint(x: 300, y: 70), frames: frames))
            XCTAssertNil(NotchInteraction.gauge(at: CGPoint(x: 400, y: 70), frames: [.cpu: .null]))
            XCTAssertNil(NotchInteraction.gauge(at: CGPoint(x: 400, y: 70), frames: [:]))
        }

        @Test func testHoverTrackerShowsInstantlyHidesAfterGrace() {
            var t = GaugeHoverTracker(hideDelay: 0.25)
            XCTAssertEqual(t.update(hovered: .cpu, insideDetail: false, expanded: true, now: 0), .cpu)
            XCTAssertEqual(t.update(hovered: nil, insideDetail: false, expanded: true, now: 0.1), .cpu)
            XCTAssertEqual(t.deadline ?? -1, 0.35, accuracy: 1e-9)
            XCTAssertEqual(t.update(hovered: nil, insideDetail: false, expanded: true, now: 0.3), .cpu)
            XCTAssertNil(t.update(hovered: nil, insideDetail: false, expanded: true, now: 0.36))
            XCTAssertNil(t.deadline)
        }

        @Test func testHoverTrackerStaysOpenOverDetailAndSwitchesRings() {
            var t = GaugeHoverTracker()
            t.update(hovered: .memory, insideDetail: false, expanded: true, now: 0)
            t.update(hovered: nil, insideDetail: false, expanded: true, now: 0.1)  // crossing the gap
            XCTAssertEqual(t.update(hovered: nil, insideDetail: true, expanded: true, now: 0.2), .memory)
            XCTAssertEqual(
                t.update(hovered: nil, insideDetail: true, expanded: true, now: 10), .memory, "reading the list")
            XCTAssertEqual(
                t.update(hovered: .cpu, insideDetail: false, expanded: true, now: 10.1), .cpu, "instant switch")
            XCTAssertNil(t.update(hovered: .cpu, insideDetail: false, expanded: false, now: 10.2), "collapse resets")
            var instant = GaugeHoverTracker(hideDelay: 0)
            instant.update(hovered: .cpu, insideDetail: false, expanded: true, now: 0)
            XCTAssertNil(instant.update(hovered: nil, insideDetail: false, expanded: true, now: 0))
        }
    }
}

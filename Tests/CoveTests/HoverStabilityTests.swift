import Foundation
import Testing

@testable import CoveCore

// Tests that hover zones nest and a still pointer never makes the island flap.
extension CoveSuite {
    /// Hovering must never make the island flap open/closed: a pointer that
    /// holds still anywhere near it causes at most one transition.
    struct HoverStabilityTests {
        static let notched: ScreenDescriptor = {
            let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
                safeAreaTopInset: 32,
                auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 656, height: 32),
                auxiliaryTopRightArea: CGRect(x: 856, y: 950, width: 656, height: 32)
            )
        }()

        static let plain: ScreenDescriptor = {
            let frame = CGRect(x: -1920, y: 120, width: 1920, height: 1080)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 25),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil, backingScaleFactor: 1)
        }()

        static let states: [NotchState] = [.dormant, .ambientPulse, .hoverTelemetry, .activeShelf]

        /// Every point the collapsed island reacts to must keep it open once
        /// open, or the pointer opens it and then immediately closes it.
        @Test(arguments: [IslandStyle.floating, .attached])
        func testCollapsedZoneInsideExpandedZone(style: IslandStyle) {
            for screen in [Self.notched, Self.plain] {
                let layout = NotchGeometry.layout(for: screen)
                let metrics = NotchMetrics(layout: layout, style: style)
                for collapsed in [NotchState.dormant, .ambientPulse] {
                    let small = NotchInteraction.hotZone(for: collapsed, metrics: metrics, layout: layout)
                    for expanded in [NotchState.hoverTelemetry, .activeShelf] {
                        let large = NotchInteraction.hotZone(for: expanded, metrics: metrics, layout: layout)
                        XCTAssertTrue(
                            large.contains(small),
                            "\(style) \(collapsed) zone \(small) not inside \(expanded) zone \(large)")
                    }
                }
            }
        }

        /// Sweeps a grid over the whole top area (menu bar, notch, gap,
        /// capsule, panel and around), holds the pointer still at each point
        /// for 4 s of simulated time and counts transitions.
        @Test(arguments: [IslandStyle.floating, .attached])
        func testPointerHeldStillNeverFlaps(style: IslandStyle) {
            for screen in [Self.notched, Self.plain] {
                let layout = NotchGeometry.layout(for: screen)
                let notch = layout.notchRect
                var checked = 0
                for dx in stride(from: -300.0, through: 300.0, by: 12.0) {
                    for dy in stride(from: -2.0, through: 220.0, by: 4.0) {
                        let point = CGPoint(x: notch.midX + dx, y: screen.frame.maxY - dy)
                        for audio in [false, true] {
                            var session = NotchSession()
                            var now: TimeInterval = 10_000
                            session.setIslandStyle(style, now: now)
                            session.setLayout(layout, now: now)
                            if audio {
                                session.setAudioActive(true, now: now)
                                now += 0.5
                                session.tick(now: now)
                            }
                            // Arrive from far away, then hold still.
                            session.pointerMoved(to: CGPoint(x: screen.frame.minX + 5, y: screen.frame.midY), now: now)
                            var transitions = 0
                            var last = session.state
                            session.pointerMoved(to: point, now: now)
                            let end = now + 4
                            var guardCount = 0
                            while true {
                                if session.state != last {
                                    transitions += 1
                                    last = session.state
                                }
                                guard let deadline = session.nextDeadline, deadline <= end else { break }
                                guardCount += 1
                                if guardCount > 200 {
                                    transitions = 99
                                    break
                                }
                                now = max(now, deadline)
                                session.tick(now: now)
                                // The real app re-sends the (unchanged) pointer
                                // after every transition via mouse tracking.
                                session.pointerMoved(to: point, now: now)
                            }
                            XCTAssertLessThanOrEqual(
                                transitions, 1,
                                "\(style) flaps at dx=\(dx) dy=\(dy) audio=\(audio): \(transitions) transitions")
                            checked += 1
                            if transitions > 1 { return }
                        }
                    }
                }
                XCTAssertGreaterThan(checked, 1_000)
            }
        }
    }
}

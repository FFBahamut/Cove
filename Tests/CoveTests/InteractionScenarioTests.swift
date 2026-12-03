import Foundation
import Testing

@testable import CoveCore

/// Drives `NotchSession` exactly like `AppCoordinator` does (events + a
/// one-shot timer at `nextDeadline`), so these scenarios exercise the same
/// decision logic that runs in the app.
private struct Simulator {
    var session = NotchSession()
    var now: TimeInterval
    var log: [NotchState] = []
    private(set) var timerFirings = 0

    init(screen: ScreenDescriptor, start: TimeInterval = 86_400.123) {
        now = start
        session.setLayout(NotchGeometry.layout(for: screen), now: now)
    }

    var layout: NotchLayout { session.layout! }
    var metrics: NotchMetrics { session.metrics }
    var state: NotchState { session.state }

    /// Advances the clock, firing the coordinator's one-shot timer at every
    /// deadline in between (exactly at the deadline, like a Timer would).
    mutating func advance(_ seconds: TimeInterval) {
        let target = now + seconds
        var guardCount = 0
        while let deadline = session.nextDeadline, deadline <= target {
            guardCount += 1
            precondition(guardCount < 1_000, "timer storm: deadline \(deadline) never commits")
            now = max(now, deadline)
            timerFirings += 1
            record(session.tick(now: now))
        }
        now = target
    }

    mutating func record(_ change: NotchSessionChange) {
        if change.didChange { log.append(change.current) }
    }

    mutating func move(_ point: CGPoint) { record(session.pointerMoved(to: point, now: now)) }
    mutating func drag(_ point: CGPoint, session isDrag: Bool = true) {
        record(session.dragMoved(to: point, isDragSession: isDrag, now: now))
    }
    mutating func release() { record(session.mouseReleased(now: now)) }
    mutating func audio(_ on: Bool) { record(session.setAudioActive(on, now: now)) }
    mutating func hotkey() { record(session.toggleHotkeyPin(now: now)) }
    mutating func shelfButton() { record(session.toggleShelfPinned(now: now)) }
    mutating func items(_ has: Bool) { record(session.setShelfHasItems(has, now: now)) }
    mutating func visible(_ on: Bool) { record(session.setOverlayVisible(on, now: now)) }
    mutating func dropInside(_ on: Bool) { record(session.setDropInside(on, now: now)) }
    mutating func detail(_ rect: CGRect?) { record(session.setDetailRect(rect, now: now)) }

    /// Points of interest.
    var notchCenter: CGPoint { CGPoint(x: layout.notchRect.midX, y: layout.notchRect.midY) }
    var far: CGPoint { CGPoint(x: layout.screenFrame.minX + 50, y: layout.screenFrame.midY) }
    func belowNotch(_ dy: CGFloat) -> CGPoint { CGPoint(x: layout.notchRect.midX, y: layout.notchRect.minY - dy) }
}

extension CoveSuite {
    struct InteractionScenarioTests {
        // 14" MacBook Pro-like notched display, an external display with a
        // negative origin, and a plain display (island fallback).
        static func notched(origin: CGPoint = .zero) -> ScreenDescriptor {
            let frame = CGRect(x: origin.x, y: origin.y, width: 1512, height: 982)
            let inset: CGFloat = 32
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 37),
                safeAreaTopInset: inset,
                auxiliaryTopLeftArea: CGRect(x: frame.minX, y: frame.maxY - inset, width: 662, height: inset),
                auxiliaryTopRightArea: CGRect(x: frame.maxX - 662, y: frame.maxY - inset, width: 662, height: inset)
            )
        }

        static func plain(origin: CGPoint = CGPoint(x: -1920, y: 120)) -> ScreenDescriptor {
            let frame = CGRect(x: origin.x, y: origin.y, width: 1920, height: 1080)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 25),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil, backingScaleFactor: 1)
        }

        static var allScreens: [(String, ScreenDescriptor)] {
            [
                ("notched", notched()), ("notched-offset", notched(origin: CGPoint(x: 1920, y: -300))),
                ("plain-negative", plain()),
            ]
        }

        // MARK: - Hover

        @Test func testHoverOpensAfterRiseDelayAndClosesAfterGrace() {
            for (name, screen) in Self.allScreens {
                var sim = Simulator(screen: screen)
                sim.move(sim.notchCenter)
                XCTAssertEqual(sim.state, .dormant, name)
                sim.advance(0.059)
                XCTAssertEqual(sim.state, .dormant, "\(name): not before 60 ms")
                sim.advance(0.002)
                XCTAssertEqual(sim.state, .hoverTelemetry, name)
                XCTAssertTrue(sim.session.acceptsMouse, "\(name): pointer over content → clickable")

                sim.move(sim.far)
                XCTAssertFalse(sim.session.acceptsMouse, "\(name): pass-through as soon as the pointer leaves")
                sim.advance(0.34)
                XCTAssertEqual(sim.state, .hoverTelemetry, "\(name): grace period")
                sim.advance(0.02)
                XCTAssertEqual(sim.state, .dormant, name)
                XCTAssertEqual(sim.log, [.hoverTelemetry, .dormant], name)
            }
        }

        @Test func testFlyoverDoesNotOpen() {
            var sim = Simulator(screen: Self.notched())
            sim.move(sim.notchCenter)
            sim.advance(0.03)
            sim.move(sim.far)
            sim.advance(2)
            XCTAssertEqual(sim.log, [])
        }

        @Test func testSpatialHysteresisKeepsExpandedPillOpen() {
            var sim = Simulator(screen: Self.notched())
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .hoverTelemetry)
            // 100 px below the notch is outside the collapsed hot zone but inside
            // the expanded pill (152 px tall) -> stays open indefinitely.
            sim.move(sim.belowNotch(100))
            sim.advance(5)
            XCTAssertEqual(sim.state, .hoverTelemetry)
            // ...but entering that same point while collapsed does not open.
            var cold = Simulator(screen: Self.notched())
            cold.move(cold.belowNotch(100))
            cold.advance(5)
            XCTAssertEqual(cold.state, .dormant)
        }

        @Test func testBoundaryJitterDoesNotFlicker() {
            var sim = Simulator(screen: Self.notched())
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            let content = sim.metrics.contentRect(for: .hoverTelemetry, in: sim.layout)
            let edgeInside = CGPoint(x: content.midX, y: content.minY + 1)
            let edgeOutside = CGPoint(x: content.midX, y: content.minY - 30)
            for i in 0..<200 {
                sim.move(i.isMultiple(of: 2) ? edgeInside : edgeOutside)
                sim.advance(0.016)
            }
            XCTAssertEqual(sim.log, [.hoverTelemetry], "60 Hz jitter across the edge must not collapse/reopen")
        }

        @Test func testTimerFiringExactlyAtDeadlineAlwaysCommits() {
            // Regression: at large uptimes `now - since >= delay` could be false
            // at `since + delay`, causing a timer storm. The simulator would trap.
            for start in [0.1, 3_600.7, 86_400.123, 1_234_567.891, 9_876_543.21] {
                var sim = Simulator(screen: Self.notched(), start: start)
                for _ in 0..<50 {
                    sim.move(sim.notchCenter)
                    sim.advance(0.5)
                    sim.move(sim.far)
                    sim.advance(0.5)
                    sim.audio(true)
                    sim.advance(0.3)
                    sim.audio(false)
                    sim.advance(2)
                }
                XCTAssertEqual(sim.state, .dormant)
                XCTAssertLessThan(sim.timerFirings, 50 * 6, "one firing per transition, no storms")
            }
        }

        // MARK: - Drag & drop

        @Test func testDragSessionNearTopArmsShelfImmediately() {
            for (name, screen) in Self.allScreens {
                var sim = Simulator(screen: screen)
                let top = sim.layout.screenFrame.maxY
                sim.drag(CGPoint(x: sim.layout.notchRect.midX + 60, y: top - 60))
                XCTAssertEqual(sim.state, .dormant, "\(name): 60 px from the top is too far")
                sim.drag(CGPoint(x: sim.layout.notchRect.midX + 60, y: top - 39))
                XCTAssertEqual(sim.state, .activeShelf, "\(name): within 40 px → instant")
                XCTAssertTrue(sim.session.acceptsMouse, "\(name): drop must be able to land")
            }
        }

        @Test func testPlainMouseDragDoesNotArmShelf() {
            var sim = Simulator(screen: Self.notched())
            sim.drag(CGPoint(x: sim.layout.notchRect.midX + 300, y: sim.layout.screenFrame.maxY - 10), session: false)
            sim.advance(1)
            XCTAssertEqual(sim.state, .dormant, "window drags / text selection must not open the shelf")
        }

        @Test func testWindowDragAcrossNotchDoesNotOpenPill() {
            var sim = Simulator(screen: Self.notched())
            // Drag a window straight through the notch area.
            for dx in stride(from: -300.0, through: 300.0, by: 10) {
                sim.drag(
                    CGPoint(x: sim.layout.notchRect.midX + CGFloat(dx), y: sim.layout.notchRect.midY), session: false)
                sim.advance(0.016)
            }
            sim.advance(1)
            XCTAssertEqual(sim.log, [], "plain drags never open the pill")
            // But a plain drag that leaves an *open* pill still lets it collapse.
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .hoverTelemetry)
            sim.drag(sim.far, session: false)
            sim.advance(0.4)
            XCTAssertEqual(sim.state, .dormant)
            // Hovering, then pressing and dragging off the collapsed notch cancels hover.
            var cold = Simulator(screen: Self.notched())
            cold.move(cold.notchCenter)
            cold.drag(cold.notchCenter, session: false)
            cold.advance(1)
            XCTAssertEqual(cold.state, .dormant, "press-drag before the rise delay cancels the hover")
        }

        @Test func testDragFarSidewaysIsIgnored() {
            var sim = Simulator(screen: Self.notched())
            let panel = sim.session.panelFrame
            sim.drag(
                CGPoint(
                    x: panel.maxX + NotchInteraction.dragHorizontalTolerance + 10, y: sim.layout.screenFrame.maxY - 5))
            XCTAssertEqual(sim.state, .dormant)
            sim.drag(
                CGPoint(
                    x: panel.maxX + NotchInteraction.dragHorizontalTolerance - 10, y: sim.layout.screenFrame.maxY - 5))
            XCTAssertEqual(sim.state, .activeShelf)
        }

        @Test func testDropThenCollapseWithItemsToAmbient() {
            var sim = Simulator(screen: Self.notched())
            let top = sim.layout.screenFrame.maxY
            sim.drag(CGPoint(x: sim.layout.notchRect.midX, y: top - 10))
            let tray = sim.metrics.contentRect(for: .activeShelf, in: sim.layout)
            let overTray = CGPoint(x: tray.midX, y: tray.minY + 40)
            sim.drag(overTray)
            XCTAssertEqual(sim.state, .activeShelf, "dragging down onto the tray keeps it open")
            sim.dropInside(true)
            XCTAssertTrue(sim.session.dropZoneContains(overTray))
            sim.dropInside(false)
            sim.items(true)
            sim.release()
            // Pointer is over the open tray -> hover keeps it open.
            sim.advance(2)
            XCTAssertEqual(sim.state, .activeShelf)
            sim.move(sim.far)
            sim.advance(0.7)
            XCTAssertEqual(sim.state, .ambientPulse, "items staged → ambient, not dormant")
            sim.items(false)
            XCTAssertEqual(sim.state, .dormant)
        }

        @Test func testCancelledDragCollapsesAfterGrace() {
            var sim = Simulator(screen: Self.notched())
            sim.drag(CGPoint(x: sim.layout.notchRect.midX, y: sim.layout.screenFrame.maxY - 5))
            XCTAssertEqual(sim.state, .activeShelf)
            sim.drag(sim.far)
            sim.release()
            sim.advance(0.55)
            XCTAssertEqual(sim.state, .activeShelf, "brief grace so a wobbly drag doesn't slam shut")
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .dormant)
        }

        // MARK: - Hot key / shelf button / audio

        @Test func testHotkeyPinsAndUnpins() {
            var sim = Simulator(screen: Self.notched())
            sim.hotkey()
            XCTAssertEqual(sim.state, .hoverTelemetry)
            XCTAssertFalse(sim.session.acceptsMouse, "pinned but pointer away → still pass-through")
            sim.advance(10)
            XCTAssertEqual(sim.state, .hoverTelemetry, "pinned stays open")
            sim.items(true)
            XCTAssertEqual(sim.state, .activeShelf)
            sim.hotkey()
            XCTAssertEqual(sim.state, .ambientPulse)
        }

        @Test func testShelfButtonClosesTrayButKeepsTelemetryWhileHovered() {
            var sim = Simulator(screen: Self.notched())
            sim.items(true)
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .activeShelf)
            sim.shelfButton()
            XCTAssertEqual(sim.state, .hoverTelemetry, "user closed the tray: show telemetry only")
            sim.advance(3)
            XCTAssertEqual(sim.state, .hoverTelemetry)
            sim.move(sim.far)
            sim.advance(0.5)
            XCTAssertEqual(sim.state, .ambientPulse)
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .activeShelf, "after collapsing, hovering shows the tray again")
            sim.shelfButton()
            sim.shelfButton()
            XCTAssertEqual(sim.state, .activeShelf, "reopen via button")
        }

        @Test func testMenuShowShelfPinsEvenWhenEmpty() {
            var sim = Simulator(screen: Self.notched())
            sim.shelfButton()
            XCTAssertEqual(sim.state, .activeShelf)
            sim.advance(30)
            XCTAssertEqual(sim.state, .activeShelf)
            sim.shelfButton()
            XCTAssertEqual(sim.state, .dormant)
        }

        @Test func testAudioAmbientRiseAndDecay() {
            var sim = Simulator(screen: Self.notched())
            sim.audio(true)
            sim.advance(0.11)
            XCTAssertEqual(sim.state, .dormant)
            sim.advance(0.02)
            XCTAssertEqual(sim.state, .ambientPulse)
            XCTAssertFalse(sim.session.acceptsMouse, "ambient never intercepts clicks")
            // Short gaps between songs don't collapse.
            sim.audio(false)
            sim.advance(1.0)
            sim.audio(true)
            sim.advance(1.0)
            XCTAssertEqual(sim.state, .ambientPulse)
            sim.audio(false)
            sim.advance(1.61)
            XCTAssertEqual(sim.state, .dormant)
        }

        @Test func testHoverOverridesAmbientAndReturnsToIt() {
            var sim = Simulator(screen: Self.notched())
            sim.audio(true)
            sim.advance(0.2)
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .hoverTelemetry)
            sim.move(sim.far)
            sim.advance(0.4)
            XCTAssertEqual(sim.state, .ambientPulse)
        }

        @Test func testAmbientHotZoneIncludesWings() {
            var sim = Simulator(screen: Self.notched())
            sim.audio(true)
            sim.advance(0.2)
            // Over the left wing (outside the physical notch, inside the pill).
            sim.move(CGPoint(x: sim.layout.notchRect.minX - 20, y: sim.layout.notchRect.midY))
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .hoverTelemetry)
        }

        // MARK: - Visibility / screens

        @Test func testHidingResetsEverythingAndBlocksInput() {
            var sim = Simulator(screen: Self.notched())
            sim.hotkey()
            sim.shelfButton()
            sim.audio(true)
            sim.items(true)
            sim.visible(false)
            XCTAssertEqual(sim.state, .dormant)
            XCTAssertNil(sim.session.nextDeadline)
            sim.move(sim.notchCenter)
            sim.drag(sim.notchCenter)
            sim.advance(5)
            XCTAssertEqual(sim.state, .dormant, "hidden overlay never expands")
            XCTAssertFalse(sim.session.acceptsMouse)
            sim.visible(true)
            sim.advance(0.2)
            XCTAssertEqual(sim.state, .activeShelf, "pointer is on the notch and items exist")
            XCTAssertFalse(sim.session.isShelfPinned, "pins were cleared")
        }

        @Test func testDisplayDisconnectAndReconnect() {
            var sim = Simulator(screen: Self.notched())
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .hoverTelemetry)
            sim.record(sim.session.setLayout(nil, now: sim.now))
            XCTAssertFalse(sim.session.acceptsMouse)
            sim.advance(1)
            XCTAssertEqual(sim.state, .dormant, "no screen → pointer can't be inside")
            let external = NotchGeometry.layout(for: Self.plain())
            sim.record(sim.session.setLayout(external, now: sim.now))
            XCTAssertEqual(sim.session.panelFrame.maxY, external.screenFrame.maxY, "flush with the new top edge")
            sim.move(CGPoint(x: external.notchRect.midX, y: external.notchRect.midY))
            sim.advance(0.1)
            XCTAssertEqual(sim.state, .hoverTelemetry, "island fallback works on the external display")
        }

        // MARK: - Process list (detail card)

        @Test func testDetailCardKeepsPillOpenAndClickable() {
            var sim = Simulator(screen: Self.notched())
            sim.move(sim.notchCenter)
            sim.advance(0.1)
            let pill = sim.metrics.contentRect(for: .hoverTelemetry, in: sim.layout)
            let card = CGRect(x: pill.maxX - 240, y: pill.minY - 160, width: 240, height: 150)
            sim.detail(card)
            let onCard = CGPoint(x: card.midX, y: card.midY)
            sim.move(onCard)
            sim.advance(5)
            XCTAssertEqual(sim.state, .hoverTelemetry, "reading the list keeps the pill open")
            XCTAssertTrue(sim.session.acceptsMouse)
            sim.detail(nil)
            XCTAssertFalse(sim.session.acceptsMouse)
            sim.advance(0.4)
            XCTAssertEqual(sim.state, .dormant)
            XCTAssertNil(sim.session.detailRect)
        }

        @Test func testDetailCardIgnoredWhileCollapsedAndClearedOnCollapse() {
            var sim = Simulator(screen: Self.notched())
            sim.detail(CGRect(x: 100, y: 100, width: 50, height: 50))
            sim.move(CGPoint(x: 120, y: 120))
            sim.advance(2)
            XCTAssertEqual(sim.state, .dormant, "a stale card rect can't open the pill")
            XCTAssertFalse(sim.session.acceptsMouse)
            sim.detail(CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1))
            XCTAssertNil(sim.session.detailRect, "non-finite rects are rejected")
        }

        // MARK: - Randomized

        /// 40 000 random events across three screen types. Invariants checked
        /// after every step; ends with a quiet period that must settle.
        @Test func testRandomizedEventFuzzInvariants() {
            var rng = SplitMix(seed: 0xC0FFEE)
            for (name, screen) in Self.allScreens {
                var sim = Simulator(screen: screen)
                let frame = sim.layout.screenFrame
                for step in 0..<13_000 {
                    let roll = rng.next() % 100
                    let point = CGPoint(
                        x: frame.minX + CGFloat(rng.unit()) * frame.width,
                        y: frame.maxY - CGFloat(rng.unit() * rng.unit()) * frame.height)
                    switch roll {
                    case 0..<40: sim.move(point)
                    case 40..<52: sim.drag(point, session: rng.next() % 3 != 0)
                    case 52..<57: sim.release()
                    case 57..<63: sim.audio(rng.next() % 2 == 0)
                    case 63..<65: sim.hotkey()
                    case 65..<67: sim.shelfButton()
                    case 67..<70: sim.items(rng.next() % 2 == 0)
                    case 70..<72: sim.visible(rng.next() % 4 != 0)
                    case 72..<74: sim.dropInside(rng.next() % 2 == 0)
                    case 74..<76:
                        sim.detail(
                            rng.next() % 2 == 0 ? nil : CGRect(origin: point, size: CGSize(width: 200, height: 140)))
                    case 76..<77:
                        sim.record(
                            sim.session.setLayout(
                                rng.next() % 5 == 0 ? nil : NotchGeometry.layout(for: screen), now: sim.now))
                    default: break
                    }
                    sim.advance(Double(rng.next() % 400) / 1_000)

                    let s = sim.session
                    XCTAssertEqual(s.state, s.machine.state)
                    if s.acceptsMouse {
                        XCTAssertTrue(s.state.isExpanded, "\(name)#\(step): collapsed states must pass clicks through")
                        XCTAssertTrue(s.isOverlayVisible)
                    }
                    if !s.isOverlayVisible {
                        XCTAssertEqual(s.state, .dormant, "\(name)#\(step)")
                        XCTAssertNil(s.nextDeadline)
                    }
                    if let deadline = s.nextDeadline {
                        XCTAssertGreaterThan(
                            deadline, sim.now - 1e-9, "\(name)#\(step): stale deadline would spin the timer")
                    }
                    if s.layout != nil {
                        XCTAssertEqual(s.panelFrame.maxY, s.layout!.screenFrame.maxY, accuracy: 1e-9)
                    }
                }
                // Quiet period: everything released -> must settle deterministically.
                sim.release()
                sim.dropInside(false)
                sim.detail(nil)
                sim.audio(false)
                sim.items(false)
                sim.visible(true)
                sim.record(sim.session.setLayout(NotchGeometry.layout(for: screen), now: sim.now))
                if sim.session.inputs.hotkeyPinned { sim.hotkey() }
                if sim.session.isShelfPinned { sim.shelfButton() }
                sim.move(sim.far)
                sim.advance(5)
                XCTAssertEqual(sim.state, .dormant, "\(name): settles once all inputs are idle")
                XCTAssertNil(sim.session.nextDeadline)
            }
        }
    }
}

// MARK: - Hit testing & hover tracker

extension CoveSuite {
    struct InteractionGeometryTests {
        @Test func testLocalGlobalRoundTrip() {
            let panel = CGRect(x: -1500, y: 700, width: 540, height: 326)
            let local = CGRect(x: 300, y: 60, width: 44, height: 44)
            let global = NotchInteraction.globalRect(fromLocal: local, panelFrame: panel)
            XCTAssertEqual(global.maxY, panel.maxY - 60)
            let center = NotchInteraction.localPoint(
                fromGlobal: CGPoint(x: global.midX, y: global.midY), panelFrame: panel)
            XCTAssertEqual(center.x, local.midX, accuracy: 1e-9)
            XCTAssertEqual(center.y, local.midY, accuracy: 1e-9)
        }

        @Test func testProcessCardFitsInsidePanelOnEveryDisplay() {
            for (name, screen) in InteractionScenarioTests.allScreens {
                let metrics = NotchMetrics(layout: NotchGeometry.layout(for: screen))
                XCTAssertTrue(metrics.detailCardFits, name)
                XCTAssertGreaterThanOrEqual(
                    metrics.panelSize.width - metrics.expandedPillSize.width, 2 * 24,
                    "\(name): room for flares + shadow")
            }
        }

        @Test func testDragNearTopBoundaries() {
            let layout = NotchGeometry.layout(for: InteractionScenarioTests.notched())
            let metrics = NotchMetrics(layout: layout)
            let panel = NotchGeometry.anchoredFrame(size: metrics.panelSize, in: layout)
            let top = layout.screenFrame.maxY
            func near(_ x: CGFloat, _ y: CGFloat) -> Bool {
                NotchInteraction.isDragNearTop(
                    CGPoint(x: x, y: y), layout: layout, panelFrame: panel, state: .dormant, metrics: metrics)
            }
            XCTAssertTrue(near(panel.midX, top - 40))
            XCTAssertFalse(near(panel.midX, top - 40.5))
            XCTAssertTrue(near(panel.midX, top))
            XCTAssertFalse(near(panel.midX, top + 5), "above the screen (another display)")
            XCTAssertTrue(near(panel.minX - 119, top - 1))
            XCTAssertFalse(near(panel.minX - 121, top - 1))
        }

    }
}

struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

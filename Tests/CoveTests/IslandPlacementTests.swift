import Foundation
import Testing

@testable import CoveCore

// Tests for placement presets, dragging and where the panel sits on screen.
extension CoveSuite {
    /// Moving the floating island: presets, which way it opens in each part
    /// of the screen, dragging, snapping, staying on screen, hover, and the
    /// panel / SwiftUI geometry agreeing everywhere.
    struct IslandPlacementTests {
        // MARK: Screens

        /// 14" MacBook Pro: 32 pt notch, menu bar 37, Dock at the bottom (70).
        static let laptop: ScreenDescriptor = {
            let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 875),
                safeAreaTopInset: 32,
                auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 656, height: 32),
                auxiliaryTopRightArea: CGRect(x: 856, y: 950, width: 656, height: 32)
            )
        }()

        /// External 1080p display left of the laptop and raised (negative x).
        static let external: ScreenDescriptor = {
            let frame = CGRect(x: -1920, y: 120, width: 1920, height: 1080)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: -1920, y: 120, width: 1920, height: 1055),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil,
                backingScaleFactor: 1)
        }()

        /// Portrait display below the main one, Dock on its left side.
        static let portrait: ScreenDescriptor = {
            let frame = CGRect(x: 200, y: -1920, width: 1080, height: 1920)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: 264, y: -1920, width: 1016, height: 1895),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        }()

        /// 13" Air at its "more space" setting's opposite: small and short.
        static let small: ScreenDescriptor = {
            let frame = CGRect(x: 0, y: 0, width: 1024, height: 640)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: 0, y: 0, width: 1024, height: 615),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        }()

        static let screens: [(String, ScreenDescriptor)] = [
            ("laptop", laptop), ("external", external), ("portrait", portrait), ("small", small),
        ]
        static let states: [NotchState] = [.dormant, .ambientPulse, .hoverTelemetry, .activeShelf]

        static func metrics(_ screen: ScreenDescriptor, _ placement: IslandPlacement) -> (NotchMetrics, NotchLayout) {
            let layout = NotchGeometry.layout(for: screen)
            return (NotchMetrics(layout: layout, style: .floating, placement: placement), layout)
        }

        static func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1e-6 }

        /// `rect` within `area`, edge by edge with a rounding tolerance
        /// (corelibs' `CGRect.contains(CGRect)` compares a recomputed union
        /// and trips over the last bit).
        static func inside(_ rect: CGRect, _ area: CGRect) -> Bool {
            rect.minX >= area.minX - 1e-6 && rect.maxX <= area.maxX + 1e-6
                && rect.minY >= area.minY - 1e-6 && rect.maxY <= area.maxY + 1e-6
        }

        // MARK: The default spot hasn't moved

        @Test func testDefaultSpotIsExactlyWhereItWas() {
            for (name, screen) in Self.screens {
                let (m, layout) = Self.metrics(screen, .topCenter)
                for state in Self.states {
                    // The formula the island used before it could move.
                    let old = NotchGeometry.anchoredFrame(size: m.contentSize(for: state), in: layout)
                        .offsetBy(dx: 0, dy: -m.topInset)
                    let rect = m.contentRect(for: state, in: layout)
                    XCTAssertEqual(rect.minX, old.minX, accuracy: 1e-9, "\(name) \(state)")
                    XCTAssertEqual(rect.maxY, old.maxY, accuracy: 1e-9, "\(name) \(state)")
                    XCTAssertEqual(rect.size, old.size, "\(name) \(state)")
                }
            }
        }

        /// Default spot: the floating panel is flush with the screen's top
        /// like the attached one (style switches morph in place). Moved, it
        /// keeps only the small margin.
        @Test func testPanelFlushWithTheTopOnlyInTheDefaultSpot() {
            for (name, screen) in Self.screens {
                let (m, layout) = Self.metrics(screen, .topCenter)
                XCTAssertEqual(m.panelFrame(in: layout).maxY, layout.screenFrame.maxY, accuracy: 1e-9, name)
                XCTAssertEqual(m.panelInset, m.topInset)
                let moved = m.with(placement: .topRight)
                XCTAssertEqual(moved.panelInset, NotchMetrics.floatingPanelPadding)
                let anchor = moved.anchorPoint(in: layout)
                XCTAssertEqual(
                    moved.panelFrame(in: layout).maxY, anchor.y + NotchMetrics.floatingPanelPadding, accuracy: 1e-9)
                XCTAssertTrue(moved.detailCardFits && m.detailCardFits, name)
            }
        }

        @Test func testAttachedIgnoresPlacement() {
            let layout = NotchGeometry.layout(for: Self.laptop)
            let plain = NotchMetrics(layout: layout, style: .attached)
            for placement in IslandPlacement.presets {
                let m = NotchMetrics(layout: layout, style: .attached, placement: placement)
                XCTAssertEqual(m.panelFrame(in: layout), plain.panelFrame(in: layout), "\(placement.orientationName)")
                for state in Self.states {
                    XCTAssertEqual(m.contentRect(for: state, in: layout), plain.contentRect(for: state, in: layout))
                }
                XCTAssertFalse(m.opensUpward)
            }
        }

        // MARK: Orientation follows the position

        /// The anchored corner / edge never moves while the island opens, and
        /// everything grows away from the screen edge it sits against.
        @Test func testEveryPresetGrowsAwayFromItsEdges() {
            for (name, screen) in Self.screens {
                for placement in IslandPlacement.presets {
                    let (m, layout) = Self.metrics(screen, placement)
                    let anchor = m.anchorPoint(in: layout)
                    let label = "\(name) \(placement.orientationName)"
                    for state in Self.states {
                        let rect = m.contentRect(for: state, in: layout)
                        switch placement.horizontal {
                        case .left: XCTAssertTrue(Self.close(rect.minX, anchor.x), "\(label) \(state) left edge fixed")
                        case .center: XCTAssertTrue(Self.close(rect.midX, anchor.x), "\(label) \(state) centre fixed")
                        case .right:
                            XCTAssertTrue(Self.close(rect.maxX, anchor.x), "\(label) \(state) right edge fixed")
                        }
                        switch placement.vertical {
                        case .top: XCTAssertTrue(Self.close(rect.maxY, anchor.y), "\(label) \(state) top edge fixed")
                        case .bottom:
                            XCTAssertTrue(Self.close(rect.minY, anchor.y), "\(label) \(state) bottom edge fixed")
                        }
                    }
                    let capsule = m.contentRect(for: .dormant, in: layout)
                    let open = m.contentRect(for: .activeShelf, in: layout)
                    switch placement.horizontal {
                    case .left:
                        XCTAssertGreaterThan(open.maxX, capsule.maxX, "\(label) opens rightwards")
                        XCTAssertTrue(Self.close(open.minX, capsule.minX), label)
                    case .right:
                        XCTAssertLessThan(open.minX, capsule.minX, "\(label) opens leftwards")
                        XCTAssertTrue(Self.close(open.maxX, capsule.maxX), label)
                    case .center:
                        XCTAssertTrue(open.minX < capsule.minX && open.maxX > capsule.maxX, "\(label) opens both ways")
                    }
                    if placement.vertical == .top {
                        XCTAssertLessThan(open.minY, capsule.minY, "\(label) opens downwards")
                        XCTAssertFalse(m.opensUpward)
                    } else {
                        XCTAssertGreaterThan(open.maxY, capsule.maxY, "\(label) opens upwards")
                        XCTAssertTrue(m.opensUpward)
                    }
                }
            }
        }

        @Test func testPresetsSitInTheirCorners() {
            let (base, layout) = Self.metrics(Self.laptop, .topCenter)
            let area = NotchMetrics.placementArea(in: layout)
            func capsule(_ p: IslandPlacement) -> CGRect {
                base.with(placement: p).contentRect(for: .dormant, in: layout)
            }
            XCTAssertEqual(capsule(.topLeft).minX, area.minX, accuracy: 1e-9)
            XCTAssertEqual(capsule(.topLeft).maxY, area.maxY, accuracy: 1e-9)
            XCTAssertEqual(capsule(.topRight).maxX, area.maxX, accuracy: 1e-9)
            XCTAssertEqual(capsule(.topRight).maxY, area.maxY, accuracy: 1e-9)
            XCTAssertEqual(capsule(.bottomLeft).minX, area.minX, accuracy: 1e-9)
            XCTAssertEqual(
                capsule(.bottomLeft).minY, 70 + NotchMetrics.floatingGap, accuracy: 1e-9, "sits above the Dock")
            XCTAssertEqual(capsule(.bottomRight).maxX, area.maxX, accuracy: 1e-9)
            XCTAssertEqual(capsule(.bottomCenter).midX, layout.notchRect.midX, accuracy: 1e-9)
            XCTAssertEqual(capsule(.bottomCenter).minY, area.minY, accuracy: 1e-9)
            // Below the notch / menu bar strip, never in it.
            XCTAssertEqual(area.maxY, 982 - 32 - NotchMetrics.floatingGap, accuracy: 1e-9)
        }

        @Test func testDockOnTheSideIsAvoided() {
            let (base, layout) = Self.metrics(Self.portrait, .topLeft)
            let capsule = base.contentRect(for: .activeShelf, in: layout)
            XCTAssertEqual(capsule.minX, 264 + NotchMetrics.floatingGap, accuracy: 1e-9, "starts right of the Dock")
            let right = base.with(placement: .bottomRight).contentRect(for: .activeShelf, in: layout)
            XCTAssertEqual(right.maxX, 1280 - NotchMetrics.floatingGap, accuracy: 1e-9)
            XCTAssertEqual(right.minY, -1920 + NotchMetrics.floatingGap, accuracy: 1e-9)
        }

        // MARK: Always fully on screen

        /// Whatever the placement (presets and a dense grid of dragged spots)
        /// every state and the process list stay inside the usable area.
        @Test func testOpenIslandAndProcessListStayOnScreen() {
            var checked = 0
            for (name, screen) in Self.screens {
                let layout = NotchGeometry.layout(for: screen)
                let area = NotchMetrics.placementArea(in: layout)
                var placements = IslandPlacement.presets
                for h in IslandHorizontalAnchor.allCases {
                    for v in IslandVerticalEdge.allCases {
                        for x in stride(from: 0.0, through: 1.0, by: 0.1) {
                            for y in stride(from: 0.0, through: 1.0, by: 0.1) {
                                placements.append(IslandPlacement(horizontal: h, vertical: v, x: x, y: y))
                            }
                        }
                    }
                }
                for placement in placements {
                    let m = NotchMetrics(layout: layout, style: .floating, placement: placement)
                    let label = "\(name) \(placement.persistedValue)"
                    for state in Self.states {
                        let rect = m.contentRect(for: state, in: layout)
                        XCTAssertTrue(
                            rect.minX >= area.minX - 1e-9 && rect.maxX <= area.maxX + 1e-9
                                && rect.minY >= area.minY - 1e-9 && rect.maxY <= area.maxY + 1e-9,
                            "\(label) \(state) \(rect) leaves \(area)")
                    }
                    // Pill + gap + process list, on the side away from the anchor.
                    let pill = m.contentRect(for: .hoverTelemetry, in: layout)
                    let stack = m.expandedPillSize.height + NotchMetrics.trayGap + NotchMetrics.detailCardMaxHeight
                    let cardFar = m.opensUpward ? pill.minY + stack : pill.maxY - stack
                    XCTAssertTrue(
                        cardFar >= area.minY - 1e-9 && cardFar <= area.maxY + 1e-9, "\(label) process list off screen")
                    checked += 1
                }
            }
            XCTAssertGreaterThan(checked, 2_000)
        }

        // MARK: Panel and SwiftUI agree

        /// `NotchRootView` aligns the content to the anchored side with
        /// `panelHorizontalMargin` / `panelInset` padding. The global rect
        /// the hit-testing uses must land exactly there, for every spot.
        @Test func testPanelLayoutMatchesTheViewAlignment() {
            for (name, screen) in Self.screens {
                for placement in IslandPlacement.presets + [
                    IslandPlacement(horizontal: .right, vertical: .bottom, x: 0.8, y: 0.3)
                ] {
                    let (m, layout) = Self.metrics(screen, placement)
                    let panel = m.panelFrame(in: layout)
                    XCTAssertEqual(panel.size, m.panelSize)
                    let label = "\(name) \(placement.orientationName)"
                    for state in Self.states {
                        let local = m.localContentRect(for: state, in: layout)
                        switch placement.horizontal {
                        case .left:
                            XCTAssertEqual(local.minX, NotchMetrics.panelHorizontalMargin, accuracy: 1e-6, label)
                        case .center: XCTAssertEqual(local.midX, panel.width / 2, accuracy: 1e-6, label)
                        case .right:
                            XCTAssertEqual(
                                panel.width - local.maxX, NotchMetrics.panelHorizontalMargin, accuracy: 1e-6, label)
                        }
                        if placement.vertical == .top {
                            XCTAssertEqual(local.minY, m.panelInset, accuracy: 1e-6, "\(label) \(state)")
                        } else {
                            XCTAssertEqual(panel.height - local.maxY, m.panelInset, accuracy: 1e-6, "\(label) \(state)")
                        }
                        let global = m.contentRect(for: state, in: layout)
                        XCTAssertTrue(Self.inside(global, panel), "\(label) \(state) inside the panel")
                        // Round trip through the hit-testing conversion.
                        let back = NotchInteraction.globalRect(fromLocal: local, panelFrame: panel)
                        XCTAssertEqual(back.minX, global.minX, accuracy: 1e-6)
                        XCTAssertEqual(back.minY, global.minY, accuracy: 1e-6)
                    }
                    XCTAssertTrue(m.detailCardFits, "\(label) process list fits the panel")
                }
            }
        }

        // MARK: Hover

        @Test func testMovedIslandNoLongerReactsAtTheNotch() {
            let (base, layout) = Self.metrics(Self.laptop, .topCenter)
            let notch = layout.notchRect
            let notchPoint = CGPoint(x: notch.midX, y: notch.midY)
            XCTAssertTrue(
                NotchInteraction.hotZone(for: .dormant, metrics: base, layout: layout).contains(notchPoint),
                "default spot: reaching for the notch opens it")
            for placement in IslandPlacement.presets where placement != .topCenter {
                let m = base.with(placement: placement)
                let capsule = m.contentRect(for: .dormant, in: layout)
                for state in [NotchState.dormant, .ambientPulse] {
                    let zone = NotchInteraction.hotZone(for: state, metrics: m, layout: layout)
                    XCTAssertFalse(zone.contains(notchPoint), "\(placement.orientationName): the notch is left alone")
                    XCTAssertTrue(
                        zone.contains(CGPoint(x: capsule.midX, y: capsule.midY)),
                        "\(placement.orientationName): capsule")
                    XCTAssertFalse(
                        zone.contains(CGPoint(x: notch.midX, y: 982 - 60)), "old spot (browser tabs) is free")
                }
            }
        }

        @Test func testCollapsedZoneInsideExpandedZoneEverywhere() {
            for (name, screen) in Self.screens {
                for placement in IslandPlacement.presets {
                    let (m, layout) = Self.metrics(screen, placement)
                    for collapsed in [NotchState.dormant, .ambientPulse] {
                        let small = NotchInteraction.hotZone(for: collapsed, metrics: m, layout: layout)
                        for expanded in [NotchState.hoverTelemetry, .activeShelf] {
                            let large = NotchInteraction.hotZone(for: expanded, metrics: m, layout: layout)
                            XCTAssertTrue(
                                large.contains(small),
                                "\(name) \(placement.orientationName) \(collapsed) in \(expanded)")
                        }
                    }
                }
            }
        }

        /// Hold the pointer still anywhere around the island in every
        /// corner: at most one open/close, never flapping.
        @Test func testPointerHeldStillNeverFlapsInAnyCorner() {
            var checked = 0
            for placement in IslandPlacement.presets {
                let layout = NotchGeometry.layout(for: Self.laptop)
                let m = NotchMetrics(layout: layout, style: .floating, placement: placement)
                let open = m.contentRect(for: .hoverTelemetry, in: layout)
                for x in stride(from: open.minX - 40, through: open.maxX + 40, by: 16) {
                    for y in stride(from: open.minY - 30, through: open.maxY + 30, by: 8) {
                        for audio in [false, true] {
                            var session = NotchSession()
                            var now: TimeInterval = 5_000
                            session.setIslandStyle(.floating, now: now)
                            session.setPlacement(placement, now: now)
                            session.setLayout(layout, now: now)
                            if audio {
                                session.setAudioActive(true, now: now)
                                now += 0.5
                                session.tick(now: now)
                            }
                            session.pointerMoved(to: CGPoint(x: 756, y: 500), now: now)
                            let point = CGPoint(x: x, y: y)
                            var transitions = 0
                            var last = session.state
                            session.pointerMoved(to: point, now: now)
                            var guardCount = 0
                            while true {
                                if session.state != last {
                                    transitions += 1
                                    last = session.state
                                }
                                guard let deadline = session.nextDeadline, deadline <= now + 4 else { break }
                                guardCount += 1
                                if guardCount > 200 {
                                    transitions = 99
                                    break
                                }
                                now = max(now, deadline)
                                session.tick(now: now)
                                session.pointerMoved(to: point, now: now)
                            }
                            XCTAssertLessThanOrEqual(
                                transitions, 1, "\(placement.orientationName) flaps at \(point) audio=\(audio)")
                            if transitions > 1 { return }
                            checked += 1
                        }
                    }
                }
            }
            XCTAssertGreaterThan(checked, 3_000)
        }

        @Test func testShelfDragArmsAtTheMovedCapsule() {
            let (base, layout) = Self.metrics(Self.laptop, .bottomRight)
            let capsule = base.contentRect(for: .dormant, in: layout)
            let panel = base.panelFrame(in: layout)
            func arms(_ p: CGPoint) -> Bool {
                NotchInteraction.isDragNearTop(p, layout: layout, panelFrame: panel, state: .dormant, metrics: base)
            }
            XCTAssertTrue(arms(CGPoint(x: capsule.midX, y: capsule.midY)))
            XCTAssertTrue(arms(CGPoint(x: capsule.midX, y: capsule.maxY + 39)))
            XCTAssertFalse(arms(CGPoint(x: capsule.midX, y: capsule.maxY + 41)))
            XCTAssertFalse(arms(CGPoint(x: layout.notchRect.midX, y: 980)), "the top edge no longer arms it")
        }

        // MARK: Dragging

        /// Session wired like the app, opened by hovering the capsule, with
        /// the pointer on the open island's top bar (where a drag starts).
        static func openSession(_ screen: ScreenDescriptor = laptop, placement: IslandPlacement = .topCenter)
            -> (NotchSession, CGPoint)
        {
            var session = NotchSession()
            let layout = NotchGeometry.layout(for: screen)
            session.setIslandStyle(.floating, now: 0)
            session.setPlacement(placement, now: 0)
            session.setLayout(layout, now: 0)
            let capsule = session.metrics.contentRect(for: .dormant, in: layout)
            session.pointerMoved(to: CGPoint(x: capsule.midX, y: capsule.midY), now: 0)
            var now = 0.0
            while let deadline = session.nextDeadline, deadline <= 1 {
                now = deadline
                session.tick(now: now)
            }
            // The top bar is the pill's first row, whichever way it opens.
            let open = session.metrics.contentRect(for: session.state, in: layout)
            let grip = CGPoint(x: open.midX, y: open.maxY - 12)
            session.pointerMoved(to: grip, now: now)
            return (session, grip)
        }

        @Test func testDraggingMovesTheIslandWithThePointer() throws {
            var (session, grip) = Self.openSession()
            let layout = try XCTUnwrap(session.layout)
            XCTAssertEqual(session.state, .hoverTelemetry, "opened by hovering")
            XCTAssertTrue(session.beginIslandMove(at: grip, now: 1))
            XCTAssertTrue(session.isMovingIsland)
            let before = session.metrics.contentRect(for: session.state, in: layout)
            // A small move stays centred and top-anchored; content follows exactly.
            let delta = CGPoint(x: -60, y: -90)
            session.moveIsland(to: CGPoint(x: grip.x + delta.x, y: grip.y + delta.y), now: 1.1)
            let after = session.metrics.contentRect(for: session.state, in: layout)
            XCTAssertEqual(after.minX - before.minX, delta.x, accuracy: 1e-6)
            XCTAssertEqual(after.minY - before.minY, delta.y, accuracy: 1e-6)
            XCTAssertEqual(session.placement.horizontal, .center)
            XCTAssertEqual(session.placement.vertical, .top)
            XCTAssertTrue(Self.inside(after, session.panelFrame), "panel moved along")
            session.endIslandMove(now: 1.2)
            XCTAssertFalse(session.isMovingIsland)
            XCTAssertEqual(session.state, .hoverTelemetry, "pointer is still on it: stays open")
        }

        @Test func testDraggingIntoEachCornerReorients() throws {
            let cases: [(String, CGPoint, IslandHorizontalAnchor, IslandVerticalEdge)] = [
                ("top right", CGPoint(x: 5_000, y: 5_000), .right, .top),
                ("top left", CGPoint(x: -5_000, y: 5_000), .left, .top),
                ("bottom left", CGPoint(x: -5_000, y: -5_000), .left, .bottom),
                ("bottom right", CGPoint(x: 5_000, y: -5_000), .right, .bottom),
                ("bottom centre", CGPoint(x: 0, y: -5_000), .center, .bottom),
            ]
            for (name, push, horizontal, vertical) in cases {
                var (session, grip) = Self.openSession()
                let layout = try XCTUnwrap(session.layout)
                let area = NotchMetrics.placementArea(in: layout)
                XCTAssertTrue(session.beginIslandMove(at: grip, now: 1))
                // Move in steps, as a real drag does.
                var now = 1.0
                for step in 1...40 {
                    let t = CGFloat(step) / 40
                    now += 1.0 / 60
                    session.moveIsland(to: CGPoint(x: grip.x + push.x * t, y: grip.y + push.y * t), now: now)
                    XCTAssertTrue(session.state.isExpanded, "\(name) step \(step): stays open mid-drag")
                    XCTAssertTrue(session.acceptsMouse, "\(name) step \(step): keeps the mouse mid-drag")
                    let rect = session.metrics.contentRect(for: session.state, in: layout)
                    XCTAssertTrue(Self.inside(rect, area), "\(name) step \(step): stays on screen")
                }
                session.endIslandMove(now: now)
                XCTAssertEqual(session.placement.horizontal, horizontal, name)
                XCTAssertEqual(session.placement.vertical, vertical, name)
                // Pushed past the edges: pinned to them (or centred on the notch).
                let capsule = session.metrics.contentRect(for: .dormant, in: layout)
                switch horizontal {
                case .left: XCTAssertEqual(capsule.minX, area.minX, accuracy: 1e-6, name)
                case .right: XCTAssertEqual(capsule.maxX, area.maxX, accuracy: 1e-6, name)
                case .center: XCTAssertEqual(capsule.midX, layout.notchRect.midX, accuracy: 1e-6, name)
                }
                if vertical == .top {
                    XCTAssertEqual(capsule.maxY, area.maxY, accuracy: 1e-6, name)
                } else {
                    XCTAssertEqual(capsule.minY, area.minY, accuracy: 1e-6, name)
                }
            }
        }

        /// Crossing into another third / half flips the anchor without the
        /// content jumping: it keeps following the pointer 1:1.
        @Test func testReorientingMidDragDoesNotJump() throws {
            var (session, grip) = Self.openSession()
            let layout = try XCTUnwrap(session.layout)
            XCTAssertTrue(session.beginIslandMove(at: grip, now: 1))
            var last = session.metrics.contentRect(for: session.state, in: layout)
            var lastPointer = grip
            var flips = 0
            var lastPlacement = session.placement
            var now = 1.0
            // A slow sweep right and down across the thirds and the middle.
            for step in 1...200 {
                now += 1.0 / 120
                let pointer = CGPoint(x: grip.x + CGFloat(step) * 1.6, y: grip.y - CGFloat(step) * 2.2)
                session.moveIsland(to: pointer, now: now)
                let rect = session.metrics.contentRect(for: session.state, in: layout)
                let p = session.placement
                if p.horizontal != lastPlacement.horizontal || p.vertical != lastPlacement.vertical { flips += 1 }
                lastPlacement = p
                // Unless snapping or an edge got involved, the content moves 1:1.
                let movedX = rect.minX - last.minX
                let movedY = rect.minY - last.minY
                let wantX = pointer.x - lastPointer.x
                let wantY = pointer.y - lastPointer.y
                let snapped = abs(movedX - wantX) > 1e-6 || abs(movedY - wantY) > 1e-6
                if snapped {
                    XCTAssertLessThanOrEqual(abs(movedX - wantX), NotchMetrics.snapDistance + 2, "step \(step) x jump")
                    XCTAssertLessThanOrEqual(abs(movedY - wantY), NotchMetrics.snapDistance + 2, "step \(step) y jump")
                }
                last = rect
                lastPointer = pointer
            }
            XCTAssertGreaterThanOrEqual(flips, 2, "crossed into the right third and the lower half")
            XCTAssertEqual(session.placement.horizontal, .right)
            XCTAssertEqual(session.placement.vertical, .bottom)
        }

        @Test func testSnapsToCentreAndEdges() throws {
            var (session, grip) = Self.openSession(placement: .topRight)
            let layout = try XCTUnwrap(session.layout)
            let area = NotchMetrics.placementArea(in: layout)
            let start = session.metrics.contentRect(for: session.state, in: layout)
            XCTAssertTrue(session.beginIslandMove(at: grip, now: 1))
            // Drop it 15 pt right of the notch's centre line, 10 pt below the top.
            let targetMidX = layout.notchRect.midX + 15
            session.moveIsland(to: CGPoint(x: grip.x + targetMidX - start.midX, y: grip.y - 10), now: 1.1)
            session.endIslandMove(now: 1.2)
            XCTAssertEqual(session.placement, .topCenter, "snapped back under the notch")
            XCTAssertTrue(session.placement.hugsNotch)

            // 18 pt off the left edge snaps to it; 40 pt doesn't.
            var (left, leftGrip) = Self.openSession(placement: .topLeft)
            let leftStart = left.metrics.contentRect(for: left.state, in: layout)
            XCTAssertEqual(leftStart.minX, area.minX, accuracy: 1e-9)
            XCTAssertTrue(left.beginIslandMove(at: leftGrip, now: 1))
            left.moveIsland(to: CGPoint(x: leftGrip.x + 18, y: leftGrip.y - 200), now: 1.1)
            XCTAssertEqual(left.placement.x, 0, "snapped to the edge")
            left.moveIsland(to: CGPoint(x: leftGrip.x + 40, y: leftGrip.y - 200), now: 1.2)
            XCTAssertGreaterThan(left.placement.x, 0, "outside the snap distance")
            left.endIslandMove(now: 1.3)
        }

        @Test func testHeldOpenEvenWhenThePointerOutrunsTheIsland() throws {
            var (session, grip) = Self.openSession()
            XCTAssertTrue(session.beginIslandMove(at: grip, now: 1))
            // The app's mouse monitor sees the new pointer before the island
            // has caught up: a big jump far outside the open panel.
            session.pointerMoved(to: CGPoint(x: grip.x + 700, y: grip.y - 600), now: 1.01)
            session.dragMoved(to: CGPoint(x: grip.x + 700, y: grip.y - 600), isDragSession: false, now: 1.02)
            session.tick(now: 3)
            XCTAssertEqual(session.state, .hoverTelemetry, "never collapses mid-drag")
            XCTAssertTrue(session.acceptsMouse)
            session.moveIsland(to: CGPoint(x: grip.x + 700, y: grip.y - 600), now: 3.1)
            session.endIslandMove(now: 3.2)
            XCTAssertEqual(session.state, .hoverTelemetry, "the island caught up with the pointer")
        }

        @Test func testDragEndsCleanlyAndRefusesWhenItCant() throws {
            var attached = NotchSession()
            attached.setLayout(NotchGeometry.layout(for: Self.laptop), now: 0)
            XCTAssertFalse(attached.beginIslandMove(at: CGPoint(x: 756, y: 960), now: 0), "attached can't move")

            var noScreen = NotchSession()
            noScreen.setIslandStyle(.floating, now: 0)
            XCTAssertFalse(noScreen.beginIslandMove(at: .zero, now: 0), "no layout yet")

            var (session, grip) = Self.openSession()
            XCTAssertFalse(session.beginIslandMove(at: CGPoint(x: CGFloat.nan, y: 0), now: 1), "bad input")
            XCTAssertTrue(session.beginIslandMove(at: grip, now: 1))
            session.moveIsland(to: CGPoint(x: CGFloat.infinity, y: 3), now: 1.1)
            XCTAssertEqual(session.placement, .topCenter, "non-finite pointer ignored")
            session.setOverlayVisible(false, now: 1.2)
            XCTAssertFalse(session.isMovingIsland, "hiding ends the drag")
            XCTAssertFalse(session.acceptsMouse)
            session.setOverlayVisible(true, now: 1.3)

            var (other, otherGrip) = Self.openSession()
            XCTAssertTrue(other.beginIslandMove(at: otherGrip, now: 1))
            other.setLayout(NotchGeometry.layout(for: Self.external), now: 1.1)
            XCTAssertFalse(other.isMovingIsland, "display change ends the drag")
            other.moveIsland(to: CGPoint(x: 0, y: 0), now: 1.2)
            XCTAssertEqual(other.placement, .topCenter, "late moves after the end are ignored")
            other.endIslandMove(now: 1.3)
            other.endIslandMove(now: 1.4)

            var (switching, switchGrip) = Self.openSession()
            XCTAssertTrue(switching.beginIslandMove(at: switchGrip, now: 1))
            switching.setIslandStyle(.attached, now: 1.1)
            XCTAssertFalse(switching.isMovingIsland, "attaching ends the drag")
        }

        @Test func testPlacementSurvivesStyleAndDisplayChanges() throws {
            var session = NotchSession()
            session.setIslandStyle(.floating, now: 0)
            session.setPlacement(.bottomRight, now: 0)
            session.setLayout(NotchGeometry.layout(for: Self.laptop), now: 0)
            session.setIslandStyle(.attached, now: 1)
            XCTAssertEqual(session.placement, .bottomRight, "kept while attached")
            session.setIslandStyle(.floating, now: 2)
            let external = NotchGeometry.layout(for: Self.external)
            session.setLayout(external, now: 3)
            let area = NotchMetrics.placementArea(in: external)
            let capsule = session.metrics.contentRect(for: .dormant, in: external)
            XCTAssertEqual(capsule.maxX, area.maxX, accuracy: 1e-9, "bottom right of the new display")
            XCTAssertEqual(capsule.minY, area.minY, accuracy: 1e-9)
            XCTAssertEqual(session.panelFrame, session.metrics.panelFrame(in: external))
        }

        // MARK: Persistence and values

        @Test func testPersistenceRoundTrip() {
            for placement in IslandPlacement.presets + [
                IslandPlacement(horizontal: .right, vertical: .bottom, x: 0.8125, y: 0.33)
            ] {
                XCTAssertEqual(IslandPlacement(persisted: placement.persistedValue), placement)
            }
            for junk in [
                nil, "", "top", "top center", "sideways center 0.5 1", "top middle 0.5 1",
                "top center nan 1", "top center 0.5 inf", "top center 0.5 1 7",
            ] as [String?] {
                XCTAssertEqual(IslandPlacement(persisted: junk), .topCenter, "\(junk ?? "nil")")
            }
            let clamped = IslandPlacement(persisted: "bottom left -3 9")
            XCTAssertEqual(clamped.x, 0)
            XCTAssertEqual(clamped.y, 1)
            XCTAssertEqual(IslandPlacement(horizontal: .right, vertical: .top, x: .nan, y: .nan), .topRight)
            XCTAssertEqual(
                Set(IslandPlacement.presets.compactMap(\.presetName)).count, IslandPlacement.presets.count,
                "every preset has its own name")
            XCTAssertEqual(IslandPlacement.presets.count, 8)
            XCTAssertNil(IslandPlacement(horizontal: .left, vertical: .top, x: 0.3, y: 1).presetName)
            XCTAssertEqual(IslandPlacement.topRight.orientationName, "top right")
            XCTAssertEqual(IslandPlacement.bottomCenter.orientationName, "bottom centre")
        }

        @Test func testTinyAndDegenerateScreensStayFinite() {
            let tiny = ScreenDescriptor(
                frame: CGRect(x: 0, y: 0, width: 320, height: 240),
                visibleFrame: CGRect(x: 0, y: 0, width: 320, height: 215),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
            let broken = ScreenDescriptor(
                frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                visibleFrame: .zero,
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
            for screen in [tiny, broken] {
                for placement in IslandPlacement.presets {
                    let (m, layout) = Self.metrics(screen, placement)
                    let panel = m.panelFrame(in: layout)
                    XCTAssertTrue(panel.minX.isFinite && panel.minY.isFinite)
                    for state in Self.states {
                        let rect = m.contentRect(for: state, in: layout)
                        XCTAssertTrue(rect.minX.isFinite && rect.minY.isFinite, "\(placement.orientationName)")
                        XCTAssertTrue(
                            Self.inside(rect, panel), "\(placement.orientationName) \(state) inside its panel")
                    }
                }
            }
        }

        /// Random drags, presets, display and style changes: the invariants
        /// hold after every step.
        @Test func testRandomDragFuzz() {
            var rng = PlacementRNG(seed: 0xC0FE)
            let layouts = Self.screens.map { NotchGeometry.layout(for: $0.1) }
            for round in 0..<60 {
                var session = NotchSession()
                var layout = layouts[round % layouts.count]
                var now = 0.0
                session.setIslandStyle(.floating, now: now)
                session.setLayout(layout, now: now)
                session.toggleHotkeyPin(now: now)
                for step in 0..<150 {
                    now += 0.016
                    let pointer = CGPoint(
                        x: layout.screenFrame.minX + CGFloat(rng.unit()) * layout.screenFrame.width * 1.4 - 200,
                        y: layout.screenFrame.minY + CGFloat(rng.unit()) * layout.screenFrame.height * 1.4 - 200)
                    switch rng.next() % 12 {
                    case 0: session.beginIslandMove(at: pointer, now: now)
                    case 1: session.endIslandMove(now: now)
                    case 2: session.setPlacement(IslandPlacement.presets[Int(rng.next() % 6)], now: now)
                    case 3:
                        layout = layouts[Int(rng.next() % UInt64(layouts.count))]
                        session.setLayout(layout, now: now)
                    case 4: session.toggleShelfPinned(now: now)
                    case 5: session.pointerMoved(to: pointer, now: now)
                    default: session.moveIsland(to: pointer, now: now)
                    }
                    let p = session.placement
                    XCTAssertTrue((0...1).contains(p.x) && (0...1).contains(p.y), "round \(round) step \(step)")
                    let m = session.metrics
                    XCTAssertEqual(session.panelFrame, m.panelFrame(in: layout), "round \(round) step \(step)")
                    let area = NotchMetrics.placementArea(in: layout)
                    for state in Self.states {
                        let rect = m.contentRect(for: state, in: layout)
                        XCTAssertTrue(
                            Self.inside(rect, session.panelFrame), "round \(round) step \(step) \(state) in panel")
                        if area.width >= m.maxExtent.width && area.height >= m.maxExtent.height {
                            XCTAssertTrue(
                                Self.inside(rect, area),
                                "round \(round) step \(step) \(state) on screen: \(rect) vs \(area) placement \(session.placement.persistedValue)"
                            )
                        }
                    }
                    if session.isMovingIsland {
                        XCTAssertTrue(session.state.isExpanded || !session.isOverlayVisible, "held open mid-drag")
                    }
                }
            }
        }
    }
}

/// Small deterministic RNG for the fuzz test.
private struct PlacementRNG {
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

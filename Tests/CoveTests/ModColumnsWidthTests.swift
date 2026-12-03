import Foundation
import Testing

@testable import CoveCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif
// Tests for the open island widening for mod side columns (CPU / RAM rings).
extension CoveSuite {
    /// Mod columns add their own width to the open island, so the player
    /// keeps its size. With no mods nothing changes.
    struct ModColumnsWidthTests {
        static let layout = IslandAppearanceTests.layout

        // MARK: Summing the columns

        @Test func testNoColumnsAddNothing() {
            XCTAssertEqual(NotchMetrics.modColumnsWidth(for: []), 0)
            XCTAssertEqual(NotchMetrics.modColumnsWidth(for: [0, 0]), 0, "mods without a column, or without a width")
            XCTAssertEqual(NotchMetrics.modColumnsWidth(for: [.nan, -40, .infinity]), 0, "bad widths are ignored")
        }

        @Test func testEachColumnAddsItsWidthAndOneGap() {
            let gap = NotchMetrics.modColumnSpacing
            XCTAssertEqual(NotchMetrics.modColumnsWidth(for: [120]), 120 + gap)
            XCTAssertEqual(NotchMetrics.modColumnsWidth(for: [120, 0, 60]), 120 + 60 + 2 * gap)
        }

        @Test func testWidthIsClamped() {
            let metrics = NotchMetrics(layout: Self.layout, style: .floating)
            XCTAssertEqual(metrics.with(modColumnsWidth: -5).modColumnsWidth, 0)
            XCTAssertEqual(metrics.with(modColumnsWidth: .nan).modColumnsWidth, 0)
            XCTAssertEqual(metrics.with(modColumnsWidth: 10_000).modColumnsWidth, NotchMetrics.maxModColumnsWidth)
        }

        // MARK: Geometry

        @Test func testWithoutModsTheOpenIslandIsExactlyAsBefore() {
            for style in [IslandStyle.floating, .attached] {
                let plain = NotchMetrics(layout: Self.layout, style: style)
                let none = plain.with(modColumnsWidth: 0)
                XCTAssertEqual(none, plain, "\(style)")
                XCTAssertEqual(none.panelFrame(in: Self.layout), plain.panelFrame(in: Self.layout), "\(style)")
            }
            XCTAssertEqual(
                NotchMetrics(layout: Self.layout, style: .floating).expandedPillSize.width,
                NotchMetrics.floatingExpandedWidth)
        }

        @Test func testColumnsWidenOnlyTheOpenIsland() {
            let extra: CGFloat = 130
            for style in [IslandStyle.floating, .attached] {
                let plain = NotchMetrics(layout: Self.layout, style: style)
                let wide = plain.with(modColumnsWidth: extra)
                XCTAssertEqual(wide.expandedPillSize.width, plain.expandedPillSize.width + extra, "\(style)")
                XCTAssertEqual(wide.expandedPillSize.height, plain.expandedPillSize.height, "\(style)")
                XCTAssertEqual(wide.traySize.width, wide.expandedPillSize.width, "tray follows, \(style)")
                // The closed and playing capsules don't change.
                XCTAssertEqual(wide.pillSize(for: .dormant), plain.pillSize(for: .dormant), "\(style)")
                XCTAssertEqual(wide.pillSize(for: .ambientPulse), plain.pillSize(for: .ambientPulse), "\(style)")
                // The panel grows to hold it, and the process card still fits.
                XCTAssertGreaterThanOrEqual(
                    wide.panelSize.width,
                    wide.contentSize(for: .activeShelf).width + 2 * NotchMetrics.panelHorizontalMargin,
                    "\(style)")
                XCTAssertTrue(wide.detailCardFits, "\(style)")
            }
        }

        @Test func testWidthSurvivesMovesAndStyleRebuilds() {
            let wide = NotchMetrics(layout: Self.layout, style: .floating).with(modColumnsWidth: 100)
            XCTAssertEqual(wide.with(placement: .bottomRight).modColumnsWidth, 100)
            XCTAssertEqual(wide.with(activityLength: 400).modColumnsWidth, 100)
        }

        @Test func testWideIslandStaysOnScreenEverywhere() {
            for (name, screen) in IslandPlacementTests.screens {
                for placement in IslandPlacement.presets {
                    let (plain, layout) = IslandPlacementTests.metrics(screen, placement)
                    let wide = plain.with(modColumnsWidth: NotchMetrics.maxModColumnsWidth)
                    let area = layout.screenFrame
                    for state in IslandPlacementTests.states {
                        let rect = wide.contentRect(for: state, in: layout)
                        XCTAssertTrue(IslandPlacementTests.inside(rect, area), "\(name) \(placement) \(state)")
                    }
                }
            }
        }

        @Test func testColumnsAreCutDownToFitANarrowScreen() {
            let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
            let narrow = ScreenDescriptor(
                frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 640, height: 455),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
            let layout = NotchGeometry.layout(for: narrow)
            for style in [IslandStyle.floating, .attached] {
                var session = NotchSession()
                session.setIslandStyle(style, now: 0)
                session.setLayout(layout, now: 0)
                session.setModColumnsWidth(400, now: 0)
                XCTAssertEqual(session.modColumnsWidth, 400, "asked for, and kept for a bigger screen, \(style)")
                let shown =
                    session.metrics.contentSize(for: .activeShelf).width + 2 * NotchMetrics.panelHorizontalMargin
                XCTAssertLessThanOrEqual(shown, frame.width + 1e-6, "fits, \(style)")
                XCTAssertLessThan(session.metrics.modColumnsWidth, 400, "cut down, \(style)")
                // A wide screen gets the full width back.
                session.setLayout(Self.layout, now: 1)
                XCTAssertEqual(session.metrics.modColumnsWidth, 400, "\(style)")
            }
        }

        // MARK: Session

        @Test func testSessionWidensAndKeepsTheWidthAcrossChanges() {
            for style in [IslandStyle.floating, .attached] {
                var session = NotchSession()
                session.setIslandStyle(style, now: 0)
                session.setLayout(Self.layout, now: 0)
                let plainWidth = session.metrics.expandedPillSize.width
                let plainPanel = session.panelFrame

                session.setModColumnsWidth(120, now: 0)
                XCTAssertEqual(session.modColumnsWidth, 120)
                XCTAssertEqual(session.metrics.expandedPillSize.width, plainWidth + 120, "\(style)")
                // The panel holds the wider island (floating, it may already
                // have had room: it's sized for the longest lyric capsule too).
                XCTAssertGreaterThanOrEqual(session.panelFrame.width, plainPanel.width, "\(style)")
                XCTAssertGreaterThanOrEqual(
                    session.panelFrame.width,
                    session.metrics.expandedPillSize.width + 2 * NotchMetrics.panelHorizontalMargin,
                    "panel follows, \(style)")

                // A display change or a style round trip keeps it.
                session.setLayout(Self.layout, now: 1)
                XCTAssertEqual(session.metrics.modColumnsWidth, 120, "\(style)")
                let other: IslandStyle = style == .floating ? .attached : .floating
                session.setIslandStyle(other, now: 2)
                session.setIslandStyle(style, now: 3)
                XCTAssertEqual(session.metrics.expandedPillSize.width, plainWidth + 120, "\(style)")

                // Mods off: back to exactly the old size.
                session.setModColumnsWidth(0, now: 4)
                XCTAssertEqual(session.metrics.expandedPillSize.width, plainWidth, "\(style)")
                XCTAssertEqual(session.panelFrame, plainPanel, "\(style)")
            }
        }
    }
}

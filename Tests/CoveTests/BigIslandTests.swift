import Foundation
import Testing

@testable import CoveCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif
// Tests for the large open island, lyrics that scale with it, and the
// visualizer filling it.
extension CoveSuite {
    /// The large open island (Settings › Open island size): its sizes, that
    /// only the open island changes, that it stays on every screen and falls
    /// back to standard where it can't, and the lyric and visualizer sizes
    /// that follow it.
    struct BigIslandTests {
        typealias Placement = IslandPlacementTests

        static let laptop = NotchGeometry.layout(for: Placement.laptop)

        /// A 640 x 480 display (a projector, a sidecar screen): too short for
        /// the large island with its process list.
        static let tiny: ScreenDescriptor = {
            let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
            return ScreenDescriptor(
                frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 640, height: 455),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        }()

        static func metrics(
            _ layout: NotchLayout, _ style: IslandStyle, _ size: OpenIslandSize,
            placement: IslandPlacement = .topCenter
        ) -> NotchMetrics {
            NotchMetrics(layout: layout, style: style, placement: placement).with(openSize: size)
        }

        // MARK: Sizes

        @Test func testLargeIslandSizes() {
            let floating = Self.metrics(Self.laptop, .floating, .large)
            XCTAssertEqual(floating.expandedPillSize, CGSize(width: 600, height: 30 + 200))
            XCTAssertEqual(floating.traySize.width, 600, "the shelf tray matches")
            let attached = Self.metrics(Self.laptop, .attached, .large)
            // 200 pt notch + 2 x 230 = 660.
            XCTAssertEqual(attached.expandedPillSize, CGSize(width: 660, height: 32 + 200))
            // Standard is exactly what it always was.
            XCTAssertEqual(
                Self.metrics(Self.laptop, .floating, .standard).expandedPillSize, CGSize(width: 440, height: 190))
            XCTAssertEqual(
                Self.metrics(Self.laptop, .attached, .standard).expandedPillSize, CGSize(width: 500, height: 192))
            XCTAssertEqual(
                NotchMetrics(layout: Self.laptop, style: .floating), Self.metrics(Self.laptop, .floating, .standard),
                "standard is the metrics' default")
        }

        @Test func testOnlyTheOpenIslandGrows() {
            for style in IslandStyle.allCases {
                for placement in IslandPlacement.presets {
                    let standard = Self.metrics(Self.laptop, style, .standard, placement: placement)
                    let large = Self.metrics(Self.laptop, style, .large, placement: placement)
                    for state in [NotchState.dormant, .ambientPulse] {
                        XCTAssertEqual(standard.pillSize(for: state), large.pillSize(for: state), "\(style) \(state)")
                        XCTAssertEqual(
                            standard.contentRect(for: state, in: Self.laptop).size,
                            large.contentRect(for: state, in: Self.laptop).size)
                        XCTAssertEqual(
                            NotchInteraction.hotZone(for: state, metrics: standard, layout: Self.laptop).size,
                            NotchInteraction.hotZone(for: state, metrics: large, layout: Self.laptop).size,
                            "closed hot zone unchanged, \(style) \(state)")
                    }
                    XCTAssertEqual(standard.bannerPillSize, large.bannerPillSize)
                    XCTAssertGreaterThan(large.expandedPillSize.width, standard.expandedPillSize.width)
                    XCTAssertGreaterThan(large.expandedPillSize.height, standard.expandedPillSize.height)
                }
            }
        }

        @Test func testPlacementAndColumnsKeepTheSize() {
            let large = Self.metrics(Self.laptop, .floating, .large).with(modColumnsWidth: 134)
            XCTAssertEqual(large.with(placement: .bottomRight).openSize, .large)
            XCTAssertEqual(large.expandedPillSize.width, 600 + 134, "columns add to the large player")
            XCTAssertEqual(large.playerWidth, 600)
        }

        // MARK: On screen

        /// Every screen, every preset and a grid of dragged spots, floating:
        /// the open island (with tray) and the process list stay inside the
        /// area below the menu bar. Attached: inside the screen, top flush.
        @Test func testLargeIslandStaysOnEveryScreen() {
            var checked = 0
            let screens = Placement.screens + [("tiny", Self.tiny)]
            for (name, screen) in screens {
                let layout = NotchGeometry.layout(for: screen)
                let area = NotchMetrics.placementArea(in: layout)
                var placements = IslandPlacement.presets
                for h in IslandHorizontalAnchor.allCases {
                    for v in IslandVerticalEdge.allCases {
                        for x in stride(from: 0.0, through: 1.0, by: 0.25) {
                            for y in stride(from: 0.0, through: 1.0, by: 0.25) {
                                placements.append(IslandPlacement(horizontal: h, vertical: v, x: x, y: y))
                            }
                        }
                    }
                }
                for placement in placements {
                    let size = NotchMetrics.openSize(.large, fitting: layout, style: .floating, placement: placement)
                    let m = Self.metrics(layout, .floating, size, placement: placement)
                    for state in Placement.states {
                        let rect = m.contentRect(for: state, in: layout)
                        XCTAssertTrue(
                            Placement.inside(rect, area), "\(name) \(placement.persistedValue) \(state) \(rect)")
                    }
                    let pill = m.contentRect(for: .hoverTelemetry, in: layout)
                    let stack = m.expandedPillSize.height + NotchMetrics.trayGap + NotchMetrics.detailCardMaxHeight
                    let cardFar = m.opensUpward ? pill.minY + stack : pill.maxY - stack
                    XCTAssertTrue(
                        cardFar >= area.minY - 1e-6 && cardFar <= area.maxY + 1e-6,
                        "\(name) \(placement.persistedValue) process list off screen")
                    XCTAssertTrue(m.detailCardFits, "\(name) \(placement.persistedValue) card fits the panel")
                    checked += 1
                }
                let size = NotchMetrics.openSize(.large, fitting: layout, style: .attached, placement: .topCenter)
                let attached = Self.metrics(layout, .attached, size)
                for state in Placement.states {
                    let rect = attached.contentRect(for: state, in: layout)
                    XCTAssertTrue(Placement.inside(rect, layout.screenFrame), "\(name) attached \(state) \(rect)")
                    XCTAssertEqual(
                        rect.maxY, layout.screenFrame.maxY, accuracy: 1e-6, "\(name) attached hangs from the top")
                }
            }
            XCTAssertGreaterThan(checked, 400)
        }

        @Test func testLargeFallsBackToStandardWhereItDoesNotFit() {
            for (name, screen) in Placement.screens {
                let layout = NotchGeometry.layout(for: screen)
                for style in IslandStyle.allCases {
                    XCTAssertEqual(
                        NotchMetrics.openSize(.large, fitting: layout, style: style, placement: .topCenter),
                        .large, "\(name) \(style) has room")
                }
            }
            let tiny = NotchGeometry.layout(for: Self.tiny)
            XCTAssertEqual(
                NotchMetrics.openSize(.large, fitting: tiny, style: .floating, placement: .topCenter), .standard)
            XCTAssertEqual(
                NotchMetrics.openSize(.standard, fitting: tiny, style: .floating, placement: .topCenter), .standard)
        }

        // MARK: Session

        @Test func testSessionSwitchesSizeAndKeepsTheState() {
            var session = NotchSession()
            session.setIslandStyle(.floating, now: 0)
            session.setLayout(Self.laptop, now: 0)
            let closedZone = NotchInteraction.hotZone(for: .dormant, metrics: session.metrics, layout: Self.laptop)
            let standardPanel = session.panelFrame
            XCTAssertEqual(
                session.metrics.openSize, .standard, "the session starts standard; the app passes the setting")

            session.setOpenIslandSize(.large, now: 1)
            XCTAssertEqual(session.openIslandSize, .large)
            XCTAssertEqual(session.metrics.openSize, .large)
            XCTAssertEqual(session.metrics.expandedPillSize.width, 600)
            // Floating, the panel grows wider than the longest lyric capsule (560 pt).
            XCTAssertGreaterThan(session.panelFrame.width, standardPanel.width)
            XCTAssertGreaterThan(session.panelFrame.height, standardPanel.height)
            XCTAssertEqual(
                NotchInteraction.hotZone(for: .dormant, metrics: session.metrics, layout: Self.laptop), closedZone,
                "closed hot zone unchanged")
            XCTAssertEqual(session.state, .dormant)

            // Kept across style, placement, columns and display changes.
            session.setIslandStyle(.attached, now: 2)
            XCTAssertEqual(session.metrics.openSize, .large)
            session.setIslandStyle(.floating, now: 3)
            session.setPlacement(.bottomLeft, now: 4)
            XCTAssertEqual(session.metrics.openSize, .large)
            session.setModColumnsWidth(134, now: 5)
            XCTAssertEqual(session.metrics.expandedPillSize.width, 600 + 134)
            // A screen too small for it shows standard, and large comes back.
            session.setLayout(NotchGeometry.layout(for: Self.tiny), now: 6)
            XCTAssertEqual(session.openIslandSize, .large, "the choice is kept")
            XCTAssertEqual(session.metrics.openSize, .standard, "but standard is shown")
            session.setLayout(Self.laptop, now: 7)
            XCTAssertEqual(session.metrics.openSize, .large)

            session.setOpenIslandSize(.standard, now: 8)
            session.setModColumnsWidth(0, now: 9)
            session.setPlacement(.topCenter, now: 10)
            XCTAssertEqual(session.panelFrame, standardPanel, "back to exactly the old panel")
        }

        /// Opening, hovering and closing work the same in the large island:
        /// the open hot zone covers the closed one wherever it sits.
        @Test func testOpenZoneCoversTheClosedOneEverywhere() {
            for style in IslandStyle.allCases {
                for placement in IslandPlacement.presets {
                    let m = Self.metrics(Self.laptop, style, .large, placement: placement)
                    let closed = NotchInteraction.hotZone(for: .ambientPulse, metrics: m, layout: Self.laptop)
                    let open = NotchInteraction.hotZone(for: .hoverTelemetry, metrics: m, layout: Self.laptop)
                    XCTAssertTrue(Placement.inside(closed, open), "\(style) \(placement.orientationName)")
                    let pill = m.contentRect(for: .hoverTelemetry, in: Self.laptop)
                    XCTAssertTrue(
                        Placement.inside(pill, open), "\(style) \(placement.orientationName) island in its zone")
                }
            }
        }

        // MARK: Lyric size

        @Test func testLyricScaleFollowsThePlayer() {
            let scale = PanelLyricsSize.islandScale(player:)
            XCTAssertEqual(scale(CGSize(width: 440, height: 160)), 1, "standard floating")
            XCTAssertEqual(scale(CGSize(width: 500, height: 160)), 1, "standard attached: just as tall")
            XCTAssertEqual(scale(CGSize(width: 600, height: 200)), 1.25, accuracy: 1e-9, "large floating: height-bound")
            XCTAssertEqual(scale(CGSize(width: 660, height: 200)), 1.25, accuracy: 1e-9, "large attached: height-bound")
            XCTAssertEqual(scale(CGSize(width: 200, height: 80)), 0.85, "clamped low")
            XCTAssertEqual(scale(CGSize(width: 2000, height: 1000)), 1.3, "clamped high")
            XCTAssertEqual(scale(CGSize(width: CGFloat.nan, height: 160)), 1)
            XCTAssertEqual(scale(.zero), 1)
            XCTAssertEqual(scale(CGSize(width: CGFloat.infinity, height: 160)), 1)
        }

        @Test func testStandardIslandKeepsItsLyricSizes() {
            for style in IslandStyle.allCases {
                let player = Self.metrics(Self.laptop, style, .standard).playerBodySize
                for size in LyricTextSize.allCases {
                    for alone in [false, true] {
                        XCTAssertEqual(
                            PanelLyricsSize.fontSize(alone: alone, size: size, player: player),
                            PanelLyricsSize.fontSize(alone: alone, size: size), "\(style) \(size) \(alone)")
                    }
                }
            }
        }

        @Test func testLargeIslandLyricsAreBiggerAndTheSettingStillWorks() {
            let player = Self.metrics(Self.laptop, .floating, .large).playerBodySize
            let standard = PanelLyricsSize.fontSize(alone: false, player: player)
            XCTAssertEqual(standard, 17 * 1.25, accuracy: 1e-9)
            XCTAssertEqual(PanelLyricsSize.fontSize(alone: true, player: player), 20 * 1.25, accuracy: 1e-9)
            // The user's choice multiplies on top.
            XCTAssertEqual(
                PanelLyricsSize.fontSize(alone: false, size: .smaller, player: player), standard * 0.86, accuracy: 1e-9)
            XCTAssertEqual(
                PanelLyricsSize.fontSize(alone: false, size: .larger, player: player), standard * 1.1, accuracy: 1e-9)
            // Clamped at both ends.
            let huge = CGSize(width: 4000, height: 4000)
            XCTAssertEqual(
                PanelLyricsSize.fontSize(alone: true, size: .larger, player: huge), 28, "20 x 1.3 x 1.1 = 28.6 -> 28")
            let tinyPlayer = CGSize(width: 100, height: 40)
            XCTAssertGreaterThanOrEqual(
                PanelLyricsSize.fontSize(alone: false, size: .smaller, player: tinyPlayer), 12.4 - 1e-9,
                "17 x 0.85 x 0.86 = 12.4, above the floor")
            XCTAssertEqual(PanelLyricsSize.fontRange, 12...28)
        }

        /// The worst case (a sung line on two rows, shrunk as far as allowed,
        /// plus the next line) fits the smallest lyric area of the island it's
        /// shown in, for every size, both modes and both island sizes.
        @Test func testLyricsFitEveryIsland() {
            for style in IslandStyle.allCases {
                for openSize in OpenIslandSize.allCases {
                    let player = Self.metrics(Self.laptop, style, openSize).playerBodySize
                    let area = PanelLyricsSize.smallestArea(bodyHeight: player.height)
                    for size in LyricTextSize.allCases {
                        for alone in [false, true] {
                            let font = PanelLyricsSize.fontSize(alone: alone, size: size, player: player)
                            XCTAssertTrue(
                                PanelLyricsSize.fits(
                                    fontSize: font, shrinkLimit: PanelLyricsSize.shrinkLimit(for: size),
                                    in: area),
                                "\(style) \(openSize) \(size) alone=\(alone): \(font) pt in \(area) pt")
                        }
                    }
                }
            }
            XCTAssertEqual(PanelLyricsSize.smallestArea(bodyHeight: 160), PanelLyricsSize.smallestArea)
            XCTAssertEqual(PanelLyricsSize.smallestArea(bodyHeight: 200), PanelLyricsSize.smallestArea + 40)
        }

        // MARK: Visualizer

        /// The visualizer area beside the artwork (immersive) in each island:
        /// about 256 x 100 standard, 376 x 136 large.
        static let standardStage = CGSize(width: 256, height: 100)
        static let largeStage = CGSize(width: 376, height: 136)

        static let values: [Float] = (0..<40).map { 0.5 + 0.5 * Float(sin(Double($0) * 0.7)) }
        static let peaks: [Float] = values.map { min($0 + 0.1, 1) }

        @Test func testEveryStyleFillsTheBiggerStage() {
            for style in VisualizerStyle.allCases {
                for stage in [Self.standardStage, Self.largeStage] {
                    let layout = VisualizerGeometry.layout(
                        style: style, values: Self.values, peaks: Self.peaks, size: stage)
                    let bounds = CGRect(origin: .zero, size: stage)
                    for rect in layout.primary + layout.secondary + layout.markers {
                        XCTAssertTrue(Placement.inside(rect, bounds), "\(style) \(stage) \(rect)")
                    }
                    for point in layout.curve + layout.peakCurve {
                        XCTAssertTrue(
                            point.x >= -1e-9 && point.x <= stage.width + 1e-9
                                && point.y >= -1e-9 && point.y <= stage.height + 1e-9, "\(style) \(stage) \(point)")
                    }
                    XCTAssertFalse(layout.isEmpty, "\(style)")
                }
            }
        }

        @Test func testBarsGrowWithTheStage() {
            let ratio = Self.largeStage.width / Self.standardStage.width
            for style in [VisualizerStyle.bars, .mirror, .led] {
                let small = VisualizerGeometry.layout(
                    style: style, values: Self.values, peaks: Self.peaks, size: Self.standardStage)
                let big = VisualizerGeometry.layout(
                    style: style, values: Self.values, peaks: Self.peaks, size: Self.largeStage)
                let smallWidth = (small.primary.first ?? small.secondary[0]).width
                let bigWidth = (big.primary.first ?? big.secondary[0]).width
                XCTAssertEqual(bigWidth / smallWidth, ratio, accuracy: 1e-6, "\(style): bar width follows the width")
                // Same 40 bars spread over the whole width.
                let lastX = (big.primary + big.secondary).map(\.maxX).max() ?? 0
                XCTAssertGreaterThan(
                    lastX, Self.largeStage.width - Self.largeStage.width / 40, "\(style) reaches the right edge")
            }
            // Bars and the wave use the taller stage.
            let small = VisualizerGeometry.layout(style: .bars, values: [1], peaks: [], size: Self.standardStage)
            let big = VisualizerGeometry.layout(style: .bars, values: [1], peaks: [], size: Self.largeStage)
            XCTAssertEqual(big.primary[0].height / small.primary[0].height, 136 / 100, accuracy: 1e-6)
            let smallWave = VisualizerGeometry.layout(style: .wave, values: [1], peaks: [], size: Self.standardStage)
            let bigWave = VisualizerGeometry.layout(style: .wave, values: [1], peaks: [], size: Self.largeStage)
            XCTAssertEqual(bigWave.curve.last?.x, Self.largeStage.width)
            XCTAssertGreaterThan(
                bigWave.baseline - (bigWave.curve.map(\.y).min() ?? 0),
                smallWave.baseline - (smallWave.curve.map(\.y).min() ?? 0))
            XCTAssertGreaterThanOrEqual(
                VisualizerGeometry.ledRows(forHeight: 136), VisualizerGeometry.ledRows(forHeight: 100))
        }

        /// Refilling one layout frame after frame keeps its storage: once it
        /// has seen the extremes at the large size, no array grows again.
        @Test func testRefillingAtTheLargeSizeDoesNotReallocate() {
            let frames: [[Float]] = (0..<60).map { frame in Self.values.map { min($0 * Float(frame % 7) / 6, 1) } }
            let full = [Float](repeating: 1, count: 40)
            let silent = [Float](repeating: 0, count: 40)
            for style in VisualizerStyle.allCases {
                var layout = VisualizerLayout()
                func capacities() -> [Int] {
                    [
                        layout.primary.capacity, layout.secondary.capacity, layout.markers.capacity,
                        layout.curve.capacity, layout.peakCurve.capacity, layout.primaryLevels.capacity,
                    ]
                }
                for values in [full, silent, full] {
                    VisualizerGeometry.build(
                        into: &layout, style: style, values: values, peaks: full, size: Self.largeStage)
                    VisualizerGeometry.build(
                        into: &layout, style: style, values: values, peaks: silent, size: Self.largeStage)
                }
                let warm = capacities()
                for values in frames {
                    VisualizerGeometry.build(
                        into: &layout, style: style, values: values, peaks: Self.peaks, size: Self.largeStage)
                    XCTAssertEqual(capacities(), warm, "\(style) grew an array")
                }
            }
        }
    }
}

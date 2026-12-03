import Foundation
import Testing

@testable import CoveCore

// Tests for island sizes, corner radii and floating versus attached geometry.
extension CoveSuite {
    /// The floating capsule (geometry, hot zones, switching styles) and the
    /// background themes (readability, persistence).
    struct IslandAppearanceTests {
        /// 14" MacBook Pro-like: 1512 x 982, 32 pt notch, 200 pt wide.
        static let screen: ScreenDescriptor = {
            let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
                safeAreaTopInset: 32,
                auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 656, height: 32),
                auxiliaryTopRightArea: CGRect(x: 856, y: 950, width: 656, height: 32)
            )
        }()

        static let layout = NotchGeometry.layout(for: screen)
        static let floating = NotchMetrics(layout: layout, style: .floating)
        static let attached = NotchMetrics(layout: layout, style: .attached)

        static let allStates: [NotchState] = [.dormant, .ambientPulse, .hoverTelemetry, .activeShelf]

        // MARK: Geometry

        @Test func testFloatingSizes() {
            let m = Self.floating
            XCTAssertEqual(m.pillSize(for: .dormant), CGSize(width: 124, height: 30))
            XCTAssertEqual(m.pillSize(for: .ambientPulse), CGSize(width: 228, height: 30))
            XCTAssertEqual(m.pillSize(for: .hoverTelemetry).height, 30 + NotchMetrics.telemetryBodyHeight)
            XCTAssertEqual(m.pillSize(for: .hoverTelemetry).width, NotchMetrics.floatingExpandedWidth)
            XCTAssertLessThan(
                m.pillSize(for: .hoverTelemetry).width, Self.attached.pillSize(for: .hoverTelemetry).width,
                "the open floating panel is tighter than the attached one")
            XCTAssertEqual(m.traySize.width, NotchMetrics.floatingExpandedWidth, "the shelf tray matches")
            XCTAssertEqual(m.topInset, 32 + NotchMetrics.floatingGap)
            XCTAssertEqual(m.headerHeight, NotchMetrics.floatingHeight)
        }

        @Test func testAttachedKeepsTheOriginalGeometry() {
            let m = Self.attached
            XCTAssertEqual(m.topInset, 0)
            XCTAssertEqual(m.pillSize(for: .dormant), Self.layout.notchSize)
            XCTAssertEqual(
                m.pillSize(for: .ambientPulse).width, Self.layout.notchSize.width + 2 * NotchMetrics.ambientExpansion)
            XCTAssertEqual(
                m.pillSize(for: .hoverTelemetry).height, Self.layout.notchSize.height + NotchMetrics.telemetryBodyHeight
            )
            XCTAssertEqual(NotchMetrics(layout: Self.layout), m, "attached is the default")
            for state in Self.allStates {
                XCTAssertEqual(
                    m.contentRect(for: state, in: Self.layout).maxY, Self.screen.frame.maxY,
                    "\(state) is flush with the top edge")
            }
        }

        @Test func testFloatingContentHangsBelowTheMenuBar() {
            let m = Self.floating
            let notch = Self.layout.notchRect
            for state in Self.allStates {
                let rect = m.contentRect(for: state, in: Self.layout)
                XCTAssertEqual(rect.maxY, notch.minY - NotchMetrics.floatingGap, accuracy: 0.001, "\(state)")
                XCTAssertEqual(rect.midX, notch.midX, accuracy: 0.001, "\(state) is centred under the notch")
            }
        }

        @Test func testCornerRadii() {
            XCTAssertEqual(Self.floating.cornerRadii(for: .dormant).top, 15)
            XCTAssertEqual(Self.floating.cornerRadii(for: .ambientPulse).bottom, 15)
            XCTAssertEqual(Self.floating.cornerRadii(for: .hoverTelemetry).top, NotchMetrics.floatingExpandedRadius)
            XCTAssertEqual(Self.attached.cornerRadii(for: .dormant).top, 0)
            XCTAssertEqual(Self.attached.cornerRadii(for: .activeShelf).bottom, NotchMetrics.cornerRadius)
        }

        @Test func testPanelHoldsEveryFloatingState() {
            let m = Self.floating
            let panel = m.panelFrame(in: Self.layout)
            for state in Self.allStates {
                let rect = m.contentRect(for: state, in: Self.layout)
                XCTAssertTrue(
                    rect.minX >= panel.minX && rect.maxX <= panel.maxX
                        && rect.minY >= panel.minY && rect.maxY <= panel.maxY, "\(state) fits the panel")
            }
            XCTAssertTrue(m.detailCardFits)
        }

        // MARK: Hot zones and mouse

        @Test func testFloatingHotZoneCoversCapsuleAndNotch() {
            let m = Self.floating
            let notch = Self.layout.notchRect
            let capsule = m.contentRect(for: .dormant, in: Self.layout)
            for state in [NotchState.dormant, .ambientPulse] {
                let zone = NotchInteraction.hotZone(for: state, metrics: m, layout: Self.layout)
                XCTAssertTrue(zone.contains(CGPoint(x: capsule.midX, y: capsule.midY)), "capsule, \(state)")
                XCTAssertTrue(zone.contains(CGPoint(x: notch.midX, y: notch.midY)), "notch, \(state)")
                XCTAssertTrue(zone.contains(CGPoint(x: notch.midX, y: notch.minY - 3)), "the gap between, \(state)")
                XCTAssertFalse(
                    zone.contains(CGPoint(x: notch.midX, y: capsule.minY - 10)), "below the capsule, \(state)")
                XCTAssertFalse(zone.contains(CGPoint(x: 100, y: 970)), "menu bar far left, \(state)")
            }
        }

        @Test func testFloatingSessionOpensOnHoverAndPassesClicksThroughTheMenuBar() {
            var session = NotchSession()
            var now: TimeInterval = 1_000
            session.setIslandStyle(.floating, now: now)
            session.setLayout(Self.layout, now: now)
            let capsule = session.metrics.contentRect(for: .dormant, in: Self.layout)

            session.pointerMoved(to: CGPoint(x: capsule.midX, y: capsule.midY), now: now)
            XCTAssertEqual(session.state, .dormant, "dwell first")
            while let deadline = session.nextDeadline, deadline <= now + 0.5 {
                now = deadline
                session.tick(now: now)
            }
            XCTAssertEqual(session.state, .hoverTelemetry)

            let panel = session.metrics.contentRect(for: .hoverTelemetry, in: Self.layout)
            session.pointerMoved(to: CGPoint(x: panel.midX, y: panel.midY), now: now)
            XCTAssertTrue(session.acceptsMouse, "the open panel takes clicks")
            session.pointerMoved(to: CGPoint(x: panel.minX + 20, y: Self.screen.frame.maxY - 5), now: now)
            XCTAssertFalse(session.acceptsMouse, "the menu bar above the floating panel stays clickable")
        }

        @Test func testSwitchingStyleKeepsStateAndMovesThePanel() {
            var session = NotchSession()
            session.setLayout(Self.layout, now: 0)
            session.toggleHotkeyPin(now: 0)
            XCTAssertEqual(session.state, .hoverTelemetry)
            let attachedPanel = session.panelFrame

            session.setIslandStyle(.floating, now: 1)
            XCTAssertEqual(session.islandStyle, .floating)
            XCTAssertEqual(session.metrics.style, .floating)
            XCTAssertEqual(session.state, .hoverTelemetry, "switching doesn't close the panel")
            let content = session.metrics.contentRect(for: .hoverTelemetry, in: Self.layout)
            XCTAssertEqual(
                content.maxY, Self.screen.frame.maxY - session.metrics.topInset, accuracy: 1e-9,
                "the open panel hangs just below the menu bar")
            let panel = session.panelFrame
            XCTAssertTrue(
                content.minX >= panel.minX && content.maxX <= panel.maxX
                    && content.minY >= panel.minY && content.maxY <= panel.maxY, "inside the moved panel")
            XCTAssertEqual(
                session.panelFrame.maxY, attachedPanel.maxY, accuracy: 1e-9,
                "in the default spot the panel stays flush with the top, so the styles morph in place")
            XCTAssertGreaterThan(
                session.panelFrame.height, attachedPanel.height, "panel is sized for the tallest stack")

            session.setIslandStyle(.attached, now: 2)
            XCTAssertEqual(session.panelFrame, attachedPanel)
        }

        @Test func testSwitchingStyleBeforeAnyLayoutIsHarmless() {
            var session = NotchSession()
            session.setIslandStyle(.floating, now: 0)
            XCTAssertNil(session.layout)
            XCTAssertEqual(session.panelFrame, .zero)
            session.setLayout(Self.layout, now: 0)
            XCTAssertEqual(session.metrics.style, .floating, "the style survives the first layout")
        }

        @Test func testDragArmsDownToTheFloatingCapsule() {
            let point = CGPoint(x: Self.layout.notchRect.midX, y: Self.screen.frame.maxY - 60)
            let floatingPanel = NotchGeometry.anchoredFrame(size: Self.floating.panelSize, in: Self.layout)
            let attachedPanel = NotchGeometry.anchoredFrame(size: Self.attached.panelSize, in: Self.layout)
            XCTAssertTrue(
                NotchInteraction.isDragNearTop(
                    point, layout: Self.layout, panelFrame: floatingPanel,
                    state: .dormant, metrics: Self.floating))
            XCTAssertFalse(
                NotchInteraction.isDragNearTop(
                    point, layout: Self.layout, panelFrame: attachedPanel,
                    state: .dormant, metrics: Self.attached))
        }

        // MARK: Backgrounds

        static let artworkSamples: [VisualizerPalette?] = [
            nil,
            VisualizerPalette(stops: [RGBAColor(1, 1, 1)]),
            VisualizerPalette(stops: [RGBAColor(hex: 0xFFE600), RGBAColor(hex: 0xFFFFFF)]),
            VisualizerPalette(stops: [RGBAColor(0, 0, 0)]),
            VisualizerTheme.neon.palette,
        ]

        @Test func testEveryBackgroundKeepsWhiteTextReadable() {
            for background in IslandBackground.allCases {
                for expanded in [false, true] {
                    for artwork in Self.artworkSamples {
                        let surface = background.surface(expanded: expanded, artwork: artwork)
                        XCTAssertGreaterThanOrEqual(
                            surface.whiteTextContrast, 4.5,
                            "\(background) expanded=\(expanded) artwork=\(String(describing: artwork))")
                    }
                }
            }
        }

        @Test func testSeeThroughSurfacesAreBlurred() {
            // Translucent without blur would show the desktop raw behind the text.
            for background in IslandBackground.allCases {
                for expanded in [false, true] {
                    let surface = background.surface(expanded: expanded)
                    if surface.fill.contains(where: { $0.color.alpha < 1 }) {
                        XCTAssertTrue(surface.usesBlur, "\(background) expanded=\(expanded)")
                    }
                }
            }
        }

        @Test func testThemesAreDistinct() {
            let names = IslandBackground.allCases.map(\.displayName)
            XCTAssertEqual(Set(names).count, names.count)
            XCTAssertEqual(IslandBackground.allCases.count, 7)
            let looks = IslandBackground.allCases.map { $0.surface(expanded: true) }
            for i in looks.indices {
                for j in looks.indices where j > i {
                    XCTAssertNotEqual(
                        looks[i], looks[j], "\(IslandBackground.allCases[i]) vs \(IslandBackground.allCases[j])")
                }
            }
            XCTAssertTrue(IslandBackground.metallic.surface(expanded: false).brushed)
            XCTAssertTrue(
                IslandBackground.glass.surface(expanded: false).usesBlur, "glass is see-through when resting too")
            XCTAssertFalse(
                IslandBackground.midnight.surface(expanded: false).usesBlur, "the resting Midnight pill is plain black")
            for background in IslandBackground.allCases {
                XCTAssertGreaterThanOrEqual(background.swatch.count, 1)
            }
        }

        @Test func testAlbumFollowsTheArtwork() {
            let warm = VisualizerTheme.ember.palette
            let cool = VisualizerTheme.ocean.palette
            XCTAssertNotEqual(
                IslandBackground.album.surface(expanded: true, artwork: warm),
                IslandBackground.album.surface(expanded: true, artwork: cool))
            XCTAssertEqual(
                IslandBackground.album.surface(expanded: true, artwork: nil),
                IslandBackground.album.surface(expanded: true, artwork: VisualizerTheme.aurora.palette),
                "no artwork falls back to Aurora's colours")
            XCTAssertEqual(
                IslandBackground.metallic.surface(expanded: true, artwork: warm),
                IslandBackground.metallic.surface(expanded: true, artwork: cool),
                "only Album reacts to artwork")
        }

        @Test func testPersistedValues() {
            XCTAssertEqual(IslandStyle(persisted: nil), .floating, "new installs float")
            XCTAssertEqual(IslandStyle(persisted: "sideways"), .floating)
            XCTAssertEqual(IslandStyle(persisted: "attached"), .attached)
            XCTAssertEqual(IslandBackground(persisted: nil), .midnight)
            XCTAssertEqual(IslandBackground(persisted: "nope"), .midnight)
            for background in IslandBackground.allCases {
                XCTAssertEqual(IslandBackground(persisted: background.rawValue), background)
            }
        }

        @Test func testColourMaths() {
            let grey = RGBAColor(1, 1, 1, 0.5).over(RGBAColor(0, 0, 0))
            XCTAssertEqual(grey.red, 0.5, accuracy: 1e-9)
            XCTAssertEqual(grey.alpha, 1)
            XCTAssertEqual(RGBAColor(1, 1, 1).contrastRatio(with: RGBAColor(0, 0, 0)), 21, accuracy: 1e-9)
            XCTAssertEqual(RGBAColor(0.2, 0.4, 0.6).contrastRatio(with: RGBAColor(0.2, 0.4, 0.6)), 1, accuracy: 1e-9)
            XCTAssertEqual(RGBAColor(1, 0, 0).withAlpha(0.3).alpha, 0.3, accuracy: 1e-9)
            XCTAssertEqual(SurfaceStop(RGBAColor(0, 0, 0), 7).location, 1, "locations are clamped")
            XCTAssertEqual(
                IslandSurface(fill: [], rimTop: RGBAColor(0, 0, 0), rimBottom: RGBAColor(0, 0, 0)).fill.count, 1)
        }
    }
}

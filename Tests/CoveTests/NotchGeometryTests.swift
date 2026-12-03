import Foundation
import Testing

@testable import CoveCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif
// Tests for notch geometry on notched and non-notched displays.
extension CoveSuite {
    /// Geometry is tested on `ScreenDescriptor` values (plain snapshots of
    /// `NSScreen`), so no window server is required. Values for the built-in
    /// panels are representative of what AppKit reports in "Default for display"
    /// scaling; the assertions check the *relationships* (gap between the
    /// auxiliary areas, flush top edge) rather than magic numbers alone.
    struct NotchGeometryTests {
        // MARK: - Fixtures

        /// MacBook Pro 14" (3024x1964 @2x -> 1512x982 pt), notch ~ 185x32 pt.
        private func macBookPro14(origin: CGPoint = .zero, localAuxiliaryAreas: Bool = true) -> ScreenDescriptor {
            let frame = CGRect(origin: origin, size: CGSize(width: 1512, height: 982))
            let leftWidth: CGFloat = 663.5
            let rightWidth: CGFloat = 663.5
            let inset: CGFloat = 32
            let base = localAuxiliaryAreas ? CGPoint.zero : origin
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(
                    x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - inset - 5),
                safeAreaTopInset: inset,
                auxiliaryTopLeftArea: CGRect(
                    x: base.x, y: base.y + frame.height - inset, width: leftWidth, height: inset),
                auxiliaryTopRightArea: CGRect(
                    x: base.x + frame.width - rightWidth, y: base.y + frame.height - inset, width: rightWidth,
                    height: inset)
            )
        }

        /// MacBook Pro 16" (3456x2234 @2x -> 1728x1117 pt), notch ~ 200x32 pt.
        private func macBookPro16(origin: CGPoint = .zero) -> ScreenDescriptor {
            let frame = CGRect(origin: origin, size: CGSize(width: 1728, height: 1117))
            let side: CGFloat = 764
            let inset: CGFloat = 32
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(
                    x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - inset - 5),
                safeAreaTopInset: inset,
                auxiliaryTopLeftArea: CGRect(x: 0, y: frame.height - inset, width: side, height: inset),
                auxiliaryTopRightArea: CGRect(
                    x: frame.width - side, y: frame.height - inset, width: side, height: inset)
            )
        }

        /// Notch-less external display with a standard 25 pt menu bar.
        private func externalDisplay(frame: CGRect, menuBar: CGFloat = 25) -> ScreenDescriptor {
            ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - menuBar),
                safeAreaTopInset: 0,
                auxiliaryTopLeftArea: nil,
                auxiliaryTopRightArea: nil,
                backingScaleFactor: 1
            )
        }

        private func assertFlushTop(_ layout: NotchLayout, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(layout.notchRect.maxY, layout.screenFrame.maxY, accuracy: 0.001, file: file, line: line)
            XCTAssertTrue(
                layout.screenFrame.contains(layout.notchRect.insetBy(dx: 0.5, dy: 0.5)), file: file, line: line)
        }

        // MARK: - Hardware notch

        @Test func testMacBookPro14NotchIsGapBetweenAuxiliaryAreas() {
            let screen = macBookPro14()
            let layout = NotchGeometry.layout(for: screen)
            XCTAssertTrue(layout.hasHardwareNotch)
            let gap = screen.auxiliaryTopRightArea!.minX - screen.auxiliaryTopLeftArea!.maxX
            XCTAssertEqual(layout.notchRect.width, gap, accuracy: 0.001)
            XCTAssertEqual(layout.notchRect.width, 185, accuracy: 0.001)
            XCTAssertEqual(layout.notchRect.height, 32)
            XCTAssertEqual(layout.notchRect.minX, 663.5, accuracy: 0.001)
            XCTAssertEqual(layout.notchRect.midX, screen.frame.midX, accuracy: 0.001)
            assertFlushTop(layout)
        }

        @Test func testMacBookPro16Notch() {
            let screen = macBookPro16()
            let layout = NotchGeometry.layout(for: screen)
            XCTAssertTrue(layout.hasHardwareNotch)
            XCTAssertEqual(layout.notchRect, CGRect(x: 764, y: 1117 - 32, width: 200, height: 32))
            assertFlushTop(layout)
        }

        @Test func testNotchMathIsIndependentOfAuxiliaryCoordinateSpace() {
            let origin = CGPoint(x: 1920, y: -300)
            let local = NotchGeometry.layout(for: macBookPro14(origin: origin, localAuxiliaryAreas: true))
            let global = NotchGeometry.layout(for: macBookPro14(origin: origin, localAuxiliaryAreas: false))
            XCTAssertEqual(local, global)
            XCTAssertEqual(local.notchRect.minX, 1920 + 663.5, accuracy: 0.001)
        }

        @Test func testZeroSafeAreaInsetFallsBackToAuxiliaryHeight() {
            var screen = macBookPro14()
            screen.safeAreaTopInset = 0
            let layout = NotchGeometry.layout(for: screen)
            XCTAssertTrue(layout.hasHardwareNotch)
            XCTAssertEqual(layout.notchRect.height, 32)
            assertFlushTop(layout)
        }

        @Test func testZeroInsetAndZeroHeightAuxiliaryFallsBackToIsland() {
            var screen = macBookPro14()
            screen.safeAreaTopInset = 0
            screen.auxiliaryTopLeftArea!.size.height = 0
            screen.auxiliaryTopRightArea!.size.height = 0
            let layout = NotchGeometry.layout(for: screen)
            XCTAssertFalse(layout.hasHardwareNotch)
            assertFlushTop(layout)
        }

        @Test func testImplausibleAuxiliaryAreasFallBackToIsland() {
            var screen = macBookPro14()
            // Overlapping areas -> negative gap.
            screen.auxiliaryTopLeftArea!.size.width = 900
            screen.auxiliaryTopRightArea!.size.width = 900
            XCTAssertFalse(NotchGeometry.layout(for: screen).hasHardwareNotch)

            // Gap wider than half the screen -> not a camera housing.
            screen.auxiliaryTopLeftArea!.size.width = 100
            screen.auxiliaryTopRightArea!.size.width = 100
            XCTAssertFalse(NotchGeometry.layout(for: screen).hasHardwareNotch)

            // Only one auxiliary area reported.
            var lopsided = macBookPro14()
            lopsided.auxiliaryTopRightArea = nil
            XCTAssertFalse(NotchGeometry.layout(for: lopsided).hasHardwareNotch)
        }

        // MARK: - External / fallback

        @Test func testExternalMonitorUsesTopCenterIsland() {
            let screen = externalDisplay(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440))
            let layout = NotchGeometry.layout(for: screen)
            XCTAssertFalse(layout.hasHardwareNotch)
            XCTAssertEqual(layout.notchRect.width, NotchGeometry.islandSize.width)
            XCTAssertEqual(layout.notchRect.height, 25, "island height follows the menu bar")
            XCTAssertEqual(layout.notchRect.midX, 1280, accuracy: 0.001)
            assertFlushTop(layout)
        }

        @Test func testFallbackHeightIgnoresImplausibleMenuBar() {
            // Menu bar hidden (visibleFrame == frame) -> default island height.
            let hidden = externalDisplay(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), menuBar: 0)
            XCTAssertEqual(NotchGeometry.layout(for: hidden).notchRect.height, NotchGeometry.islandSize.height)
            // Dock on top-ish / bogus visible frame -> default island height.
            let bogus = externalDisplay(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), menuBar: 300)
            XCTAssertEqual(NotchGeometry.layout(for: bogus).notchRect.height, NotchGeometry.islandSize.height)
        }

        @Test func testFallbackOnTinyScreenNeverExceedsScreenWidth() {
            let tiny = externalDisplay(frame: CGRect(x: 10, y: 10, width: 120, height: 90))
            let layout = NotchGeometry.layout(for: tiny)
            XCTAssertLessThanOrEqual(layout.notchRect.width, 120)
            XCTAssertGreaterThanOrEqual(layout.notchRect.minX, 10)
            assertFlushTop(layout)
        }

        @Test func testDegenerateZeroSizedScreenDoesNotCrashOrProduceNaN() {
            let zero = ScreenDescriptor(
                frame: .zero, visibleFrame: .zero, safeAreaTopInset: 0,
                auxiliaryTopLeftArea: .zero, auxiliaryTopRightArea: .zero)
            let layout = NotchGeometry.layout(for: zero)
            XCTAssertFalse(layout.hasHardwareNotch)
            for value in [
                layout.notchRect.minX, layout.notchRect.minY, layout.notchRect.width, layout.notchRect.height,
            ] {
                XCTAssertTrue(value.isFinite)
            }
            XCTAssertEqual(layout.notchRect.width, 0)
        }

        // MARK: - Multi-monitor (negative coordinates)

        @Test func testSecondaryDisplayLeftOfPrimaryWithNegativeX() {
            let screen = externalDisplay(frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440))
            let layout = NotchGeometry.layout(for: screen)
            XCTAssertEqual(layout.notchRect.midX, -1280, accuracy: 0.001)
            XCTAssertLessThan(layout.notchRect.maxX, 0)
            assertFlushTop(layout)

            let panel = NotchGeometry.anchoredFrame(size: CGSize(width: 580, height: 300), in: layout)
            XCTAssertEqual(panel.maxY, 1440, accuracy: 0.001)
            XCTAssertEqual(panel.midX, -1280, accuracy: 0.001)
        }

        @Test func testSecondaryDisplayBelowPrimaryWithNegativeY() {
            let screen = externalDisplay(frame: CGRect(x: -400, y: -1080, width: 1920, height: 1080))
            let layout = NotchGeometry.layout(for: screen)
            XCTAssertEqual(
                layout.notchRect.maxY, 0, accuracy: 0.001, "top edge of a display below the primary is y = 0")
            XCTAssertEqual(layout.notchRect.midX, 560, accuracy: 0.001)
            let panel = NotchGeometry.anchoredFrame(size: CGSize(width: 580, height: 300), in: layout)
            XCTAssertEqual(panel.maxY, 0, accuracy: 0.001)
            XCTAssertEqual(panel.minY, -300, accuracy: 0.001)
        }

        @Test func testNotchedLaptopAsSecondaryAboveAndLeft() {
            let layout = NotchGeometry.layout(for: macBookPro16(origin: CGPoint(x: -1728, y: 1440)))
            XCTAssertTrue(layout.hasHardwareNotch)
            XCTAssertEqual(layout.notchRect.minX, -1728 + 764, accuracy: 0.001)
            XCTAssertEqual(layout.notchRect.maxY, 1440 + 1117, accuracy: 0.001)
            let metrics = NotchMetrics(layout: layout)
            let panel = NotchGeometry.anchoredFrame(size: metrics.panelSize, in: layout)
            XCTAssertEqual(panel.maxY, layout.screenFrame.maxY, accuracy: 0.001)
            XCTAssertEqual(panel.midX, layout.notchRect.midX, accuracy: 0.001)
        }

        // MARK: - Anchoring & conversions

        @Test func testAnchoredFrameIsFlushAndCentred() {
            let layout = NotchGeometry.layout(for: macBookPro14())
            let size = CGSize(width: 600, height: 320)
            let frame = NotchGeometry.anchoredFrame(size: size, in: layout)
            XCTAssertEqual(frame.maxY, 982, accuracy: 0.001)
            XCTAssertEqual(frame.midX, layout.notchRect.midX, accuracy: 0.001)
            XCTAssertEqual(frame.size, size)
        }

        @Test func testAnchoredFrameClampsHorizontallyToScreen() {
            let screen = CGRect(x: 100, y: 0, width: 800, height: 600)
            let offCentre = NotchLayout(
                screenFrame: screen,
                notchRect: CGRect(x: 110, y: 570, width: 40, height: 30),
                hasHardwareNotch: false
            )
            let frame = NotchGeometry.anchoredFrame(size: CGSize(width: 300, height: 100), in: offCentre)
            XCTAssertEqual(frame.minX, 100, accuracy: 0.001)
            XCTAssertEqual(frame.maxY, 600, accuracy: 0.001)

            // Wider than the screen: stays centred on the notch (cannot clamp both sides).
            let wide = NotchGeometry.anchoredFrame(size: CGSize(width: 1000, height: 100), in: offCentre)
            XCTAssertEqual(wide.midX, offCentre.notchRect.midX, accuracy: 0.001)
        }

        @Test func testTopLeftLocalRectConversion() {
            let container = CGRect(x: -1000, y: 500, width: 600, height: 300)
            let rect = CGRect(x: -850, y: 768, width: 300, height: 32)  // touches container top
            let local = NotchGeometry.topLeftLocalRect(of: rect, in: container)
            XCTAssertEqual(local, CGRect(x: 150, y: 0, width: 300, height: 32))
        }

        @Test func testGlobalPointFromWindowPoint() {
            let point = NotchGeometry.globalPoint(
                fromWindowPoint: CGPoint(x: 10, y: 20),
                windowFrame: CGRect(x: -500, y: -200, width: 100, height: 100))
            XCTAssertEqual(point, CGPoint(x: -490, y: -180))
        }

        // MARK: - Metrics

        @Test func testMetricsStateSizes() {
            let metrics = NotchMetrics(notchSize: CGSize(width: 185, height: 32), hasHardwareNotch: true)
            XCTAssertEqual(metrics.pillSize(for: .dormant), CGSize(width: 185, height: 32), "dormant adds 0 px")
            XCTAssertEqual(metrics.pillSize(for: .ambientPulse).width, 185 + 64, "ambient widens 32 px per side")
            XCTAssertEqual(metrics.pillSize(for: .ambientPulse).height, 32)
            let expanded = metrics.pillSize(for: .hoverTelemetry)
            XCTAssertGreaterThanOrEqual(expanded.width, NotchMetrics.minimumExpandedWidth)
            XCTAssertEqual(expanded.height, 32 + NotchMetrics.telemetryBodyHeight)
            let shelf = metrics.contentSize(for: .activeShelf)
            XCTAssertEqual(shelf.height, expanded.height + NotchMetrics.trayGap + NotchMetrics.trayHeight)
            for state in [NotchState.dormant, .ambientPulse, .hoverTelemetry, .activeShelf] {
                let content = metrics.contentSize(for: state)
                XCTAssertLessThanOrEqual(content.width, metrics.panelSize.width, "\(state) must fit the panel")
                XCTAssertLessThanOrEqual(content.height, metrics.panelSize.height, "\(state) must fit the panel")
            }
        }

        @Test func testMetricsClampNegativeSizes() {
            let metrics = NotchMetrics(notchSize: CGSize(width: -10, height: -5), hasHardwareNotch: false)
            XCTAssertEqual(metrics.notchSize, .zero)
            XCTAssertEqual(metrics.pillSize(for: .ambientPulse), CGSize(width: 64, height: 0))
        }

        @Test func testContentRectSitsInsideAnchoredPanel() {
            let layout = NotchGeometry.layout(for: macBookPro14(origin: CGPoint(x: -1512, y: -200)))
            let metrics = NotchMetrics(layout: layout)
            let panel = NotchGeometry.anchoredFrame(size: metrics.panelSize, in: layout)
            for state in [NotchState.dormant, .ambientPulse, .hoverTelemetry, .activeShelf] {
                let content = metrics.contentRect(for: state, in: layout)
                // Explicit edge comparisons with tolerance (CGRect.contains on
                // fractional rects differs between CoreGraphics and corelibs).
                XCTAssertGreaterThanOrEqual(content.minX, panel.minX - 0.001, "\(state)")
                XCTAssertLessThanOrEqual(content.maxX, panel.maxX + 0.001, "\(state)")
                XCTAssertGreaterThanOrEqual(content.minY, panel.minY - 0.001, "\(state)")
                XCTAssertLessThanOrEqual(content.maxY, panel.maxY + 0.001, "\(state)")
                XCTAssertEqual(content.maxY, panel.maxY, accuracy: 0.001)
            }
        }
    }
}

import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Plain-value snapshot of an `NSScreen`, so the geometry math is pure and
/// unit-testable without a window server. All rects are in AppKit global
/// screen coordinates: origin at the bottom-left of the primary display, y up.
/// Secondary displays may have negative x and/or y origins.
public struct ScreenDescriptor: Sendable, Equatable {
    public var frame: CGRect
    public var visibleFrame: CGRect
    /// `NSScreen.safeAreaInsets.top` (0 on non-notched displays).
    public var safeAreaTopInset: CGFloat
    /// `NSScreen.auxiliaryTopLeftArea` (nil on non-notched displays).
    public var auxiliaryTopLeftArea: CGRect?
    /// `NSScreen.auxiliaryTopRightArea` (nil on non-notched displays).
    public var auxiliaryTopRightArea: CGRect?
    public var backingScaleFactor: CGFloat

    public init(
        frame: CGRect,
        visibleFrame: CGRect,
        safeAreaTopInset: CGFloat,
        auxiliaryTopLeftArea: CGRect?,
        auxiliaryTopRightArea: CGRect?,
        backingScaleFactor: CGFloat = 2
    ) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTopInset = safeAreaTopInset
        self.auxiliaryTopLeftArea = auxiliaryTopLeftArea
        self.auxiliaryTopRightArea = auxiliaryTopRightArea
        self.backingScaleFactor = backingScaleFactor
    }
}

/// Where the (real or virtual) notch sits on a given screen.
public struct NotchLayout: Sendable, Equatable {
    /// Full frame of the host screen (global coordinates).
    public let screenFrame: CGRect
    /// Hardware camera housing, or the virtual Dynamic-Island slot on
    /// non-notched displays (global coordinates, flush with `screenFrame.maxY`).
    public let notchRect: CGRect
    /// `true` when `notchRect` is a physical cutout.
    public let hasHardwareNotch: Bool
    /// Screen minus the menu bar and the Dock (`NSScreen.visibleFrame`):
    /// where the floating island may be placed. Defaults to the screen
    /// below the notch strip.
    public let visibleFrame: CGRect

    public init(screenFrame: CGRect, notchRect: CGRect, hasHardwareNotch: Bool, visibleFrame: CGRect? = nil) {
        self.screenFrame = screenFrame
        self.notchRect = notchRect
        self.hasHardwareNotch = hasHardwareNotch
        if let visibleFrame, !visibleFrame.isNull, !visibleFrame.isEmpty,
            visibleFrame.minX.isFinite, visibleFrame.minY.isFinite,
            visibleFrame.width.isFinite, visibleFrame.height.isFinite
        {
            self.visibleFrame = visibleFrame
        } else {
            self.visibleFrame = CGRect(
                x: screenFrame.minX, y: screenFrame.minY, width: screenFrame.width,
                height: max(screenFrame.height - notchRect.height, 0))
        }
    }

    public var notchSize: CGSize { notchRect.size }
}

public enum NotchGeometry {
    /// Size of the virtual pill used on displays without a camera housing.
    public static let islandSize = CGSize(width: 190, height: 32)
    /// Accepted menu-bar heights for deriving the island height.
    public static let plausibleMenuBarHeights: ClosedRange<CGFloat> = 22...44

    /// Computes the notch (or fallback island) for `screen`.
    ///
    /// Hardware notch width = `frame.width - topLeft.width - topRight.width`
    /// (equivalently `topRight.minX - topLeft.maxX` in screen-local space).
    /// Using widths makes the math independent of whether AppKit reports the
    /// auxiliary areas in screen-local or global coordinates.
    /// Height = `safeAreaInsets.top`, falling back to the auxiliary areas'
    /// height if the inset is reported as 0.
    public static func layout(for screen: ScreenDescriptor) -> NotchLayout {
        let frame = screen.frame
        if let left = screen.auxiliaryTopLeftArea,
            let right = screen.auxiliaryTopRightArea,
            frame.width > 0
        {
            let width = frame.width - left.width - right.width
            let height =
                screen.safeAreaTopInset > 0
                ? screen.safeAreaTopInset
                : max(left.height, right.height)
            let widthIsPlausible = width > 0 && width <= frame.width * 0.5
            let heightIsPlausible = height > 0 && height <= frame.height * 0.25
            if widthIsPlausible && heightIsPlausible && left.width >= 0 && right.width >= 0 {
                let rect = CGRect(
                    x: frame.minX + left.width,
                    y: frame.maxY - height,
                    width: width,
                    height: height
                )
                return NotchLayout(
                    screenFrame: frame, notchRect: rect, hasHardwareNotch: true,
                    visibleFrame: screen.visibleFrame)
            }
        }
        return fallbackLayout(for: screen)
    }

    /// Top-centre Dynamic-Island slot for non-notched displays.
    public static func fallbackLayout(for screen: ScreenDescriptor) -> NotchLayout {
        let frame = screen.frame
        let menuBarHeight = frame.maxY - screen.visibleFrame.maxY
        let height = plausibleMenuBarHeights.contains(menuBarHeight) ? menuBarHeight : islandSize.height
        let width = min(islandSize.width, max(frame.width, 0))
        let rect = CGRect(
            x: frame.midX - width / 2,
            y: frame.maxY - height,
            width: width,
            height: height
        )
        return NotchLayout(
            screenFrame: frame, notchRect: rect, hasHardwareNotch: false,
            visibleFrame: screen.visibleFrame)
    }

    /// Frame of a window of `size`, horizontally centred on the notch and
    /// anchored flush against the top edge of the screen
    /// (`frame.maxY == screen.maxY`). Clamped horizontally to the screen.
    /// Works for any display arrangement, including negative origins.
    public static func anchoredFrame(size: CGSize, in layout: NotchLayout) -> CGRect {
        let screen = layout.screenFrame
        var x = layout.notchRect.midX - size.width / 2
        if size.width <= screen.width {
            x = min(max(x, screen.minX), screen.maxX - size.width)
        }
        let y = screen.maxY - size.height
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Converts a global (bottom-left origin) rect into the top-left-origin
    /// coordinate space of a container whose global frame is `container`
    /// (i.e. SwiftUI's space inside the panel).
    public static func topLeftLocalRect(of rect: CGRect, in container: CGRect) -> CGRect {
        CGRect(
            x: rect.minX - container.minX,
            y: container.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Converts a window-local AppKit point (bottom-left origin) to global.
    public static func globalPoint(fromWindowPoint point: CGPoint, windowFrame: CGRect) -> CGPoint {
        CGPoint(x: windowFrame.minX + point.x, y: windowFrame.minY + point.y)
    }
}

/// Sizes of every visual state, derived from the notch size.
public struct NotchMetrics: Sendable, Equatable {
    /// Horizontal growth per side in the Ambient Pulse state (spec: 32 px).
    public static let ambientExpansion: CGFloat = 32
    /// Continuous squircle radius of the pill (spec: 24).
    public static let cornerRadius: CGFloat = 24
    /// Height of the telemetry body revealed below the notch line.
    /// Room for the player row and, below it, a full-width visualizer.
    public static let telemetryBodyHeight: CGFloat = 160
    /// Minimum width of the expanded pill.
    public static let minimumExpandedWidth: CGFloat = 500
    /// Extra width per side of the expanded pill beyond the notch.
    public static let expandedSideWidth: CGFloat = 150
    public static let trayHeight: CGFloat = 118
    public static let trayGap: CGFloat = 8
    /// Spare room around content for spring overshoot, the top flares, soft
    /// shadows and the debug label. The panel is transparent and passes
    /// mouse events through everywhere except over visible content, so the
    /// extra room costs nothing.
    public static let panelHorizontalMargin: CGFloat = 32
    public static let panelBottomMargin: CGFloat = 128
    /// Height of the floating process list shown below the pill when a ring
    /// is hovered (must fit inside the panel: see `detailCardFits`).
    public static let detailCardMaxHeight: CGFloat = 230
    /// Distance from the top edge that arms the drop shelf (spec: 40 px).
    public static let dragActivationDistance: CGFloat = 40

    // Floating island (iPhone-style capsule below the menu bar).
    /// Gap between the menu bar / notch and the top of the capsule.
    public static let floatingGap: CGFloat = 6
    /// Height of the resting capsule (and of the expanded panel's top row).
    public static let floatingHeight: CGFloat = 30
    /// Resting capsule width: nothing playing.
    public static let floatingIdleWidth: CGFloat = 124
    /// Capsule width while music plays: artwork left, waveform across the rest.
    public static let floatingActivityWidth: CGFloat = 228
    /// Longest the lying-down capsule gets (a long lyric line).
    public static let floatingMaxActivityLength: CGFloat = 560
    /// Width of the open floating panel (attached uses `minimumExpandedWidth`).
    public static let floatingExpandedWidth: CGFloat = 440
    /// Corner radius of the expanded floating panel.
    public static let floatingExpandedRadius: CGFloat = 26
    /// The large open island (`OpenIslandSize.large`): body height, floating
    /// width, and the attached width beside / at least.
    public static let largeTelemetryBodyHeight: CGFloat = 200
    public static let largeFloatingExpandedWidth: CGFloat = 600
    public static let largeExpandedSideWidth: CGFloat = 230
    public static let largeMinimumExpandedWidth: CGFloat = 660
    /// Gap between the player and each mod column in the open island (the
    /// spacing of the open island's row).
    public static let modColumnSpacing: CGFloat = 14
    /// Most that mod columns may widen the open island by.
    public static let maxModColumnsWidth: CGFloat = 480

    public let notchSize: CGSize
    public let hasHardwareNotch: Bool
    public let style: IslandStyle
    /// Where the floating island sits and which way it opens (ignored when
    /// attached; see `effectivePlacement`).
    public let placement: IslandPlacement
    /// Length of the floating capsule while something plays. Wider when it
    /// carries a line of lyrics (`CapsuleContent.activityLength`). Standing
    /// upright it always uses `floatingActivityWidth`.
    public private(set) var activityLength: CGFloat = 228
    /// Extra width of the open island for mod columns (CPU / RAM rings...),
    /// so they sit beside the player instead of squeezing it. 0 without any.
    /// See `modColumnsWidth(for:)`.
    public private(set) var modColumnsWidth: CGFloat = 0
    /// Standard or large open island. Only the open island changes: the
    /// closed capsule, banners and hot-zone rules are the same for both.
    public private(set) var openSize: OpenIslandSize = .standard

    public init(
        notchSize: CGSize, hasHardwareNotch: Bool, style: IslandStyle = .attached,
        placement: IslandPlacement = .topCenter
    ) {
        self.notchSize = CGSize(width: max(notchSize.width, 0), height: max(notchSize.height, 0))
        self.hasHardwareNotch = hasHardwareNotch
        self.style = style
        self.placement = placement
    }

    public init(layout: NotchLayout, style: IslandStyle = .attached, placement: IslandPlacement = .topCenter) {
        self.init(
            notchSize: layout.notchSize, hasHardwareNotch: layout.hasHardwareNotch, style: style,
            placement: placement)
    }

    /// Same metrics at another placement.
    public func with(placement: IslandPlacement) -> NotchMetrics {
        var moved = NotchMetrics(
            notchSize: notchSize, hasHardwareNotch: hasHardwareNotch, style: style, placement: placement)
        moved.activityLength = activityLength
        moved.modColumnsWidth = modColumnsWidth
        moved.openSize = openSize
        return moved
    }

    /// Same metrics with another open-island size.
    public func with(openSize size: OpenIslandSize) -> NotchMetrics {
        var resized = self
        resized.openSize = size
        return resized
    }

    /// `wanted`, or standard when the large island wouldn't fit this screen
    /// (with its tray or process list, inside the area the floating island
    /// may use; attached counts the same, a little conservatively).
    public static func openSize(
        _ wanted: OpenIslandSize, fitting layout: NotchLayout, style: IslandStyle,
        placement: IslandPlacement
    ) -> OpenIslandSize {
        guard wanted == .large else { return wanted }
        let large = NotchMetrics(layout: layout, style: style, placement: placement).with(openSize: .large)
        let extent = large.maxExtent
        let area = placementArea(in: layout)
        let wide = large.contentSize(for: .activeShelf).width + 2 * panelHorizontalMargin
        return extent.width <= area.width && extent.height <= area.height && wide <= layout.screenFrame.width
            ? .large : .standard
    }

    /// Height of the open island below its top row.
    public var telemetryBodyHeight: CGFloat {
        openSize == .large ? Self.largeTelemetryBodyHeight : Self.telemetryBodyHeight
    }

    /// Width of the open island's player (mod columns not included).
    public var playerWidth: CGFloat {
        switch (style, openSize) {
        case (.floating, .standard): return Self.floatingExpandedWidth
        case (.floating, .large): return Self.largeFloatingExpandedWidth
        case (_, .standard): return max(notchSize.width + 2 * Self.expandedSideWidth, Self.minimumExpandedWidth)
        case (_, .large): return max(notchSize.width + 2 * Self.largeExpandedSideWidth, Self.largeMinimumExpandedWidth)
        }
    }

    /// The player's part of the open island: its width and body height
    /// (what the lyric and visualizer sizes follow).
    public var playerBodySize: CGSize {
        CGSize(width: playerWidth, height: telemetryBodyHeight)
    }

    /// Same metrics with another playing-capsule length (clamped between the
    /// idle capsule and `floatingMaxActivityLength`; non-finite values keep
    /// the default).
    public func with(activityLength length: CGFloat) -> NotchMetrics {
        var resized = self
        let wanted = length.isFinite ? length : Self.floatingActivityWidth
        resized.activityLength = min(max(wanted, Self.floatingIdleWidth), Self.floatingMaxActivityLength)
        return resized
    }

    /// Same metrics with mod columns adding `width` to the open island
    /// (clamped to 0...`maxModColumnsWidth`; non-finite values mean none).
    public func with(modColumnsWidth width: CGFloat) -> NotchMetrics {
        var resized = self
        resized.modColumnsWidth = width.isFinite ? min(max(width, 0), Self.maxModColumnsWidth) : 0
        return resized
    }

    /// `width` cut down, if needed, so the open island and its tray still fit
    /// across the screen with the panel's margins (a very narrow display,
    /// or several column mods). The player then shares what's left.
    public static func modColumnsWidth(
        _ width: CGFloat, fitting layout: NotchLayout, style: IslandStyle,
        placement: IslandPlacement, openSize: OpenIslandSize = .standard
    ) -> CGFloat {
        let base = NotchMetrics(layout: layout, style: style, placement: placement).with(openSize: openSize)
        let wanted = base.with(modColumnsWidth: width)
        let overflow =
            wanted.contentSize(for: .activeShelf).width + 2 * panelHorizontalMargin - layout.screenFrame.width
        guard overflow > 0 else { return wanted.modColumnsWidth }
        return max(wanted.modColumnsWidth - overflow, 0)
    }

    /// What mod columns of these widths add to the open island: each column
    /// plus the gap before it. Columns of zero (or invalid) width add nothing.
    public static func modColumnsWidth(for columnWidths: [CGFloat]) -> CGFloat {
        columnWidths
            .filter { $0.isFinite && $0 > 0 }
            .reduce(0) { $0 + $1 + modColumnSpacing }
    }

    /// Distance from the top of the screen to the top of the content in the
    /// default spot: 0 when attached, menu bar + gap when floating.
    public var topInset: CGFloat {
        style == .floating ? notchSize.height + Self.floatingGap : 0
    }

    /// Height of the expanded pill's top row (status chip, shelf button).
    /// Attached, it lines up with the hardware notch.
    public var headerHeight: CGFloat {
        style == .floating ? Self.floatingHeight : notchSize.height
    }

    /// The closed floating capsule stands upright against a side edge.
    public var isVerticalCapsule: Bool {
        style == .floating && placement.isSideDocked
    }

    /// A floating capsule of `length` along its axis.
    private func capsule(length: CGFloat) -> CGSize {
        isVerticalCapsule
            ? CGSize(width: Self.floatingHeight, height: length)
            : CGSize(width: length, height: Self.floatingHeight)
    }

    public var dormantPillSize: CGSize {
        style == .floating ? capsule(length: Self.floatingIdleWidth) : notchSize
    }

    public var ambientPillSize: CGSize {
        if style == .floating {
            return capsule(length: isVerticalCapsule ? Self.floatingActivityWidth : activityLength)
        }
        return CGSize(width: notchSize.width + 2 * Self.ambientExpansion, height: notchSize.height)
    }

    /// Length of a floating alert / volume banner.
    public static let floatingBannerWidth: CGFloat = 290
    /// Extra width per side for a banner beside the hardware notch.
    public static let attachedBannerWing: CGFloat = 96

    /// Size of the closed island while it shows a short alert: longer than
    /// the playing capsule (taller when it stands upright), or wide wings
    /// beside the notch when attached.
    public var bannerPillSize: CGSize {
        if style == .floating {
            return capsule(length: Self.floatingBannerWidth)
        }
        return CGSize(width: notchSize.width + 2 * Self.attachedBannerWing, height: notchSize.height)
    }

    public var expandedPillSize: CGSize {
        CGSize(
            // Floating, the header no longer straddles the notch, so the
            // panel can be narrower and independent of the notch width.
            // Mod columns widen it by their own width, so the player keeps
            // its usual size.
            width: playerWidth + modColumnsWidth,
            height: headerHeight + telemetryBodyHeight
        )
    }

    /// Top and bottom corner radii for `state`. Attached: square top that
    /// merges with the bezel. Floating: a capsule while resting, a rounded
    /// panel when expanded.
    public func cornerRadii(for state: NotchState) -> (top: CGFloat, bottom: CGFloat) {
        guard style == .floating else { return (0, Self.cornerRadius) }
        let pill = pillSize(for: state)
        let radius = state.isExpanded ? Self.floatingExpandedRadius : min(pill.width, pill.height) / 2
        return (radius, radius)
    }

    public var traySize: CGSize {
        CGSize(width: expandedPillSize.width, height: Self.trayHeight)
    }

    public func pillSize(for state: NotchState) -> CGSize {
        switch state {
        case .dormant: return dormantPillSize
        case .ambientPulse: return ambientPillSize
        case .hoverTelemetry, .activeShelf: return expandedPillSize
        }
    }

    /// Bounding size of everything drawn for `state` (pill + optional tray).
    public func contentSize(for state: NotchState) -> CGSize {
        let pill = pillSize(for: state)
        guard state == .activeShelf else { return pill }
        return CGSize(width: max(pill.width, traySize.width), height: pill.height + Self.trayGap + traySize.height)
    }

    /// Fixed panel size large enough for the biggest state plus margins.
    /// Floating, the panel hangs off the island's anchor (which may be at
    /// the bottom of the screen), so it's sized for the tallest stack.
    public var panelSize: CGSize {
        if style == .floating {
            let extent = maxExtent
            return CGSize(
                width: extent.width + 2 * Self.panelHorizontalMargin,
                height: panelInset + extent.height + Self.floatingPanelFarPadding
            )
        }
        let content = contentSize(for: .activeShelf)
        return CGSize(
            width: content.width + 2 * Self.panelHorizontalMargin,
            height: topInset + content.height + Self.panelBottomMargin
        )
    }

    /// Whether the process card (beside the expanded pill, on the side
    /// facing away from the anchor) fits in the panel.
    public var detailCardFits: Bool {
        panelInset + expandedPillSize.height + Self.trayGap + Self.detailCardMaxHeight <= panelSize.height
    }

    /// Global rect of the visible content for `state`, given the notch layout.
    public func contentRect(for state: NotchState, in layout: NotchLayout) -> CGRect {
        let size = contentSize(for: state)
        guard style == .floating else {
            return NotchGeometry.anchoredFrame(size: size, in: layout).offsetBy(dx: 0, dy: -topInset)
        }
        return Self.rect(of: size, at: anchorPoint(in: layout), placement: placement)
    }

    /// `contentRect` in the panel's SwiftUI space (top-left origin): what
    /// `NotchRootView`'s alignment and padding produce.
    public func localContentRect(for state: NotchState, in layout: NotchLayout) -> CGRect {
        NotchGeometry.topLeftLocalRect(of: contentRect(for: state, in: layout), in: panelFrame(in: layout))
    }
}

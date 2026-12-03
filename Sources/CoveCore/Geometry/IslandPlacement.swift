import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Which side of the floating island stays put while it grows.
public enum IslandHorizontalAnchor: String, Sendable, CaseIterable {
    /// Left edge fixed: grows to the right.
    case left
    /// Centre fixed: grows both ways.
    case center
    /// Right edge fixed: grows to the left.
    case right
}

/// Which edge of the floating island stays put while it grows.
public enum IslandVerticalEdge: String, Sendable, CaseIterable {
    /// Top edge fixed: opens downwards (the tray and process list go below).
    case top
    /// Bottom edge fixed: opens upwards (the tray and process list go above).
    case bottom
}

/// Where the floating island sits on screen and which way it opens.
///
/// The island has an anchor point it never leaves: the corner (or edge
/// middle) that faces the nearest part of the screen. A capsule in the top
/// right corner keeps its top-right corner still and opens down and to the
/// left; one at the bottom middle keeps its bottom edge still and opens
/// upwards. `x` / `y` place that anchor inside the usable part of the
/// screen (below the menu bar, beside / above the Dock), so the position
/// survives resolution and display changes.
public struct IslandPlacement: Sendable, Equatable {
    public let horizontal: IslandHorizontalAnchor
    public let vertical: IslandVerticalEdge
    /// 0 = left edge of the usable area, 1 = right edge.
    public let x: Double
    /// 0 = bottom of the usable area, 1 = top.
    public let y: Double

    public init(horizontal: IslandHorizontalAnchor, vertical: IslandVerticalEdge, x: Double, y: Double) {
        self.horizontal = horizontal
        self.vertical = vertical
        self.x = Self.unit(x, fallback: horizontal == .left ? 0 : (horizontal == .right ? 1 : 0.5))
        self.y = Self.unit(y, fallback: vertical == .top ? 1 : 0)
    }

    private static func unit(_ value: Double, fallback: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : fallback
    }

    // MARK: Presets

    /// Below the menu bar, centred on the notch (the default).
    public static let topCenter = IslandPlacement(horizontal: .center, vertical: .top, x: 0.5, y: 1)
    public static let topLeft = IslandPlacement(horizontal: .left, vertical: .top, x: 0, y: 1)
    public static let topRight = IslandPlacement(horizontal: .right, vertical: .top, x: 1, y: 1)
    public static let bottomLeft = IslandPlacement(horizontal: .left, vertical: .bottom, x: 0, y: 0)
    public static let bottomCenter = IslandPlacement(horizontal: .center, vertical: .bottom, x: 0.5, y: 0)
    public static let bottomRight = IslandPlacement(horizontal: .right, vertical: .bottom, x: 1, y: 0)
    /// Against the left / right edge, a bit above the middle: the closed
    /// capsule stands upright there (see `isSideDocked`).
    public static let leftSide = IslandPlacement(horizontal: .left, vertical: .top, x: 0, y: 0.62)
    public static let rightSide = IslandPlacement(horizontal: .right, vertical: .top, x: 1, y: 0.62)

    /// Menu order (rows of three: top, sides, bottom).
    public static let presets: [IslandPlacement] = [
        .topLeft, .topCenter, .topRight, .leftSide, .rightSide,
        .bottomLeft, .bottomCenter, .bottomRight,
    ]

    /// Menu title for a preset; nil for a position the user dragged to.
    public var presetName: String? {
        switch self {
        case .topCenter: return "Top Center"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomCenter: return "Bottom Center"
        case .bottomRight: return "Bottom Right"
        case .leftSide: return "Left Side"
        case .rightSide: return "Right Side"
        default: return nil
        }
    }

    /// Plain words for the debug overlay and the menu ("top right").
    public var orientationName: String {
        "\(vertical.rawValue) \(horizontal == .center ? "centre" : horizontal.rawValue)"
    }

    /// Pushed against the left or right screen edge somewhere between the
    /// top and bottom (not in a corner). The closed capsule then runs top to
    /// bottom instead of left to right: artwork on top, waveform below.
    public var isSideDocked: Bool {
        let againstSide = (horizontal == .left && x == 0) || (horizontal == .right && x == 1)
        let inCorner = (vertical == .top && y == 1) || (vertical == .bottom && y == 0)
        return againstSide && !inCorner
    }

    /// Centred right under the notch: the only spot where the strip between
    /// the notch and the capsule also opens the island.
    public var hugsNotch: Bool {
        vertical == .top && horizontal == .center && x == 0.5 && y == 1
    }

    // MARK: Persistence

    /// "top right 1 1" - readable in `defaults read com.cove.app`.
    public var persistedValue: String {
        "\(vertical.rawValue) \(horizontal.rawValue) \(x) \(y)"
    }

    /// Anything unreadable falls back to the default spot.
    public init(persisted: String?) {
        let parts = (persisted ?? "").split(separator: " ").map(String.init)
        guard parts.count == 4,
            let vertical = IslandVerticalEdge(rawValue: parts[0]),
            let horizontal = IslandHorizontalAnchor(rawValue: parts[1]),
            let x = Double(parts[2]), x.isFinite,
            let y = Double(parts[3]), y.isFinite
        else {
            self = .topCenter
            return
        }
        self.init(horizontal: horizontal, vertical: vertical, x: x, y: y)
    }
}

// MARK: - Geometry of a placed island

extension NotchMetrics {
    /// Room kept around the content on the anchor side inside the panel
    /// (spring overshoot and the capsule's shadow).
    public static let floatingPanelPadding: CGFloat = 16
    /// Room on the far side, past the tallest content.
    public static let floatingPanelFarPadding: CGFloat = 32
    /// Dragging within this distance of the centre line or a screen edge
    /// snaps to it.
    public static let snapDistance: CGFloat = 24

    /// Placement actually used: attached to the notch there is only one
    /// spot.
    public var effectivePlacement: IslandPlacement {
        style == .floating ? placement : .topCenter
    }

    /// The island opens upwards (tray and process list above the pill).
    public var opensUpward: Bool {
        effectivePlacement.vertical == .bottom
    }

    /// Distance between the panel's anchor-side edge and the content.
    /// Attached (0) and floating in the default spot under the notch (menu
    /// bar + gap) the panel is flush with the top of the screen, exactly as
    /// before the island could move, so switching between the two styles
    /// morphs in place; moved anywhere else it keeps a small margin.
    public var panelInset: CGFloat {
        guard style == .floating, !placement.hugsNotch else { return topInset }
        return Self.floatingPanelPadding
    }

    /// Largest size the open island can take: the widest content and the
    /// tallest stack (pill + tray, or pill + process list). The anchor is
    /// kept far enough from the screen edges for all of it to stay visible.
    public var maxExtent: CGSize {
        let shelf = contentSize(for: .activeShelf)
        let card = expandedPillSize.height + Self.trayGap + Self.detailCardMaxHeight
        let banner = bannerPillSize
        // Room for the longest capsule (a long lyric line) lying down, so a
        // line growing it never moves or resizes the panel.
        let capsule = style == .floating && !isVerticalCapsule ? Self.floatingMaxActivityLength : 0
        return CGSize(width: max(shelf.width, banner.width, capsule), height: max(shelf.height, card, banner.height))
    }

    /// Where the anchor may go: the screen minus the notch / menu bar strip
    /// and the Dock, inset by the floating gap.
    public static func placementArea(in layout: NotchLayout) -> CGRect {
        let screen = layout.screenFrame
        let visible = layout.visibleFrame
        let top = screen.maxY - layout.notchRect.height
        let minX = max(visible.minX, screen.minX) + floatingGap
        let maxX = min(visible.maxX, screen.maxX) - floatingGap
        let minY = max(visible.minY, screen.minY) + floatingGap
        let maxY = top - floatingGap
        guard maxX > minX, maxY > minY else {
            // Degenerate visible frame: fall back to the whole screen.
            return CGRect(
                x: screen.minX, y: screen.minY, width: max(screen.width, 0), height: max(top - screen.minY, 0))
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Global position of the anchor (see `IslandPlacement`), clamped so
    /// the fully open island stays on screen.
    public func anchorPoint(in layout: NotchLayout) -> CGPoint {
        let placement = effectivePlacement
        let area = Self.placementArea(in: layout)
        let extent = maxExtent

        var x = area.minX + CGFloat(placement.x) * area.width
        if placement.horizontal == .center && placement.x == 0.5 {
            // Exactly centred means "under the notch" (which may sit a hair
            // off the screen's middle).
            x = layout.notchRect.midX
        }
        let lowX: CGFloat
        let highX: CGFloat
        let fallbackX: CGFloat
        switch placement.horizontal {
        case .left: (lowX, highX, fallbackX) = (area.minX, area.maxX - extent.width, area.minX)
        case .center: (lowX, highX, fallbackX) = (area.minX + extent.width / 2, area.maxX - extent.width / 2, area.midX)
        case .right: (lowX, highX, fallbackX) = (area.minX + extent.width, area.maxX, area.maxX)
        }
        x = lowX <= highX ? min(max(x, lowX), highX) : fallbackX

        var y = area.minY + CGFloat(placement.y) * area.height
        let lowY: CGFloat
        let highY: CGFloat
        let fallbackY: CGFloat
        switch placement.vertical {
        case .top: (lowY, highY, fallbackY) = (area.minY + extent.height, area.maxY, area.maxY)
        case .bottom: (lowY, highY, fallbackY) = (area.minY, area.maxY - extent.height, area.minY)
        }
        y = lowY <= highY ? min(max(y, lowY), highY) : fallbackY
        return CGPoint(x: x, y: y)
    }

    /// Rect of `size` hanging off `anchor` the way `placement` says.
    public static func rect(of size: CGSize, at anchor: CGPoint, placement: IslandPlacement) -> CGRect {
        let x: CGFloat
        switch placement.horizontal {
        case .left: x = anchor.x
        case .center: x = anchor.x - size.width / 2
        case .right: x = anchor.x - size.width
        }
        let y = placement.vertical == .top ? anchor.y - size.height : anchor.y
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Global frame of the (fixed-size, transparent) panel. Floating, it's
    /// pinned to the anchor so the content sits `panelHorizontalMargin` in
    /// from its anchored side (centred when the anchor is centred) and
    /// `panelInset` in from its anchored edge; `NotchRootView` aligns the
    /// content the same way. Attached, it's flush with the top edge.
    public func panelFrame(in layout: NotchLayout) -> CGRect {
        let size = panelSize
        guard style == .floating else { return NotchGeometry.anchoredFrame(size: size, in: layout) }
        let anchor = anchorPoint(in: layout)
        let x: CGFloat
        switch placement.horizontal {
        case .left: x = anchor.x - Self.panelHorizontalMargin
        case .center: x = anchor.x - size.width / 2
        case .right: x = anchor.x + Self.panelHorizontalMargin - size.width
        }
        let y =
            placement.vertical == .top
            ? anchor.y + panelInset - size.height
            : anchor.y - panelInset
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

// MARK: - Dragging

extension NotchMetrics {
    /// Whether `other` puts everything at the same spot inside the panel,
    /// with only the panel itself somewhere else on screen. Dragging the
    /// island within one part of the screen is like that: the window has to
    /// move, but nothing inside it changes, so SwiftUI needn't re-lay it out
    /// on every mouse event.
    public func sharesLocalLayout(with other: NotchMetrics, in layout: NotchLayout) -> Bool {
        guard other.with(placement: placement) == self else { return false }
        let mine = effectivePlacement
        let theirs = other.effectivePlacement
        guard mine.horizontal == theirs.horizontal, mine.vertical == theirs.vertical,
            mine.isSideDocked == theirs.isSideDocked, mine.hugsNotch == theirs.hugsNotch
        else { return false }
        let panel = panelFrame(in: layout)
        let otherPanel = other.panelFrame(in: layout)
        guard panel.size == otherPanel.size else { return false }
        let anchor = anchorPoint(in: layout)
        let otherAnchor = other.anchorPoint(in: layout)
        return abs((anchor.x - panel.minX) - (otherAnchor.x - otherPanel.minX)) < 0.01
            && abs((anchor.y - panel.minY) - (otherAnchor.y - otherPanel.minY)) < 0.01
    }
}

/// Turns "the user dragged the island here" into a placement: which way it
/// should now open (from which part of the screen it's in) and where its
/// anchor is, with gentle snapping to the centre line and the edges.
public enum IslandMover {
    /// Placement for an island whose current content now covers `rect`
    /// (global). Left / middle / right third of the screen picks the
    /// horizontal anchor, upper / lower half the vertical one; the content
    /// doesn't move when the anchor changes, only which way it grows next.
    public static func placement(forContentRect rect: CGRect, metrics: NotchMetrics, layout: NotchLayout)
        -> IslandPlacement
    {
        let area = NotchMetrics.placementArea(in: layout)
        guard area.width > 0, area.height > 0, rect.midX.isFinite, rect.midY.isFinite else {
            return metrics.effectivePlacement
        }

        let across = (rect.midX - area.minX) / area.width
        let horizontal: IslandHorizontalAnchor = across < 1.0 / 3 ? .left : (across > 2.0 / 3 ? .right : .center)
        let vertical: IslandVerticalEdge = rect.midY >= area.midY ? .top : .bottom

        var anchorX: CGFloat
        switch horizontal {
        case .left: anchorX = rect.minX
        case .center: anchorX = rect.midX
        case .right: anchorX = rect.maxX
        }
        var anchorY = vertical == .top ? rect.maxY : rect.minY

        var snappedCenter = false
        switch horizontal {
        case .left where anchorX - area.minX <= NotchMetrics.snapDistance: anchorX = area.minX
        case .right where area.maxX - anchorX <= NotchMetrics.snapDistance: anchorX = area.maxX
        case .center where abs(anchorX - layout.notchRect.midX) <= NotchMetrics.snapDistance: snappedCenter = true
        default: break
        }
        if vertical == .top, area.maxY - anchorY <= NotchMetrics.snapDistance { anchorY = area.maxY }
        if vertical == .bottom, anchorY - area.minY <= NotchMetrics.snapDistance { anchorY = area.minY }

        let x = snappedCenter ? 0.5 : Double((anchorX - area.minX) / area.width)
        let y = Double((anchorY - area.minY) / area.height)
        let candidate = IslandPlacement(horizontal: horizontal, vertical: vertical, x: x, y: y)

        // Store what's actually shown: if the anchor had to be pulled back
        // on screen, save the pulled-back spot (an exact centre is kept as
        // is, it already maps to the notch).
        let placed = NotchMetrics(
            notchSize: metrics.notchSize, hasHardwareNotch: metrics.hasHardwareNotch,
            style: .floating, placement: candidate
        )
        .with(modColumnsWidth: metrics.modColumnsWidth)
        .with(openSize: metrics.openSize)
        let shown = placed.anchorPoint(in: layout)
        let wanted = CGPoint(
            x: area.minX + CGFloat(candidate.x) * area.width,
            y: area.minY + CGFloat(candidate.y) * area.height)
        let clampedX = !snappedCenter && abs(shown.x - wanted.x) > 0.5
        let clampedY = abs(shown.y - wanted.y) > 0.5
        guard clampedX || clampedY else { return candidate }
        return IslandPlacement(
            horizontal: horizontal,
            vertical: vertical,
            x: clampedX ? Double((shown.x - area.minX) / area.width) : candidate.x,
            y: clampedY ? Double((shown.y - area.minY) / area.height) : candidate.y
        )
    }
}

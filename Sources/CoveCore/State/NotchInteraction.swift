import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Pure pointer / drag / hit-testing rules for the overlay. Everything the
/// app coordinator decides about the mouse lives here so it can be unit- and
/// scenario-tested without a window server.
///
/// Coordinates: "global" = AppKit screen space (bottom-left origin, y up);
/// "local" = the panel's SwiftUI space (top-left origin, y down).
public enum NotchInteraction {
    /// Horizontal slack each side of the panel within which a drag near the
    /// top edge still arms the shelf.
    public static let dragHorizontalTolerance: CGFloat = 120
    /// Extra margin around the expanded content that still counts as inside
    /// (spatial hysteresis: easier to stay open than to open).
    public static let expandedHotZoneMargin: CGFloat = 8

    /// Rect that counts as "pointer inside" for `state`: the notch plus the
    /// ambient wings while collapsed; the visible content (plus margin) while
    /// expanded. The expanded zone is larger, which adds spatial hysteresis
    /// on top of the state machine's temporal debounce.
    ///
    /// Floating, the collapsed zone is the capsule at its playing width (so
    /// it doesn't shift when music starts). In the default spot, right under
    /// the notch, it also runs up to the notch so reaching for the notch out
    /// of habit still opens it; moved anywhere else it's just the capsule,
    /// so the old spot (browser tabs, say) is left alone.
    ///
    /// The expanded zone always contains the collapsed one: any point that
    /// opens the island must also keep it open, or a pointer resting there
    /// opens and closes it forever (floating, the strip between the notch and
    /// the capsule did exactly that).
    public static func hotZone(for state: NotchState, metrics: NotchMetrics, layout: NotchLayout) -> CGRect {
        if state.isExpanded {
            let content = metrics.contentRect(for: state, in: layout)
                .insetBy(dx: -expandedHotZoneMargin, dy: -expandedHotZoneMargin)
            return enclosing(content, collapsedHotZone(metrics: metrics, layout: layout))
        }
        return collapsedHotZone(metrics: metrics, layout: layout)
    }

    /// Smallest rect containing both (CGRect.union, spelled out so it behaves
    /// the same on every platform's CoreGraphics).
    private static func enclosing(_ a: CGRect, _ b: CGRect) -> CGRect {
        let minX = min(a.minX, b.minX)
        let maxX = max(a.maxX, b.maxX)
        let minY = min(a.minY, b.minY)
        let maxY = max(a.maxY, b.maxY)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func collapsedHotZone(metrics: NotchMetrics, layout: NotchLayout) -> CGRect {
        let notch = layout.notchRect
        if metrics.style == .floating {
            let capsule = metrics.contentRect(for: .ambientPulse, in: layout)
            guard metrics.placement.hugsNotch else { return capsule.insetBy(dx: -6, dy: -4) }
            return enclosing(capsule, notch).insetBy(dx: -6, dy: -4)
        }
        let wing = NotchMetrics.ambientExpansion + 6
        return CGRect(
            x: notch.minX - wing,
            y: notch.minY - 4,
            width: notch.width + 2 * wing,
            height: notch.height + 8
        )
    }

    /// Whether a drag-and-drop session at `point` should arm the shelf: within
    /// `dragActivationDistance` (40 px) of the host screen's top edge (of the
    /// floating capsule's top, when floating) and horizontally near the
    /// panel, or already over an open shelf. A floating island moved away
    /// from the notch arms within 40 px of its capsule instead.
    public static func isDragNearTop(
        _ point: CGPoint,
        layout: NotchLayout,
        panelFrame: CGRect,
        state: NotchState,
        metrics: NotchMetrics
    ) -> Bool {
        let screen = layout.screenFrame
        if metrics.style == .floating && !metrics.placement.hugsNotch {
            let capsule = metrics.contentRect(for: .ambientPulse, in: layout)
            let nearCapsule =
                capsule
                .insetBy(dx: -dragHorizontalTolerance, dy: -NotchMetrics.dragActivationDistance)
                .intersection(screen)
            if !nearCapsule.isNull && nearCapsule.contains(point) { return true }
        } else {
            let nearTopEdge =
                point.y >= screen.maxY - metrics.topInset - NotchMetrics.dragActivationDistance
                && point.y <= screen.maxY + 1
                && point.x >= max(panelFrame.minX - dragHorizontalTolerance, screen.minX)
                && point.x <= min(panelFrame.maxX + dragHorizontalTolerance, screen.maxX)
            if nearTopEdge { return true }
        }
        guard state == .activeShelf else { return false }
        return metrics.contentRect(for: .activeShelf, in: layout)
            .insetBy(dx: -24, dy: -24)
            .contains(point)
    }

    /// Mouse pass-through decision. Dormant and Ambient never intercept
    /// clicks. Expanded states accept mouse input only while the pointer is
    /// over visible content, or while a drag session is in flight (so the
    /// drop can land).
    public static func acceptsMouse(
        state: NotchState,
        metrics: NotchMetrics,
        layout: NotchLayout?,
        pointer: CGPoint,
        dragInFlight: Bool,
        overlayVisible: Bool,
        detailRect: CGRect? = nil
    ) -> Bool {
        guard overlayVisible, state.isExpanded, let layout else { return false }
        if dragInFlight { return true }
        if let detailRect, !detailRect.isNull, detailRect.contains(pointer) { return true }
        return metrics.contentRect(for: state, in: layout)
            .insetBy(dx: -2, dy: -2)
            .contains(pointer)
    }

    /// Whether a drop at `point` lands on the visible tray.
    public static func dropZoneContains(
        _ point: CGPoint, state: NotchState, metrics: NotchMetrics, layout: NotchLayout?
    ) -> Bool {
        guard state == .activeShelf, let layout else { return false }
        return metrics.contentRect(for: .activeShelf, in: layout)
            .insetBy(dx: -4, dy: -4)
            .contains(point)
    }

    /// Panel-local SwiftUI rect (top-left origin) -> global AppKit rect.
    public static func globalRect(fromLocal rect: CGRect, panelFrame: CGRect) -> CGRect {
        CGRect(x: panelFrame.minX + rect.minX, y: panelFrame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Global AppKit point -> panel-local SwiftUI point (top-left origin).
    public static func localPoint(fromGlobal point: CGPoint, panelFrame: CGRect) -> CGPoint {
        CGPoint(x: point.x - panelFrame.minX, y: panelFrame.maxY - point.y)
    }
}

import AppKit
import CoveCore
import SwiftUI

/// Owns the overlay `NotchPanel` and its hosting view.
@MainActor
final class NotchPanelController {
    let panel: NotchPanel
    private let hostingView: NotchHostingView

    init(rootView: NotchRootView, dropTarget: NotchDropTarget) {
        panel = NotchPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300))
        hostingView = NotchHostingView(rootView: rootView)
        // The panel size is driven by NotchMetrics, never by SwiftUI content.
        hostingView.sizingOptions = []
        hostingView.dropTarget = dropTarget
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView
    }

    var frame: CGRect { panel.frame }

    /// Moves the panel to `frame` (global AppKit coordinates, from
    /// `NotchMetrics.panelFrame`).
    func setFrame(_ frame: CGRect) {
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true, animate: false)
    }

    /// Moves the panel without redrawing it, when only its position changes
    /// (dragging the island within one part of the screen). `setFrame`
    /// with `display: true` repaints the whole window synchronously, Metal
    /// layer and all, which on every mouse event made dragging lag.
    func move(to frame: CGRect) {
        guard panel.frame != frame else { return }
        if panel.frame.size == frame.size {
            panel.setFrameOrigin(frame.origin)
        } else {
            panel.setFrame(frame, display: true, animate: false)
        }
    }

    /// Applies pending SwiftUI changes now, so content and frame move in
    /// the same display pass.
    func layoutNow() {
        hostingView.layoutSubtreeIfNeeded()
    }

    func setAlpha(_ alpha: CGFloat) {
        panel.alphaValue = alpha
    }

    /// Fades the panel back in (after a jump to a new spot).
    func fadeIn(duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func setIgnoresMouseEvents(_ ignores: Bool) {
        if panel.ignoresMouseEvents != ignores {
            panel.ignoresMouseEvents = ignores
        }
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }

    var isVisible: Bool { panel.isVisible }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}

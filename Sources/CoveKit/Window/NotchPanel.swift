import AppKit

/// Borderless, non-activating, transparent overlay panel that floats above the
/// menu bar and full-screen apps on every Space without ever taking keyboard
/// focus away from the user's editor.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // One level above the menu bar / status window level.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        // Dormant by default: never intercept clicks until expanded.
        ignoresMouseEvents = true
    }

    // Never become key/main: clicks on the pill must not steal keyboard focus.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Prevent AppKit from nudging the panel below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

import AppKit
import CoveCore

/// Bridges `NSScreen` to the pure `NotchGeometry` math.
@MainActor
enum ScreenGeometryProvider {
    /// Snapshot of an `NSScreen` as a pure value.
    static func descriptor(for screen: NSScreen) -> ScreenDescriptor {
        ScreenDescriptor(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTopInset: screen.safeAreaInsets.top,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
            backingScaleFactor: screen.backingScaleFactor
        )
    }

    /// Screen that should host the overlay.
    /// - automatic: the built-in notched display when present (that is where
    ///   the hardware cutout lives), otherwise the main screen.
    /// - main: the display with the menu bar (`NSScreen.screens[0]`; not
    ///   `NSScreen.main`, which is the one with the key window).
    /// - followMouse: `followIndex` (picked by `ScreenFollower`), else the
    ///   screen under the pointer.
    static func preferredScreen(_ preference: DisplayPreference = .automatic, followIndex: Int? = nil) -> NSScreen? {
        let screens = NSScreen.screens
        switch preference {
        case .automatic:
            if let notched = screens.first(where: { NotchGeometry.layout(for: descriptor(for: $0)).hasHardwareNotch }) {
                return notched
            }
            return NSScreen.main ?? screens.first
        case .main:
            return screens.first ?? NSScreen.main
        case .followMouse:
            if let followIndex, screens.indices.contains(followIndex) { return screens[followIndex] }
            let frames = screens.map(\.frame)
            if let index = ScreenFollower.screenIndex(containing: NSEvent.mouseLocation, in: frames) {
                return screens[index]
            }
            return screens.first ?? NSScreen.main
        }
    }

    static func currentLayout(
        _ preference: DisplayPreference = .automatic,
        followIndex: Int? = nil
    ) -> (screen: NSScreen, layout: NotchLayout)? {
        guard let screen = preferredScreen(preference, followIndex: followIndex) else { return nil }
        return (screen, NotchGeometry.layout(for: descriptor(for: screen)))
    }

    /// Index of `screen` in `NSScreen.screens`.
    static func index(of screen: NSScreen) -> Int? {
        NSScreen.screens.firstIndex { $0 === screen }
    }
}

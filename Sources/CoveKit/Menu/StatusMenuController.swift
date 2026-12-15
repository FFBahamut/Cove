import AppKit
import CoveCore

/// What the menu needs to read and do. Implemented by `AppCoordinator`.
@MainActor
protocol StatusMenuHandling: AnyObject {
    var isOverlayVisible: Bool { get }
    var isDebugOverlayEnabled: Bool { get }
    var isTestSignalEnabled: Bool { get }
    var captureStatus: AudioCaptureStatus { get }
    var launchAtLoginState: LaunchAtLoginState { get }
    var visualizerStyle: VisualizerStyle { get }
    var visualizerTheme: VisualizerTheme { get }
    var islandBackground: IslandBackground { get }
    var islandStyle: IslandStyle { get }
    var islandPlacement: IslandPlacement { get }
    var isNowPlayingFromAppsEnabled: Bool { get }
    var nowPlayingDeniedApps: [String] { get }
    var canCheckForUpdates: Bool { get }
    var capsuleContent: CapsuleContent { get }
    /// The playing song's lyric timing nudge (seconds, positive: earlier);
    /// nil without lyrics on screen.
    var lyricsNudge: Double? { get }
    /// Menu entries from the running mods (built fresh each time).
    var modMenuItems: [ModMenuItem] { get }

    func toggleOverlayVisibility()
    func toggleIsland()
    func toggleDebugOverlay()
    func toggleTestSignal()
    func toggleLaunchAtLogin()
    func showPermissions()
    func runAudioDiagnostics()
    func requestAudioAccess()
    func retryAudioCapture()
    func quit()
    func chooseVisualizer(_ style: VisualizerStyle)
    func chooseTheme(_ theme: VisualizerTheme)
    func chooseIslandBackground(_ background: IslandBackground)
    func chooseIslandStyle(_ style: IslandStyle)
    func chooseIslandPlacement(_ placement: IslandPlacement)
    func toggleNowPlayingFromApps()
    func openAutomationSettings()
    func showSettings()
    func chooseCapsuleContent(_ content: CapsuleContent)
    func nudgeLyrics(by delta: Double)
    func resetLyricsNudge()
    func checkForUpdates()
}

/// `NSStatusItem` menu-bar agent UI. The menu is rebuilt each time it opens
/// (`menuNeedsUpdate`) so every checkmark/status line is always current.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private weak var handler: StatusMenuHandling?
    private let modItems = ModMenuBuilder()

    init(handler: StatusMenuHandling) {
        self.handler = handler
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = statusItem.button {
            button.image = StatusIcon.make()
            button.toolTip = "Cove"
        }
        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu
        rebuild()
    }

    func remove() {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    // MARK: Building

    private func rebuild() {
        menu.removeAllItems()
        guard let handler else { return }

        menu.addItem(item("Show Cove", #selector(toggleVisibility), checked: handler.isOverlayVisible, key: ""))
        // Mods (shelf, timer...) add their entries here.
        modItems.reset()
        let fromMods = modItems.makeItems(handler.modMenuItems)
        for entry in fromMods {
            menu.addItem(entry)
        }
        menu.addItem(.separator())

        let capsuleItem = NSMenuItem(
            title: "Playing Capsule: \(handler.capsuleContent.displayName)", action: nil, keyEquivalent: "")
        let capsuleMenu = NSMenu()
        for content in CapsuleContent.allCases {
            let entry = item(
                content.displayName, #selector(chooseCapsuleContent(_:)),
                checked: content == handler.capsuleContent, key: "")
            entry.representedObject = content.rawValue
            entry.image = NSImage(systemSymbolName: content.symbolName, accessibilityDescription: nil)
            capsuleMenu.addItem(entry)
        }
        capsuleItem.submenu = capsuleMenu
        menu.addItem(capsuleItem)

        // Per-song timing, for lyrics running a little ahead or behind.
        if let nudge = handler.lyricsNudge {
            let timingItem = NSMenuItem(title: "Lyrics Timing for This Song", action: nil, keyEquivalent: "")
            let timingMenu = NSMenu()
            let status = NSMenuItem(title: Self.nudgeLabel(nudge), action: nil, keyEquivalent: "")
            status.isEnabled = false
            timingMenu.addItem(status)
            timingMenu.addItem(.separator())
            let step = String(format: "%.2f", LyricsNudges.step)
            timingMenu.addItem(item("Show Earlier (\(step) s)", #selector(nudgeEarlier), checked: false, key: ""))
            timingMenu.addItem(item("Show Later (\(step) s)", #selector(nudgeLater), checked: false, key: ""))
            let reset = item("Reset", #selector(resetNudge), checked: false, key: "")
            reset.isEnabled = nudge != 0
            timingMenu.addItem(reset)
            timingItem.submenu = timingMenu
            menu.addItem(timingItem)
        }

        let styleItem = NSMenuItem(
            title: "Visualizer: \(handler.visualizerStyle.displayName)", action: nil, keyEquivalent: "")
        let styleMenu = NSMenu()
        for style in VisualizerStyle.allCases {
            let entry = item(
                style.displayName, #selector(chooseStyle(_:)), checked: style == handler.visualizerStyle, key: "")
            entry.representedObject = style.rawValue
            entry.image = NSImage(systemSymbolName: style.symbolName, accessibilityDescription: nil)
            styleMenu.addItem(entry)
        }
        styleItem.submenu = styleMenu
        menu.addItem(styleItem)

        let themeItem = NSMenuItem(
            title: "Colours: \(handler.visualizerTheme.displayName)", action: nil, keyEquivalent: "")
        let themeMenu = NSMenu()
        for theme in VisualizerTheme.allCases {
            let entry = item(
                theme.displayName, #selector(chooseTheme(_:)), checked: theme == handler.visualizerTheme, key: "")
            entry.representedObject = theme.rawValue
            // Album Art has no fixed colours: show a photo symbol instead of a swatch.
            entry.image =
                theme.isDynamic
                ? NSImage(systemSymbolName: "photo.fill", accessibilityDescription: theme.displayName)
                : Self.swatch(colors: theme.stops, angle: 0)
            themeMenu.addItem(entry)
        }
        themeItem.submenu = themeMenu
        menu.addItem(themeItem)

        let backgroundItem = NSMenuItem(
            title: "Background: \(handler.islandBackground.displayName)", action: nil, keyEquivalent: "")
        let backgroundMenu = NSMenu()
        for background in IslandBackground.allCases {
            let entry = item(
                background.displayName, #selector(chooseIslandBackground(_:)),
                checked: background == handler.islandBackground, key: "")
            entry.representedObject = background.rawValue
            entry.image = Self.swatch(colors: background.swatch, angle: 90)
            backgroundMenu.addItem(entry)
        }
        backgroundMenu.addItem(.separator())
        for style in IslandStyle.allCases {
            let entry = item(
                style.displayName, #selector(chooseIslandStyle(_:)), checked: style == handler.islandStyle, key: "")
            entry.representedObject = style.rawValue
            backgroundMenu.addItem(entry)
        }
        backgroundItem.submenu = backgroundMenu
        menu.addItem(backgroundItem)

        // Where the floating island sits. Picking a spot while attached
        // switches to the floating island (attached has only the notch).
        let floating = handler.islandStyle == .floating
        let current = handler.islandPlacement
        let positionTitle = floating ? (current.presetName ?? "Custom") : "Notch"
        let positionItem = NSMenuItem(title: "Position: \(positionTitle)", action: nil, keyEquivalent: "")
        let positionMenu = NSMenu()
        for (index, preset) in IslandPlacement.presets.enumerated() {
            // Top row | sides | bottom row.
            if index == 3 || index == 5 { positionMenu.addItem(.separator()) }
            let entry = item(
                preset.presetName ?? preset.orientationName, #selector(chooseIslandPlacement(_:)),
                checked: floating && preset == current, key: "")
            entry.representedObject = preset.persistedValue
            positionMenu.addItem(entry)
        }
        if floating && current.presetName == nil {
            positionMenu.addItem(.separator())
            let custom = NSMenuItem(title: "Custom (\(current.orientationName))", action: nil, keyEquivalent: "")
            custom.state = .on
            custom.isEnabled = false
            positionMenu.addItem(custom)
        }
        positionMenu.addItem(.separator())
        let tip = NSMenuItem(title: "Or drag the open island by its top bar", action: nil, keyEquivalent: "")
        tip.isEnabled = false
        positionMenu.addItem(tip)
        positionItem.submenu = positionMenu
        menu.addItem(positionItem)
        menu.addItem(.separator())

        let header = NSMenuItem(
            title: "Audio: \(handler.isTestSignalEnabled ? "Simulated test signal" : handler.captureStatus.label)",
            action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(
            item("Simulated Test Signal", #selector(toggleTestSignal), checked: handler.isTestSignalEnabled, key: ""))
        if handler.captureStatus != .running && handler.captureStatus != .standby {
            menu.addItem(item("Retry Audio Capture", #selector(retryCapture), checked: false, key: ""))
        }
        menu.addItem(item("Audio Diagnostics…", #selector(runDiagnostics), checked: false, key: ""))
        menu.addItem(
            item(
                "Now Playing from Spotify, Music & Browsers", #selector(toggleNowPlaying),
                checked: handler.isNowPlayingFromAppsEnabled, key: ""))
        let denied = handler.nowPlayingDeniedApps
        if handler.isNowPlayingFromAppsEnabled && !denied.isEmpty {
            menu.addItem(
                item(
                    "Allow Access for \(denied.joined(separator: ", "))…", #selector(openAutomation), checked: false,
                    key: ""))
        }
        menu.addItem(.separator())

        let permissionsItem = NSMenuItem(title: "Permissions", action: nil, keyEquivalent: "")
        let permissionsMenu = NSMenu()
        // The preflight is cached per process; working capture is proof too.
        let screen =
            PermissionsManager.audioAccessGranted
            || handler.captureStatus == .running || handler.captureStatus == .standby
        let accessibility = PermissionsManager.accessibilityGranted
        let screenItem = item(
            "\(CaptureBackend.permissionName): \(screen ? "Granted ✓" : "Not Granted — Request…")",
            #selector(requestAudioAccess), checked: false, key: "")
        screenItem.isEnabled = !screen
        permissionsMenu.addItem(screenItem)
        let axItem = NSMenuItem(
            title: "Accessibility (optional): \(accessibility ? "Granted ✓" : "Not Granted")", action: nil,
            keyEquivalent: "")
        axItem.isEnabled = false
        permissionsMenu.addItem(axItem)
        permissionsMenu.addItem(.separator())
        permissionsMenu.addItem(item("Permission Status…", #selector(showPermissions), checked: false, key: ""))
        permissionsItem.submenu = permissionsMenu
        menu.addItem(permissionsItem)

        menu.addItem(item("Debug Overlay", #selector(toggleDebug), checked: handler.isDebugOverlayEnabled, key: "d"))

        let launchState = handler.launchAtLoginState
        let launchItem = item(
            "Launch at Login", #selector(toggleLaunchAtLogin), checked: launchState == .enabled, key: "")
        launchItem.isEnabled = launchState != .unavailable
        if launchState == .requiresApproval {
            launchItem.title = "Launch at Login (needs approval)"
            launchItem.state = .mixed
        }
        menu.addItem(launchItem)

        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(showSettings), checked: false, key: ","))
        if handler.canCheckForUpdates {
            menu.addItem(item("Check for Updates…", #selector(checkForUpdates), checked: false, key: ""))
        }
        let openIsland = item("Open Island", #selector(toggleIsland), checked: false, key: "n")
        openIsland.keyEquivalentModifierMask = [.option]
        menu.addItem(openIsland)
        menu.addItem(item("Quit Cove", #selector(quit), checked: false, key: "q"))
    }

    private func item(_ title: String, _ action: Selector, checked: Bool, key: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = self
        menuItem.state = checked ? .on : .off
        menuItem.isEnabled = true
        return menuItem
    }

    // MARK: Actions

    @objc private func toggleVisibility() { handler?.toggleOverlayVisibility() }
    @objc private func toggleIsland() { handler?.toggleIsland() }
    @objc private func toggleTestSignal() { handler?.toggleTestSignal() }
    @objc private func retryCapture() { handler?.retryAudioCapture() }
    @objc private func runDiagnostics() { handler?.runAudioDiagnostics() }
    @objc private func requestAudioAccess() { handler?.requestAudioAccess() }
    @objc private func showPermissions() { handler?.showPermissions() }
    @objc private func toggleDebug() { handler?.toggleDebugOverlay() }
    @objc private func toggleLaunchAtLogin() { handler?.toggleLaunchAtLogin() }
    @objc private func quit() { handler?.quit() }
    @objc private func toggleNowPlaying() { handler?.toggleNowPlayingFromApps() }
    @objc private func openAutomation() { handler?.openAutomationSettings() }
    @objc private func showSettings() { handler?.showSettings() }
    @objc private func checkForUpdates() { handler?.checkForUpdates() }
    @objc private func nudgeEarlier() { handler?.nudgeLyrics(by: LyricsNudges.step) }
    @objc private func nudgeLater() { handler?.nudgeLyrics(by: -LyricsNudges.step) }
    @objc private func resetNudge() { handler?.resetLyricsNudge() }

    /// "On time", "0.50 s earlier", "0.25 s later".
    static func nudgeLabel(_ seconds: Double) -> String {
        if abs(seconds) < 0.01 { return "On time" }
        return String(format: "%.2f s %@", abs(seconds), seconds > 0 ? "earlier" : "later")
    }

    @objc private func chooseCapsuleContent(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let content = CapsuleContent(rawValue: raw) else { return }
        handler?.chooseCapsuleContent(content)
    }

    @objc private func chooseStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = VisualizerStyle(rawValue: raw) else { return }
        handler?.chooseVisualizer(style)
    }

    @objc private func chooseTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let theme = VisualizerTheme(rawValue: raw) else { return }
        handler?.chooseTheme(theme)
    }

    @objc private func chooseIslandBackground(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let background = IslandBackground(rawValue: raw) else {
            return
        }
        handler?.chooseIslandBackground(background)
    }

    @objc private func chooseIslandStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = IslandStyle(rawValue: raw) else { return }
        handler?.chooseIslandStyle(style)
    }

    @objc private func chooseIslandPlacement(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        handler?.chooseIslandPlacement(IslandPlacement(persisted: raw))
    }

    /// 28x12 gradient capsule previewing a theme or background. A single
    /// colour is drawn flat (NSGradient needs two).
    nonisolated private static func swatch(colors stops: [RGBAColor], angle: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: 28, height: 12), flipped: false) { rect in
            var colors = stops.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) }
            if colors.count == 1 { colors.append(colors[0]) }
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            // Behind see-through colours (Glass), so they read as glass and
            // not as the menu's own background.
            NSColor(white: 0.12, alpha: 1).setFill()
            path.fill()
            NSGradient(colors: colors)?.draw(in: path, angle: angle)
            NSColor.black.withAlphaComponent(0.25).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
    }
}

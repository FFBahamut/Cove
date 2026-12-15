import AppKit
import CoreAudio
import CoveCore
import SwiftUI

/// Application delegate and composition root. Owns every subsystem and is a
/// thin AppKit adapter around the pure, scenario-tested `NotchSession`:
/// raw inputs (mouse monitors, drags, audio activity, hot key, menu) go in;
/// the resulting state is applied to the panel (geometry, mouse
/// pass-through), the audio render clock and the mods. It's also the mods'
/// `ModHost`.
@MainActor
final class AppCoordinator: NSObject, NSApplicationDelegate {
    // MARK: Subsystems

    private let model = NotchViewModel()
    private let registry: ModRegistry
    private let meter = FrameRateMeter()
    private let pipeline = AudioPipeline()
    private let lyrics = LyricsService()
    private let selfCPU = SelfCPUMeter()
    private let interaction = InteractionMonitor()
    private let hotKey = HotKeyManager()
    private let media = MediaController()
    private lazy var nowPlaying = NowPlayingService(fallback: media)
    private let outputActivity = OutputActivityMonitor()
    private let power = PowerStateMonitor()
    private let scrollMonitor = ScrollSwipeMonitor()
    private let volumeObserver = VolumeObserver()
    private let syncLog = SyncLogRecorder.openIfEnabled()
    private let permissionsWindow = PermissionsWindowController()
    private let settingsWindow = SettingsWindowController()
    private lazy var extras = IslandExtras(model: model)
    private var panelController: NotchPanelController?
    private var statusMenu: StatusMenuController?

    // MARK: State

    private var session = NotchSession()
    private let deadlineTimer = MainRunLoopTimer()
    private let debugTimer = MainRunLoopTimer()
    /// "Hide when idle".
    private var idleHide = IdleHideTimer()
    private let idleTimer = MainRunLoopTimer()
    /// Audio processes as last reported, and the app the island follows.
    private var audioSources: [AudioSource] = []
    private var sourceLeader: String?
    /// Waits for the excluded set to settle before rebuilding the tap.
    private let exclusionTimer = MainRunLoopTimer()
    private var appIcons: [String: NSImage] = [:]
    /// Artwork the backdrop was made from.
    private var backdropArtwork: NSImage?
    private var swipe = SwipeRecognizer()
    private var skipSerial = 0
    private var volumeSerial = 0
    /// Last volume we set (avoids a Core Audio read per scroll event).
    private var scrollVolume: Float?
    /// Width of the lyric line the capsule shows (nil: between lines).
    private var capsuleLineWidth: CGFloat?
    private var lastVolumeScroll: TimeInterval = 0
    /// Artwork the current `model.artworkPalette` was extracted from.
    private var paletteArtwork: NSImage?
    private var lastKnownAudioGrant = false
    private var isRunningDiagnostics = false
    private var restoredOverlayVisible = true
    /// Follow-the-mouse display choice.
    private var follower = ScreenFollower()
    private var isSettingsOpen = false
    private let followTimer = MainRunLoopTimer()
    /// Artwork hover controls, and the grace that keeps them while the
    /// pointer crosses to them.
    private var artworkHover = HoverReveal()
    private let hoverTimer = MainRunLoopTimer()

    init(mods: [any CoveMod]) {
        registry = ModRegistry(mods: mods)
        super.init()
    }

    var isOverlayVisible: Bool { session.isOverlayVisible }
    private var layout: NotchLayout? { session.layout }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private enum DefaultsKey {
        static let overlayVisible = "Cove.overlayVisible"
        static let debugOverlay = "Cove.debugOverlay"
        static let testSignal = "Cove.testSignal"
        static let onboardingShown = "Cove.permissionsOnboardingShown"
        static let visualizerStyle = "Cove.visualizerStyle"
        static let visualizerTheme = "Cove.visualizerTheme"
        static let nowPlayingFromApps = "Cove.nowPlayingFromApps"
        static let islandBackground = "Cove.islandBackground"
        static let islandStyle = "Cove.islandStyle"
        static let islandPlacement = "Cove.islandPlacement"
        static let permissionAnswered = "Cove.screenRecordingAnswered"
    }

    // MARK: - NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        restorePreferences()
        if !restoredOverlayVisible {
            session.setOverlayVisible(false, now: now)
        }
        configureModelActions()
        configurePermissionsWindow()

        let root = NotchRootView(model: model, spectrum: pipeline.frame, meter: meter)
        panelController = NotchPanelController(rootView: root, dropTarget: self)
        statusMenu = StatusMenuController(handler: self)

        wireCallbacks()
        configureExtras()
        observeSystemNotifications()
        relayout()
        registry.onChange = { [weak self] in self?.modsChanged() }
        registry.onWillStart = { [weak self] mod in
            guard let self, mod.acceptsDrops else { return }
            self.handle(self.session.setAcceptsDrops(true, now: self.now))
        }
        registry.start(host: self)

        // Event-driven monitors (no polling): power source / Low Power Mode
        // lower the frame caps; output-device activity parks and wakes capture.
        power.start()
        applyPowerProfile()
        outputActivity.start()
        pipeline.setOutputDeviceRunning(outputActivity.isAnyOutputRunning)
        nowPlaying.watchPlayers()

        interaction.start()
        _ = hotKey.register()

        pipeline.testSignalEnabled = model.isTestSignalEnabled
        lastKnownAudioGrant = PermissionsManager.audioAccessGranted

        if isOverlayVisible {
            panelController?.show()
            // Core Audio tap: macOS shows its Allow prompt here the first time.
            // ScreenCaptureKit: never prompts, resolves to `.permissionDenied`.
            pipeline.startCapture()
            pipeline.setRenderDemand(currentRenderDemand)
        } else {
            // Hidden at launch (restored preference): no capture, no clocks -
            // identical to hiding it from the menu.
            pipeline.suspend()
        }
        if model.showsDebugOverlay { startDebugTimer() }

        handle(session.tick(now: now))

        // First launch without audio access: explain once, clearly.
        if !lastKnownAudioGrant && !UserDefaults.standard.bool(forKey: DefaultsKey.onboardingShown) {
            UserDefaults.standard.set(true, forKey: DefaultsKey.onboardingShown)
            showPermissions()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        registry.stopAll()
        extras.stop()
        lyrics.reset()
        syncLog?.stop()
        followTimer.invalidate()
        idleTimer.invalidate()
        exclusionTimer.invalidate()
        interaction.stop()
        scrollMonitor.stop()
        volumeObserver.stop()
        outputActivity.stop()
        power.stop()
        hotKey.unregister()
        nowPlaying.stop()
        deadlineTimer.invalidate()
        debugTimer.invalidate()
        pipeline.suspend()
        pipeline.stopCapture()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    /// Clicking the Dock icon (when it's shown) opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showSettings() }
        return true
    }

    // MARK: - Setup

    private func restorePreferences() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            DefaultsKey.overlayVisible: true,
            DefaultsKey.debugOverlay: false,
            DefaultsKey.testSignal: false,
            DefaultsKey.nowPlayingFromApps: true,
        ])
        restoredOverlayVisible = defaults.bool(forKey: DefaultsKey.overlayVisible)
        model.showsDebugOverlay = defaults.bool(forKey: DefaultsKey.debugOverlay)
        model.isTestSignalEnabled = defaults.bool(forKey: DefaultsKey.testSignal)
        model.visualizerStyle = VisualizerStyle(persisted: defaults.string(forKey: DefaultsKey.visualizerStyle))
        model.visualizerTheme = VisualizerTheme(persisted: defaults.string(forKey: DefaultsKey.visualizerTheme))
        nowPlaying.useAppleScript = defaults.bool(forKey: DefaultsKey.nowPlayingFromApps)
        model.islandBackground = IslandBackground(persisted: defaults.string(forKey: DefaultsKey.islandBackground))
        pipeline.skipsPermissionPreflight = defaults.bool(forKey: DefaultsKey.permissionAnswered)
        // No layout yet: this only records the style and spot for the first
        // relayout.
        session.setIslandStyle(IslandStyle(persisted: defaults.string(forKey: DefaultsKey.islandStyle)), now: now)
        session.setPlacement(IslandPlacement(persisted: defaults.string(forKey: DefaultsKey.islandPlacement)), now: now)
        model.metrics = session.metrics
    }

    private func configureModelActions() {
        model.actions = NotchActions(
            sendMediaCommand: { [weak self] command in self?.nowPlaying.send(command) },
            openPermissions: { [weak self] in self?.sourceBadgeTapped() },
            layoutFramesChanged: { [weak self] in self?.layoutFramesChanged() },
            cycleVisualizer: { [weak self] in
                guard let self else { return }
                self.selectVisualizer(self.model.visualizerStyle.next)
            },
            selectVisualizer: { [weak self] style in self?.selectVisualizer(style) },
            selectTheme: { [weak self] theme in self?.selectTheme(theme) },
            skip: { [weak self] direction in self?.skip(direction) },
            seek: { [weak self] seconds in
                guard let self else { return }
                self.syncLog?.noteSeek()
                self.nowPlaying.seek(to: seconds)
                // After the optimistic report above, so the hold starts here.
                self.model.playbackClock.seek(to: seconds, now: self.now)
            },
            dragIsland: { [weak self] in self?.dragIsland() },
            endIslandDrag: { [weak self] in self?.finishIslandDrag() },
            setVolume: { [weak self] level in self?.setOutputVolume(level) },
            capsuleLyricLine: { [weak self] line in self?.capsuleLyricLineChanged(line) }
        )
    }

    private func configureExtras() {
        extras.isOverlayVisible = { [weak self] in self?.isOverlayVisible ?? false }
        extras.onPowerPolicyChange = { [weak self] in self?.applyPowerProfile() }
        extras.onDisplayPreferenceChange = { [weak self] in
            guard let self else { return }
            self.follower = ScreenFollower()
            self.followTimer.invalidate()
            self.relayout()
        }
        extras.onMusicSettingsChange = { [weak self] in self?.musicSettingsChanged() }
        extras.onBannerChange = { [weak self] in self?.updateIdleHide() }
        extras.start()
        applyMusicSettings()
        power.onPowerSourceChange = { [weak self] onBattery in
            guard let self else { return }
            for mod in self.registry.running { mod.powerSourceChanged(onBattery: onBattery) }
        }
        settingsWindow.onRefresh = { [weak self] in
            guard let self else { return }
            self.extras.refreshPermissions()
            for mod in self.registry.running { mod.refreshPermissions() }
        }
        settingsWindow.onVisibilityChange = { [weak self] open in
            guard let self else { return }
            // From the callback, not `window.isVisible`: during
            // windowWillClose the window still counts as visible.
            self.isSettingsOpen = open
            guard self.isOverlayVisible else { return }
            // The preview draws live audio, so the analysis runs at full
            // rate while Settings is open, even with the island closed.
            self.pipeline.setRenderDemand(self.currentRenderDemand)
        }
    }

    /// Frame-rate profile: the real power state, through gentle mode.
    private func applyPowerProfile() {
        let profile = extras.effectiveProfile(power.profile)
        pipeline.powerProfile = profile
        model.powerProfile = profile
    }

    private var currentRenderDemand: RenderDemand {
        isSettingsOpen ? .full : Self.renderDemand(for: session.state)
    }

    private func configurePermissionsWindow() {
        permissionsWindow.onRefreshRequested = { [weak self] in self?.refreshPermissionsStatus() }
        let status = permissionsWindow.status
        status.requestAudioAccess = { [weak self] in self?.requestAudioAccess() }
        status.openAccessibility = { PermissionsManager.open(.accessibility) }
        status.retryCapture = { [weak self] in self?.retryAudioCapture() }
        status.enableTestSignal = { [weak self] in self?.setTestSignal(true) }
        status.relaunch = { PermissionsManager.relaunch() }
        status.resetAudioAccess = { [weak self] in self?.resetAudioAccessPermission() }
        status.close = { [weak self] in self?.permissionsWindow.close() }
    }

    private func wireCallbacks() {
        pipeline.onAudioActivityChange = { [weak self] active in
            guard let self else { return }
            self.model.isAudioActive = active
            self.nowPlaying.isAudioActive = active
            self.handle(self.session.setAudioActive(active, now: self.now))
        }
        pipeline.onRenderRateChange = { [weak self] rate in
            self?.model.renderRate = rate
        }
        pipeline.onTempoChange = { [weak self] tempo in
            self?.model.tempo = tempo
        }
        volumeObserver.onChange = { [weak self] in
            self?.refreshOutputVolume()
        }
        nowPlaying.onChange = { [weak self] in
            guard let self else { return }
            let previousPosition =
                self.syncLog != nil
                ? (self.model.playbackClock.position(at: self.now) ?? self.model.nowPlaying?.elapsed(at: self.now))
                : nil
            self.model.nowPlaying = self.nowPlaying.current
            self.model.playbackClock.update(with: self.nowPlaying.current, now: self.now)
            self.model.nowPlayingArtwork = self.nowPlaying.artwork
            self.model.nowPlayingSourceIcon = self.nowPlaying.sourceIcon
            self.model.largeArtwork = self.nowPlaying.largeArtwork
            self.model.nowPlayingRefreshInterval = self.nowPlaying.refreshInterval
            self.model.canSeek = self.nowPlaying.canSeek
            self.extras.setLyricsTrack(
                title: self.nowPlaying.current?.title,
                artist: self.nowPlaying.current?.artist,
                duration: self.nowPlaying.current?.duration)
            self.updateArtworkPalette()
            self.updateBackdrop()
            // The player's own play state can change who leads (Spotify
            // resuming during a call), not just the icon, and wakes a
            // capture parked during a long pause.
            self.applyAudioSources()
            self.pipeline.setPlayerPlaying(self.nowPlayingHint?.isPlaying == true)
            self.lyrics.update(for: self.nowPlaying.current, enabled: self.extras.settings.lyrics)
            self.syncLog?.nowPlayingChanged(model: self.model, previousClockPosition: previousPosition, now: self.now)
        }
        lyrics.musicAppLyrics = { [weak self] in
            await self?.nowPlaying.musicAppLyrics()
        }
        lyrics.onChange = { [weak self] found in
            guard let self else { return }
            withAnimation(NotchStyle.content) { self.model.lyrics = found }
            self.updateActivityLength()
            self.updateNowPlayingPolling()
        }
        outputActivity.onChange = { [weak self] running in
            self?.pipeline.setOutputDeviceRunning(running)
        }
        outputActivity.onSourcesChange = { [weak self] sources in
            guard let self else { return }
            self.audioSources = sources
            self.applyAudioSources()
            self.nowPlaying.audioSourcesChanged()
        }
        power.onChange = { [weak self] _ in
            self?.applyPowerProfile()
        }
        scrollMonitor.onScroll = { [weak self] sample in
            self?.handleScroll(sample)
        }
        pipeline.onCaptureStatusChange = { [weak self] status in
            guard let self else { return }
            self.model.captureStatus = status
            if status == .running { self.markPermissionAnswered() }
            self.refreshPermissionsStatus()
        }
        interaction.onPointerMoved = { [weak self] location in
            self?.pointerMoved(to: location)
        }
        interaction.onDrag = { [weak self] location, isDragSession in
            self?.dragMoved(to: location, isDragSession: isDragSession)
        }
        interaction.onMouseUp = { [weak self] _ in
            self?.mouseReleased()
        }
        hotKey.onTrigger = { [weak self] in
            self?.toggleHotkeyPin()
        }
    }

    private func observeSystemNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(systemDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    // MARK: - System notifications (posted on the main thread)

    @objc private func screenParametersDidChange(_ notification: Notification) {
        relayout()
        // A display change can invalidate the SCK display filter.
        if isOverlayVisible, case .failed = pipeline.captureStatus {
            pipeline.restartCapture()
        }
    }

    @objc private func activeSpaceDidChange(_ notification: Notification) {
        if isOverlayVisible { panelController?.show() }
        relayout()
    }

    @objc private func systemDidWake(_ notification: Notification) {
        relayout()
        model.playbackClock.systemDidWake(now: now)
        nowPlaying.systemDidWake()
        syncLog?.noteWake(model: model)
        // Only while visible: a hidden overlay keeps capture off entirely.
        if isOverlayVisible && pipeline.captureStatus != .running
            && (PermissionsManager.audioAccessGranted || pipeline.skipsPermissionPreflight)
        {
            pipeline.restartCapture()
        }
    }

    // MARK: - Geometry

    /// Recomputes notch bounds for the preferred screen and re-anchors the
    /// panel flush with that screen's top edge (`frame.maxY`).
    private func relayout() {
        guard
            let current = ScreenGeometryProvider.currentLayout(
                extras.settings.display,
                followIndex: follower.currentIndex)
        else { return }
        follower.settle(on: ScreenGeometryProvider.index(of: current.screen))
        let newLayout = current.layout
        let change = session.setLayout(newLayout, now: now)
        if model.metrics != session.metrics {
            model.metrics = session.metrics
        }
        let panelFrame = session.panelFrame
        panelController?.setFrame(panelFrame)
        model.debugNotchRect = NotchGeometry.topLeftLocalRect(of: newLayout.notchRect, in: panelFrame)
        // The card keeps its spot in the panel, but the panel moved.
        layoutFramesChanged()
        handle(change)
    }

    // MARK: - Input routing

    private func pointerMoved(to location: CGPoint) {
        handle(session.pointerMoved(to: location, now: now))
        followPointer(location)
    }

    /// Follow the Mouse: move to the display the pointer settles on (not
    /// while the island is open or being dragged).
    private func followPointer(_ location: CGPoint) {
        guard extras.settings.display == .followMouse, isOverlayVisible, !session.isMovingIsland,
            !session.isDragInFlight
        else { return }
        let frames = NSScreen.screens.map(\.frame)
        if let index = follower.update(
            pointer: location, frames: frames, islandOpen: session.state.isExpanded, now: now),
            NSScreen.screens.indices.contains(index)
        {
            followTimer.invalidate()
            relayoutOnScreen(index)
        } else if let deadline = follower.pendingDeadline {
            // The pointer may stop moving before the delay is up.
            followTimer.schedule(interval: max(deadline - now, 0.02), repeats: false, tolerance: 0.05) { [weak self] in
                self?.followPointer(NSEvent.mouseLocation)
            }
        }
    }

    private func relayoutOnScreen(_ index: Int) {
        follower.settle(on: index)
        relayout()
    }

    private func dragMoved(to location: CGPoint, isDragSession: Bool) {
        handle(session.dragMoved(to: location, isDragSession: isDragSession, now: now))
    }

    private func mouseReleased() {
        setDropTargeted(false)
        // Ends an island drag even if SwiftUI never reports the gesture's end.
        finishIslandDrag()
        handle(session.mouseReleased(now: now))
    }

    private func toggleHotkeyPin() {
        if !isOverlayVisible { toggleOverlayVisibility() }
        handle(session.toggleHotkeyPin(now: now))
    }

    // MARK: - State application

    /// Applies the outcome of any session event: state morph, debounce
    /// timer, mouse pass-through, artwork hover, the mods' pointer hooks and
    /// the idle timer.
    private func handle(_ change: NotchSessionChange) {
        if change.didChange {
            apply(change)
        }
        scheduleDeadline()
        updateMousePassThrough()
        updateArtworkHover()
        for mod in registry.running { mod.pointerMoved() }
        updateIdleHide()
    }

    private func apply(_ change: NotchSessionChange) {
        let next = change.current
        withAnimation(change.isExpanding ? NotchStyle.expand : NotchStyle.collapse) {
            model.state = next
            if !next.isExpanded {
                model.isHoveringArtwork = false
                artworkHover.reset()
                hoverTimer.invalidate()
            }
        }
        if isOverlayVisible {
            pipeline.setRenderDemand(currentRenderDemand)
        }
        if next.isExpanded && !change.previous.isExpanded {
            extras.clearBanners()
            refreshOutputVolume()
            if extras.settings.lyrics, extras.settings.panelContent.showsLyrics {
                lyrics.refreshIfMissing(for: nowPlaying.current)
            }
        }
        updateNowPlayingPolling()
        setOpenIslandWatchers(next.isExpanded && isOverlayVisible)
        if !next.isExpanded {
            setDropTargeted(false)
        }
        for mod in registry.running { mod.islandStateChanged(next, previous: change.previous) }
    }

    /// Now Playing is followed while something plays or the island is open
    /// (the closed capsule shows artwork and lyrics too, so it's polled
    /// then, just less often). Dormant - nothing playing - it rests: sound
    /// starting moves the island to Ambient, which starts it again.
    private func updateNowPlayingPolling() {
        let state = session.state
        let closedLyricsVisible = !state.isExpanded && model.resolvedCapsuleContent.showsLyrics
        nowPlaying.setActive(
            isOverlayVisible && state != .dormant,
            relaxed: !state.isExpanded,
            closedLyricsVisible: closedLyricsVisible)
    }

    /// Rendering needed per state: none while Dormant (8 Hz probe only),
    /// 30 fps for the tiny Ambient wings, 60 fps when expanded.
    static func renderDemand(for state: NotchState) -> RenderDemand {
        switch state {
        case .dormant: return .none
        case .ambientPulse: return .ambient
        case .hoverTelemetry, .activeShelf: return .full
        }
    }

    // MARK: - Swipe to skip

    /// While the island is open: trackpad swipes and scrolls over it, and
    /// the output volume, so the volume bar follows the volume keys,
    /// Control Center and other apps as they change it.
    private func setOpenIslandWatchers(_ enabled: Bool) {
        if enabled {
            scrollMonitor.start()
            volumeObserver.start()
            refreshOutputVolume()
        } else {
            scrollMonitor.stop()
            volumeObserver.stop()
            swipe.resetGesture()
        }
    }

    /// Two-finger horizontal swipes over the Now Playing / visualizer column.
    private func handleScroll(_ sample: ScrollSample) {
        guard isOverlayVisible, session.state.isExpanded, session.layout != nil, let media = model.mediaFrame else {
            swipe.resetGesture()
            return
        }
        let local = NotchInteraction.localPoint(fromGlobal: NSEvent.mouseLocation, panelFrame: session.panelFrame)
        guard media.contains(local) else {
            swipe.resetGesture()
            return
        }
        if let direction = swipe.handle(
            fingerDeltaX: sample.fingerDeltaX, deltaY: sample.deltaY,
            phase: sample.phase, precise: sample.precise, now: now)
        {
            skip(direction)
            return
        }
        // Vertical scroll -> output volume (inertia ignored: no overshoot).
        if sample.phase != .momentum,
            MediaGestureMath.isVertical(deltaX: sample.fingerDeltaX, deltaY: sample.deltaY)
        {
            adjustVolume(by: sample.fingerDeltaUp, precise: sample.precise)
        }
    }

    private func adjustVolume(by fingerDeltaUp: Double, precise: Bool) {
        // Re-read the real volume after a pause (keys / menu bar may have
        // changed it); during a gesture use our own last value.
        if scrollVolume == nil || now - lastVolumeScroll > 1 {
            scrollVolume = SystemVolume.volume()
        }
        lastVolumeScroll = now
        guard let current = scrollVolume else { return }  // device has no software volume
        let next = MediaGestureMath.volume(after: current, fingerDeltaUp: fingerDeltaUp, precise: precise)
        guard abs(next - current) >= 0.002 || next == 0 || next == 1 else { return }
        guard SystemVolume.setVolume(next) else {
            scrollVolume = nil
            return
        }
        scrollVolume = next
        model.outputVolume = next
        volumeSerial &+= 1
        model.volumeFeedback = VolumeFeedback(level: next, serial: volumeSerial)
    }

    /// The volume bar over the artwork.
    private func setOutputVolume(_ level: Float) {
        let clamped = min(max(level, 0), 1)
        guard SystemVolume.setVolume(clamped) else {
            model.outputVolume = nil  // this output has no software volume
            return
        }
        model.outputVolume = clamped
        scrollVolume = clamped
        lastVolumeScroll = now
    }

    private func skip(_ direction: SkipDirection) {
        nowPlaying.send(direction == .next ? .nextTrack : .previousTrack)
        skipSerial &+= 1
        model.skipFeedback = SkipFeedback(direction: direction, serial: skipSerial)
    }

    /// Album Art theme: re-extract only when the artwork object changes.
    private func updateArtworkPalette() {
        let artwork = nowPlaying.artwork
        guard artwork !== paletteArtwork else { return }
        paletteArtwork = artwork
        model.artworkPalette = artwork.flatMap(ArtworkPaletteExtractor.palette(from:))
    }

    // MARK: - Visualizer

    private func selectVisualizer(_ style: VisualizerStyle) {
        guard style != model.visualizerStyle else { return }
        model.visualizerStyle = style
        UserDefaults.standard.set(style.rawValue, forKey: DefaultsKey.visualizerStyle)
    }

    private func selectTheme(_ theme: VisualizerTheme) {
        guard theme != model.visualizerTheme else { return }
        withAnimation(.smooth(duration: 0.4)) { model.visualizerTheme = theme }
        UserDefaults.standard.set(theme.rawValue, forKey: DefaultsKey.visualizerTheme)
    }

    // MARK: - Island

    private func selectIslandBackground(_ background: IslandBackground) {
        guard background != model.islandBackground else { return }
        withAnimation(.smooth(duration: 0.4)) { model.islandBackground = background }
        UserDefaults.standard.set(background.rawValue, forKey: DefaultsKey.islandBackground)
    }

    /// The panel grows by the top inset when floating. Its frame changes
    /// instantly (it's transparent and pinned to the top edge), then the pill
    /// springs to its new place inside it.
    private func selectIslandStyle(_ style: IslandStyle) {
        guard style != session.islandStyle else { return }
        let change = session.setIslandStyle(style, now: now)
        UserDefaults.standard.set(style.rawValue, forKey: DefaultsKey.islandStyle)
        // A floating island that was moved away from the notch lives in a
        // panel somewhere else on screen: blink there instead of springing
        // across the inside of the panel.
        if !session.placement.hugsNotch {
            blinkToNewSpot(change)
            return
        }
        if let layout {
            panelController?.setFrame(session.panelFrame)
            model.debugNotchRect = NotchGeometry.topLeftLocalRect(of: layout.notchRect, in: session.panelFrame)
        }
        withAnimation(NotchStyle.expand) { model.metrics = session.metrics }
        handle(change)
    }

    // MARK: - Island position

    /// Top-bar drag: the first call starts the move, the rest follow the
    /// pointer. The island re-anchors live by the part of the screen it's
    /// in, so it opens towards the free side as soon as it's let go.
    private func dragIsland() {
        let pointer = NSEvent.mouseLocation
        if !session.isMovingIsland {
            guard session.beginIslandMove(at: pointer, now: now) else { return }
            updateMousePassThrough()
            return
        }
        let before = session.placement
        let change = session.moveIsland(to: pointer, now: now)
        if session.placement != before {
            if let layout = session.layout, session.metrics.sharesLocalLayout(with: model.metrics, in: layout) {
                // Same picture inside the panel: only the window moves. The
                // view catches up with the new placement when the drag ends.
                panelController?.move(to: session.panelFrame)
            } else {
                // Crossed into another part of the screen: it now opens
                // another way, so the content moves inside the panel too.
                applyIslandGeometry()
            }
        }
        handle(change)
    }

    private func finishIslandDrag() {
        guard session.isMovingIsland else { return }
        handle(session.endIslandMove(now: now))
        if model.metrics != session.metrics { applyIslandGeometry() }
        UserDefaults.standard.set(session.placement.persistedValue, forKey: DefaultsKey.islandPlacement)
    }

    /// Menu preset. Switches to the floating style if needed (attached has
    /// only the notch). The island blinks to the new spot rather than flying
    /// across the screen: the panel can't animate its frame without the
    /// content inside it lagging behind.
    private func selectIslandPlacement(_ placement: IslandPlacement) {
        UserDefaults.standard.set(placement.persistedValue, forKey: DefaultsKey.islandPlacement)
        if session.islandStyle != .floating {
            // Record the spot first (attached ignores it), then float there.
            session.setPlacement(placement, now: now)
            selectIslandStyle(.floating)
            return
        }
        guard placement != session.placement else { return }
        blinkToNewSpot(session.setPlacement(placement, now: now))
    }

    /// Hides the panel, moves it and its content in one step, fades it in.
    private func blinkToNewSpot(_ change: NotchSessionChange) {
        let visible = panelController?.isVisible ?? false
        if visible { panelController?.setAlpha(0) }
        applyIslandGeometry()
        handle(change)
        if visible { panelController?.fadeIn(duration: 0.22) }
    }

    /// Pushes a new placement to the view and the panel in one step, with no
    /// animation: the content's spot inside the panel and the panel's frame
    /// change together, so on screen the island stays exactly where the
    /// session put it.
    private func applyIslandGeometry() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            model.metrics = session.metrics
        }
        panelController?.layoutNow()
        panelController?.setFrame(session.panelFrame)
        if let layout {
            model.debugNotchRect = NotchGeometry.topLeftLocalRect(of: layout.notchRect, in: session.panelFrame)
        }
        layoutFramesChanged()
    }

    /// One-shot timer for the earliest pending debounce deadline (no polling).
    private func scheduleDeadline() {
        guard let deadline = session.nextDeadline else {
            deadlineTimer.invalidate()
            return
        }
        let delay = max(deadline - now, 0) + 0.002
        deadlineTimer.schedule(interval: delay, repeats: false, tolerance: 0.004) { [weak self] in
            guard let self else { return }
            self.handle(self.session.tick(now: self.now))
        }
    }

    /// Dormant/Ambient never intercept clicks. Expanded states accept mouse
    /// input only while the pointer is over visible content or a mod's card
    /// (or during a drag-and-drop session, so the drop can land).
    private func updateMousePassThrough() {
        panelController?.setIgnoresMouseEvents(!session.acceptsMouse)
    }

    /// Hit-tests the pointer against the artwork and the controls it brings
    /// up (from the coordinator's own mouse monitors: the non-activating
    /// panel doesn't reliably get SwiftUI hover events).
    private func updateArtworkHover() {
        if isOverlayVisible, session.state.isExpanded, session.layout != nil, let artwork = model.artworkFrame {
            let local = NotchInteraction.localPoint(fromGlobal: session.pointer, panelFrame: session.panelFrame)
            // A drag that strays off the bar (volume, seek) keeps it too.
            let dragging = NSEvent.pressedMouseButtons & 1 != 0
            let onControls = dragging || (model.hoverControlsFrame?.insetBy(dx: -6, dy: -6).contains(local) ?? false)
            artworkHover.update(onArtwork: artwork.contains(local), onControls: onControls, now: now)
        } else {
            artworkHover.reset()
        }
        if let deadline = artworkHover.deadline {
            hoverTimer.schedule(interval: max(deadline - now, 0) + 0.01, repeats: false, tolerance: 0.03) {
                [weak self] in
                self?.updateArtworkHover()
            }
        } else {
            hoverTimer.invalidate()
        }
        let hovering = artworkHover.isShown
        guard hovering != model.isHoveringArtwork else { return }
        if hovering { refreshOutputVolume() }
        model.isHoveringArtwork = hovering
    }

    /// Writing the model re-renders every view that reads it, even for an
    /// unchanged value, so the volume is only stored when it moved.
    private func refreshOutputVolume() {
        let volume = SystemVolume.displayedVolume()
        if volume != model.outputVolume { model.outputVolume = volume }
    }

    /// SwiftUI reported new artwork / card frames (appearing, springing,
    /// moving).
    private func layoutFramesChanged() {
        let cardRect = model.cardFrame.map {
            NotchInteraction.globalRect(fromLocal: $0, panelFrame: session.panelFrame)
        }
        if cardRect != session.detailRect {
            handle(session.setDetailRect(cardRect, now: now))
        } else {
            updateArtworkHover()
        }
    }

    // MARK: - Debug overlay

    private func startDebugTimer() {
        updateDebugText()
        debugTimer.schedule(interval: 0.5, tolerance: 0.1) { [weak self] in
            self?.updateDebugText()
        }
    }

    /// Cove's own cost: FPS of the render clock, CPU (percent of one
    /// core since the previous refresh) and physical footprint.
    private func updateDebugText() {
        let fps = meter.framesPerSecond()
        let footprint = ProcessMemory.physicalFootprintBytes().map { Double($0) / 1_048_576 } ?? 0
        let cpu = selfCPU.sample() ?? 0
        let notch = layout?.notchRect ?? .zero
        let kind =
            ((layout?.hasHardwareNotch ?? false) ? "notch" : "island")
            + (session.islandStyle == .floating ? ", floating \(session.placement.orientationName)" : "")
        let pacing: String
        if pipeline.captureStatus == .standby {
            pacing = "capture standby"
        } else if pipeline.renderRate > 0 {
            pacing = "\(Int(pipeline.renderRate)) Hz cap, \(pipeline.powerProfile.label)"
        } else {
            pacing = "idle"
        }
        let renderer = MetalVisualizerResources.shared != nil ? "Metal" : "Canvas"
        model.debugText =
            "\(session.state) · \(renderer) \(String(format: "%.0f", fps)) FPS (\(pacing)) · CPU \(String(format: "%.1f", cpu))% · "
            + "RAM \(String(format: "%.1f", footprint)) MB · "
            + "\(kind) \(Int(notch.width))×\(Int(notch.height)) @ (\(Int(notch.minX)), \(Int(notch.minY)))"
    }

    // MARK: - Helpers

    private func setTestSignal(_ enabled: Bool) {
        model.isTestSignalEnabled = enabled
        pipeline.testSignalEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: DefaultsKey.testSignal)
        refreshPermissionsStatus()
    }

    private func refreshPermissionsStatus() {
        let granted = PermissionsManager.audioAccessGranted
        let status = permissionsWindow.status
        status.audioAccessGranted = hasAudioAccess
        status.accessibilityGranted = PermissionsManager.accessibilityGranted
        status.captureStatusLabel = pipeline.captureStatus.label
        status.captureRunning = pipeline.captureStatus == .running || pipeline.captureStatus == .standby
        status.testSignalEnabled = model.isTestSignalEnabled
        status.launchAtLogin = LaunchAtLoginManager.state
        status.hotKeyRegistered = hotKey.isRegistered
        status.mediaRemoteAvailable = media.usesMediaRemote

        // Granted while running: try once (some macOS versions honour it
        // without a relaunch; otherwise the window offers "Relaunch").
        if granted && !lastKnownAudioGrant {
            lastKnownAudioGrant = true
            if isOverlayVisible { pipeline.restartCapture() }
        } else if !granted {
            lastKnownAudioGrant = false
        }
    }

    private func presentError(_ message: String, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        NSApp.activate()
        alert.runModal()
    }
}

// MARK: - StatusMenuHandling

extension AppCoordinator: StatusMenuHandling {
    var isDebugOverlayEnabled: Bool { model.showsDebugOverlay }
    var isTestSignalEnabled: Bool { model.isTestSignalEnabled }
    var captureStatus: AudioCaptureStatus { pipeline.captureStatus }
    var launchAtLoginState: LaunchAtLoginState { LaunchAtLoginManager.state }
    var visualizerStyle: VisualizerStyle { model.visualizerStyle }
    var visualizerTheme: VisualizerTheme { model.visualizerTheme }
    var isNowPlayingFromAppsEnabled: Bool { nowPlaying.useAppleScript }
    var nowPlayingDeniedApps: [String] {
        MediaAppDescriptor.all.filter { nowPlaying.deniedApps.contains($0.bundleID) }.map(\.name)
    }

    func chooseVisualizer(_ style: VisualizerStyle) { selectVisualizer(style) }
    func chooseTheme(_ theme: VisualizerTheme) { selectTheme(theme) }
    var islandBackground: IslandBackground { model.islandBackground }
    var islandStyle: IslandStyle { session.islandStyle }
    var islandPlacement: IslandPlacement { session.placement }
    func chooseIslandPlacement(_ placement: IslandPlacement) { selectIslandPlacement(placement) }
    func chooseIslandBackground(_ background: IslandBackground) { selectIslandBackground(background) }
    func chooseIslandStyle(_ style: IslandStyle) { selectIslandStyle(style) }

    var canCheckForUpdates: Bool { UpdateChecker.isConfigured }
    var capsuleContent: CapsuleContent { extras.settings.capsuleContent }
    var lyricsNudge: Double? { model.lyrics == nil ? nil : extras.currentNudge }
    func nudgeLyrics(by delta: Double) { extras.nudgeLyrics(by: delta) }
    func resetLyricsNudge() { extras.resetLyricsNudge() }
    var modMenuItems: [ModMenuItem] { registry.menuItems() }

    func showSettings() {
        settingsWindow.show(
            content: SettingsView(
                model: model, settings: extras.settings, registry: registry, spectrum: pipeline.frame, meter: meter,
                handler: self,
                onSettingsChange: { [weak self] in self?.extras.settingsChanged() },
                onCheckForUpdates: { [weak self] in self?.checkForUpdates() }
            ))
    }

    func chooseCapsuleContent(_ content: CapsuleContent) {
        guard content != extras.settings.capsuleContent else { return }
        extras.settings.capsuleContent = content
        extras.settingsChanged()
    }

    func checkForUpdates() { extras.updates.check(interactive: true) }

    func toggleNowPlayingFromApps() {
        let enabled = !nowPlaying.useAppleScript
        nowPlaying.useAppleScript = enabled
        UserDefaults.standard.set(enabled, forKey: DefaultsKey.nowPlayingFromApps)
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    func toggleIsland() { toggleHotkeyPin() }

    func toggleOverlayVisibility() {
        let visible = !isOverlayVisible
        UserDefaults.standard.set(visible, forKey: DefaultsKey.overlayVisible)
        if visible {
            let change = session.setOverlayVisible(true, now: now)
            relayout()
            panelController?.show()
            pipeline.startCapture()
            pipeline.setRenderDemand(currentRenderDemand)
            handle(change)
        } else {
            let change = session.setOverlayVisible(false, now: now)
            panelController?.hide()
            panelController?.setIgnoresMouseEvents(true)
            nowPlaying.setActive(false)
            setOpenIslandWatchers(false)
            deadlineTimer.invalidate()
            idleTimer.invalidate()
            pipeline.suspend()
            pipeline.stopCapture()
            setDropTargeted(false)
            model.isHoveringArtwork = false
            artworkHover.reset()
            hoverTimer.invalidate()
            extras.clearBanners()
            followTimer.invalidate()
            if change.didChange {
                model.state = change.current
                for mod in registry.running { mod.islandStateChanged(change.current, previous: change.previous) }
            }
        }
    }

    func toggleShelfPinned() {
        if !isOverlayVisible { toggleOverlayVisibility() }
        handle(session.toggleShelfPinned(now: now))
    }

    func toggleDebugOverlay() {
        model.showsDebugOverlay.toggle()
        UserDefaults.standard.set(model.showsDebugOverlay, forKey: DefaultsKey.debugOverlay)
        if model.showsDebugOverlay {
            startDebugTimer()
        } else {
            debugTimer.invalidate()
        }
    }

    func toggleTestSignal() {
        setTestSignal(!model.isTestSignalEnabled)
    }

    func toggleLaunchAtLogin() {
        switch LaunchAtLoginManager.state {
        case .requiresApproval:
            LaunchAtLoginManager.openLoginItemsSettings()
        case .unavailable:
            presentError(LaunchAtLoginState.unavailable.label, title: "Launch at Login")
        case .enabled:
            if let error = LaunchAtLoginManager.setEnabled(false) {
                presentError(error, title: "Could not disable Launch at Login")
            }
        case .disabled:
            if let error = LaunchAtLoginManager.setEnabled(true) {
                presentError(error, title: "Could not enable Launch at Login")
            }
        }
        refreshPermissionsStatus()
    }

    func showPermissions() {
        refreshPermissionsStatus()
        permissionsWindow.show()
    }

    func requestAudioAccess() {
        markPermissionAnswered()
        PermissionsManager.requestAudioAccess { [weak self] granted in
            guard let self else { return }
            // Granted from the prompt: start right away (the tap needs no relaunch).
            if granted && self.isOverlayVisible && self.pipeline.captureStatus != .running {
                self.pipeline.restartCapture()
            }
            self.refreshPermissionsStatus()
        }
    }

    /// The status chip in the panel. Without permission it goes straight to
    /// the fix: the window first, then the system prompt or System Settings
    /// on top of it, so the switch is the first thing on screen.
    private func sourceBadgeTapped() {
        showPermissions()
        if !model.isTestSignalEnabled && !hasAudioAccess {
            requestAudioAccess()
        }
    }

    /// Granted as far as Cove can tell: the preflight, or a capture that's
    /// actually working (the preflight is cached and can lag behind). Only
    /// for display and prompting decisions; the "just granted, restart"
    /// trigger in `refreshPermissionsStatus` stays on the raw preflight, or a
    /// successful start would trigger another restart.
    private var hasAudioAccess: Bool {
        PermissionsManager.audioAccessGranted
            || pipeline.captureStatus == .running || pipeline.captureStatus == .standby
    }

    /// The user has answered the prompt (or capture worked), so from now on
    /// ScreenCaptureKit is asked directly. That can't prompt again.
    private func markPermissionAnswered() {
        guard !pipeline.skipsPermissionPreflight else { return }
        pipeline.skipsPermissionPreflight = true
        UserDefaults.standard.set(true, forKey: DefaultsKey.permissionAnswered)
    }

    /// Clears macOS's entry for Cove's audio permission and asks again.
    /// Fixes the "switched on in System Settings but still no audio" case,
    /// where the switch belongs to an earlier build with another signature.
    private func resetAudioAccessPermission() {
        pipeline.skipsPermissionPreflight = false
        UserDefaults.standard.set(false, forKey: DefaultsKey.permissionAnswered)
        permissionsWindow.status.resetMessage = "Resetting…"
        PermissionsManager.resetAudioAccess { [weak self] succeeded in
            guard let self else { return }
            if succeeded {
                self.permissionsWindow.status.resetMessage =
                    CaptureBackend.usesTap
                    ? "Reset done. Click Allow in the prompt."
                    : "Reset done. Switch Cove on in the window that opens, then press Relaunch."
                self.requestAudioAccess()
            } else {
                self.permissionsWindow.status.resetMessage =
                    "Couldn't reset automatically. In Terminal run: tccutil reset \(CaptureBackend.tccService) \(PermissionsManager.bundleIdentifier)"
            }
        }
    }

    /// Runs `CaptureDiagnostics` (about 5 s) and shows the verdict, with the
    /// full report saved to ~/Library/Logs/Cove/diagnostics.txt.
    func runAudioDiagnostics() {
        guard !isRunningDiagnostics else { return }
        isRunningDiagnostics = true
        let appStatus = model.isTestSignalEnabled ? "simulated test signal" : pipeline.captureStatus.label
        Task { [weak self] in
            let result = await CaptureDiagnostics.run(appStatus: appStatus)
            guard let self else { return }
            self.isRunningDiagnostics = false
            self.showDiagnostics(result)
        }
    }

    private func showDiagnostics(_ result: CaptureDiagnostics.Result) {
        let alert = NSAlert()
        alert.messageText = "Audio Diagnostics"
        alert.informativeText =
            result.verdict + "\n\nThe full report is saved to " + CaptureDiagnostics.reportURL.path
            + ". Use Copy Report to paste it into a message."
        alert.addButton(withTitle: "Copy Report")
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Close")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(result.report, forType: .string)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([CaptureDiagnostics.reportURL])
        default:
            break
        }
        // A fresh probe may have proven access the cached preflight missed.
        if result.captureWorks, isOverlayVisible,
            pipeline.captureStatus != .running, pipeline.captureStatus != .standby
        {
            markPermissionAnswered()
            pipeline.restartCapture()
        }
    }

    func retryAudioCapture() {
        // An explicit retry implies the user wants to see the result.
        if !isOverlayVisible {
            toggleOverlayVisibility()  // starts capture
        } else {
            pipeline.restartCapture()
        }
    }

    func quit() {
        NSApp.terminate(nil)
    }
}

// MARK: - NotchDropTarget

extension AppCoordinator: NotchDropTarget {
    func dropZoneContains(globalPoint: CGPoint) -> Bool {
        session.dropZoneContains(globalPoint)
    }

    func dropSessionEntered() {
        setDropTargeted(true)
        handle(session.setDropInside(true, now: now))
    }

    func dropSessionExited() {
        setDropTargeted(false)
        handle(session.setDropInside(false, now: now))
    }

    func performDrop(from pasteboard: NSPasteboard) -> Bool {
        for mod in registry.running where mod.acceptsDrops {
            if mod.performDrop(from: pasteboard) { return true }
        }
        return false
    }

    fileprivate func setDropTargeted(_ inside: Bool) {
        for mod in registry.running where mod.acceptsDrops { mod.dropTargetChanged(inside) }
    }
}

// MARK: - ModHost

extension AppCoordinator: ModHost {
    var islandState: NotchState { session.state }
    var panelFrame: CGRect { session.panelFrame }
    var pointer: CGPoint { session.pointer }
    var cardFrame: CGRect? { model.cardFrame }
    var isTrayOpen: Bool { session.state == .activeShelf }

    func post(_ banner: IslandBanner) {
        extras.post(banner)
    }

    func setHasStagedContent(_ hasContent: Bool) {
        handle(session.setShelfHasItems(hasContent, now: now))
    }

    func toggleTray() {
        toggleShelfPinned()
    }

    /// Brings the island back from "Hide when idle" (and shows it if it was
    /// switched off), so a mod's news is seen.
    func revealIsland() {
        if !isOverlayVisible { toggleOverlayVisibility() }
        idleHide.update(idle: false, now: now)
        updateIdleHide()
    }

    func layoutChanged() {
        layoutFramesChanged()
    }

    /// A mod was switched on or off (or the mods started).
    fileprivate func modsChanged() {
        withAnimation(NotchStyle.content) { model.mods = registry.running }
        handle(session.setAcceptsDrops(registry.acceptsDrops, now: now))
        updateModColumnsWidth()
    }

    /// Widens the open island by the running mods' columns (none: no change).
    fileprivate func updateModColumnsWidth() {
        let width = NotchMetrics.modColumnsWidth(for: registry.running.map { $0.sideColumnWidth })
        guard width != session.modColumnsWidth else { return }
        let oldPanel = session.panelFrame
        let change = session.setModColumnsWidth(width, now: now)
        resizeOpenIsland(from: oldPanel)
        handle(change)
    }

    /// Settings › Open island size.
    fileprivate func applyOpenIslandSize() {
        let wanted = extras.settings.islandSize
        guard wanted != session.openIslandSize else { return }
        let oldPanel = session.panelFrame
        let change = session.setOpenIslandSize(wanted, now: now)
        guard layout != nil else {
            // Before the first layout: it's picked up there.
            model.metrics = session.metrics
            return
        }
        resizeOpenIsland(from: oldPanel)
        handle(change)
    }

    /// The open island's size changed (mod columns, island size): resize
    /// the window and the island together without clipping either.
    private func resizeOpenIsland(from oldPanel: CGRect) {
        let newPanel = session.panelFrame
        if newPanel.width < oldPanel.width || newPanel.height < oldPanel.height {
            // Shrinking: the window would narrow at once while the island
            // animated down inside it, cutting its edges off. Change both
            // together, without the animation.
            applyIslandGeometry()
        } else {
            // Growing: make room first, then let the island widen into it.
            if panelController?.frame != newPanel {
                panelController?.setFrame(newPanel)
            }
            if model.metrics != session.metrics {
                withAnimation(NotchStyle.morph) { model.metrics = session.metrics }
            }
            layoutFramesChanged()
        }
    }
}

// MARK: - Music

extension AppCoordinator {
    fileprivate func musicSettingsChanged() {
        applyMusicSettings()
    }

    /// Pushes the Music settings into the subsystems that use them.
    fileprivate func applyMusicSettings() {
        let settings = extras.settings
        idleHide.setDelay(IdleHideTimer(persisted: settings.hideWhenIdle).delay, idle: isIdle, now: now)
        lyrics.update(for: nowPlaying.current, enabled: settings.lyrics)
        // Picking a mode that shows lyrics while there are none (they never
        // came, or came back empty at a bad moment): ask again.
        if settings.lyrics, settings.capsuleContent.showsLyrics || settings.panelContent.showsLyrics {
            lyrics.refreshIfMissing(for: nowPlaying.current)
        }
        if model.lyrics != lyrics.current {
            withAnimation(NotchStyle.content) { model.lyrics = lyrics.current }
        }
        applyOpenIslandSize()
        updateActivityLength()
        updateNowPlayingPolling()
        applyAudioSources()
        updateBackdrop()
        updateIdleHide()
    }

    /// The capsule showed another lyric line: measure it, and stretch the
    /// capsule if it wouldn't fit (back to the usual length after).
    fileprivate func capsuleLyricLineChanged(_ line: String?) {
        let width = line.flatMap { $0.isEmpty ? nil : LyricMeasure.capsuleWidth(of: $0) }
        guard width != capsuleLineWidth else { return }
        capsuleLineWidth = width
        updateActivityLength()
    }

    /// The playing capsule is longer when it carries lyrics, and longer
    /// still for a long line.
    fileprivate func updateActivityLength() {
        let content = model.resolvedCapsuleContent
        let length = content.activityLength(lineWidth: content.showsLyrics ? capsuleLineWidth : nil)
        guard length != session.metrics.activityLength else { return }
        let change = session.setActivityLength(length, now: now)
        if model.metrics != session.metrics {
            withAnimation(NotchStyle.morph) { model.metrics = session.metrics }
        }
        if panelController?.frame != session.panelFrame {
            panelController?.setFrame(session.panelFrame)
        }
        handle(change)
    }

    /// Idle: nothing playing, nothing staged, closed, no banner.
    fileprivate var isIdle: Bool {
        isOverlayVisible && session.state == .dormant && model.banner == nil
    }

    fileprivate func updateIdleHide() {
        let hidden = idleHide.update(idle: isIdle, now: now)
        if model.isIdleHidden != hidden {
            model.isIdleHidden = hidden
        }
        if let deadline = idleHide.deadline {
            idleTimer.schedule(interval: max(deadline - now, 0) + 0.01, repeats: false, tolerance: 0.1) { [weak self] in
                self?.updateIdleHide()
            }
        } else {
            idleTimer.invalidate()
        }
    }

    /// "React to" and clashes: which apps the tap leaves out, and which app
    /// the island follows (its icon, and Now Playing's preferred source).
    fileprivate func applyAudioSources() {
        let decision = AudioSourcePolicy.decide(
            audioSources, mode: extras.settings.reactTo,
            previousLeader: sourceLeader, nowPlaying: nowPlayingHint)
        sourceLeader = decision.dominant?.bundleID
        nowPlaying.preferredBundleID = decision.dominant?.bundleID
        updateSourceIcon(dominant: decision.dominant)
        scheduleExclusion(decision.excluded.map { AudioObjectID($0) })
    }

    /// What the Now Playing player says about itself. Browser tabs can't
    /// tell, so they give no hint: a tab's play state is only inferred from
    /// the sound, and feeding that back in would keep the browser leading
    /// (and the wrong tab showing) after the sound came from elsewhere.
    private var nowPlayingHint: NowPlayingHint? {
        guard let info = nowPlaying.current, info.playback != .unknown, info.kind != .browser,
            let bundleID = info.sourceBundleID, !bundleID.isEmpty
        else { return nil }
        return NowPlayingHint(bundleID: bundleID, isPlaying: info.isPlaying)
    }

    /// A new tap is a short gap in the audio, so the excluded set must hold
    /// still for a moment first (a call app blinking its output on and off
    /// would otherwise rebuild the tap every time). Removals of processes
    /// that have quit don't matter to a running tap and wait just the same.
    private func scheduleExclusion(_ excluded: [AudioObjectID]) {
        guard CaptureBackend.usesTap else { return }
        let sorted = excluded.sorted()
        guard sorted != pipeline.excludedProcesses else {
            exclusionTimer.invalidate()
            return
        }
        exclusionTimer.schedule(interval: 1.5, repeats: false, tolerance: 0.2) { [weak self] in
            self?.pipeline.setExcludedProcesses(sorted)
        }
    }

    /// The capsule shows the track's artwork, unless the sound the island
    /// follows comes from another app: then that app's icon.
    fileprivate func updateSourceIcon(dominant: AudioSource? = nil) {
        let leader =
            dominant
            ?? AudioSourcePolicy.decide(
                audioSources, mode: extras.settings.reactTo,
                previousLeader: sourceLeader, nowPlaying: nowPlayingHint
            ).dominant
        let icon: NSImage?
        if let leader, !AudioSourcePolicy.nowPlaying(fromBundleID: nowPlaying.current?.sourceBundleID, matches: leader)
        {
            icon = appIcon(for: leader.bundleID)
        } else {
            icon = nil
        }
        if model.audioSourceIcon !== icon {
            withAnimation(NotchStyle.content) { model.audioSourceIcon = icon }
        }
    }

    private func appIcon(for bundleID: String) -> NSImage? {
        if let cached = appIcons[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 64, height: 64)
        if appIcons.count > 24 { appIcons.removeAll() }
        appIcons[bundleID] = icon
        return icon
    }

    /// Blurred artwork for the immersive panel, made once per artwork.
    fileprivate func updateBackdrop() {
        let source = extras.settings.panelLayout == .immersive ? (nowPlaying.largeArtwork ?? nowPlaying.artwork) : nil
        guard source !== backdropArtwork else { return }
        backdropArtwork = source
        let backdrop = source.flatMap(ArtworkBackdrop.make(from:))
        withAnimation(.smooth(duration: 0.5)) { model.artworkBackdrop = backdrop }
    }
}

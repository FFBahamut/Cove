import AppKit
import CoveCore
import Observation
import SwiftUI

/// The options in Settings that aren't visualizer / island looks (those
/// live on the view model and go through the coordinator). Observable so the
/// Settings window binds straight to it. Mods keep their own options.
@MainActor
@Observable
final class CoveSettings {
    // Music
    var capsuleContent: CapsuleContent = .albumVisualizer
    var panelLayout: PanelLayout = .immersive
    var panelContent: PanelContent = .lyricsVisualizer
    var islandSize: OpenIslandSize = .newInstallDefault
    var pulseStrength: Float = 1
    var lyrics = true
    // Lyrics
    var lyricLayout: LyricLayout = .lineAndNext
    var lyricAlignment: LyricAlignment = .automatic
    var lyricTextSize: LyricTextSize = .standard
    var lyricSweep: LyricSweep = .smooth
    var lyricsFromArtwork = true
    var showTranslations = true
    /// Seconds the lyrics are shown early (negative: late), every song.
    var lyricsTiming: Double = 0
    /// Seconds before the idle island fades out (0 = never).
    var hideWhenIdle: Double = IdleHideTimer.defaultDelay
    var reactTo: AudioReactMode = .anyAudio
    // Closed island
    var capsuleProgress = true
    var trackTitles = true
    // Gentle mode
    var calmAtNight = false
    var saveBattery = false
    // General
    var display: DisplayPreference = .automatic
    var showInDock = false
    var autoUpdateCheck = true

    // Read-only status line for the window (not persisted).
    var launchAtLogin = false

    /// Everything persisted, as one value (the window watches it).
    struct Snapshot: Equatable {
        var capsuleContent: CapsuleContent
        var panelLayout: PanelLayout
        var panelContent: PanelContent
        var islandSize: OpenIslandSize
        var pulseStrength: Float
        var lyrics: Bool
        var lyricLayout: LyricLayout
        var lyricAlignment: LyricAlignment
        var lyricTextSize: LyricTextSize
        var lyricSweep: LyricSweep
        var lyricsFromArtwork, showTranslations: Bool
        var lyricsTiming: Double
        var hideWhenIdle: Double
        var reactTo: AudioReactMode
        var capsuleProgress, trackTitles, calmAtNight, saveBattery, showInDock, autoUpdateCheck: Bool
        var display: DisplayPreference
    }

    var snapshot: Snapshot {
        Snapshot(
            capsuleContent: capsuleContent, panelLayout: panelLayout, panelContent: panelContent,
            islandSize: islandSize, pulseStrength: pulseStrength,
            lyrics: lyrics, lyricLayout: lyricLayout, lyricAlignment: lyricAlignment,
            lyricTextSize: lyricTextSize, lyricSweep: lyricSweep, lyricsFromArtwork: lyricsFromArtwork,
            showTranslations: showTranslations, lyricsTiming: lyricsTiming,
            hideWhenIdle: hideWhenIdle, reactTo: reactTo,
            capsuleProgress: capsuleProgress, trackTitles: trackTitles, calmAtNight: calmAtNight,
            saveBattery: saveBattery, showInDock: showInDock, autoUpdateCheck: autoUpdateCheck, display: display)
    }

    var gentle: GentlePolicy { GentlePolicy(calmAtNight: calmAtNight, saveBattery: saveBattery) }

    private enum Key {
        static let capsuleContent = "Cove.capsuleContent"
        static let panelLayout = "Cove.panelLayout"
        static let panelContent = "Cove.panelContent"
        static let islandSize = "Cove.islandSize"
        static let pulseStrength = "Cove.beatPulse"
        static let lyrics = "Cove.lyrics"
        static let lyricLayout = "Cove.lyricLayout"
        static let lyricAlignment = "Cove.lyricAlignment"
        static let lyricTextSize = "Cove.lyricTextSize"
        static let lyricSweep = "Cove.lyricSweep"
        static let lyricsFromArtwork = "Cove.lyricsFromArtwork"
        static let showTranslations = "Cove.showTranslations"
        static let lyricsTiming = "Cove.lyricsTiming"
        static let hideWhenIdle = "Cove.hideWhenIdle"
        /// Set once the old "Never" default has been moved to 5 seconds.
        static let hideWhenIdleDefault5 = "Cove.hideWhenIdle.default5"
        static let reactTo = "Cove.reactTo"
        static let capsuleProgress = "Cove.capsuleProgress"
        static let trackTitles = "Cove.trackTitles"
        static let calmAtNight = "Cove.calmAtNight"
        static let saveBattery = "Cove.saveBattery"
        static let display = "Cove.display"
        static let showInDock = "Cove.showInDock"
        static let autoUpdateCheck = "Cove.autoUpdateCheck"
    }

    func load(from defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            Key.pulseStrength: 1.0, Key.lyrics: true, Key.hideWhenIdle: IdleHideTimer.defaultDelay,
            Key.lyricsFromArtwork: true, Key.showTranslations: true, Key.lyricsTiming: 0.0,
            Key.capsuleProgress: true, Key.trackTitles: true,
            Key.calmAtNight: false, Key.saveBattery: false,
            Key.showInDock: false, Key.autoUpdateCheck: true,
        ])
        capsuleContent = CapsuleContent(persisted: defaults.string(forKey: Key.capsuleContent))
        panelLayout = PanelLayout(persisted: defaults.string(forKey: Key.panelLayout))
        panelContent = PanelContent(persisted: defaults.string(forKey: Key.panelContent))
        // Large is the default for new installs only. Settings from before
        // the large island (the hide-timer flag every version since 2.1 set
        // on launch, or any saved choice) with no size stored keep the size
        // they had, stored so it stays that way.
        if defaults.string(forKey: Key.islandSize) == nil, Self.hasEarlierSettings(defaults) {
            defaults.set(OpenIslandSize.standard.rawValue, forKey: Key.islandSize)
        }
        islandSize = OpenIslandSize(persisted: defaults.string(forKey: Key.islandSize))
        // Snapped to the choices Settings offers, so its pickers always
        // show a selection.
        let pulse = defaults.float(forKey: Key.pulseStrength)
        pulseStrength = pulse.isFinite ? BeatPulse.strengths.min { abs($0 - pulse) < abs($1 - pulse) } ?? 1 : 1
        lyrics = defaults.bool(forKey: Key.lyrics)
        lyricLayout = LyricLayout(persisted: defaults.string(forKey: Key.lyricLayout))
        lyricAlignment = LyricAlignment(persisted: defaults.string(forKey: Key.lyricAlignment))
        lyricTextSize = LyricTextSize(persisted: defaults.string(forKey: Key.lyricTextSize))
        lyricSweep = LyricSweep(persisted: defaults.string(forKey: Key.lyricSweep))
        lyricsFromArtwork = defaults.bool(forKey: Key.lyricsFromArtwork)
        showTranslations = defaults.bool(forKey: Key.showTranslations)
        lyricsTiming = LyricsTiming.clamped(defaults.double(forKey: Key.lyricsTiming))
        // Up to 2.1 the default was "Never", and Settings saved it along with
        // everything else, so a stored 0 is almost always that old default:
        // move it to 5 seconds once. Any other stored choice is kept, and
        // "Never" picked again from now on sticks.
        if !defaults.bool(forKey: Key.hideWhenIdleDefault5) {
            if defaults.object(forKey: Key.hideWhenIdle) != nil, defaults.double(forKey: Key.hideWhenIdle) == 0 {
                defaults.set(IdleHideTimer.defaultDelay, forKey: Key.hideWhenIdle)
            }
            defaults.set(true, forKey: Key.hideWhenIdleDefault5)
        }
        let hide = IdleHideTimer(persisted: defaults.double(forKey: Key.hideWhenIdle)).persistedValue
        hideWhenIdle = IdleHideTimer.choices.map { $0 ?? 0 }.min { abs($0 - hide) < abs($1 - hide) } ?? 0
        reactTo = AudioReactMode(persisted: defaults.string(forKey: Key.reactTo))
        capsuleProgress = defaults.bool(forKey: Key.capsuleProgress)
        trackTitles = defaults.bool(forKey: Key.trackTitles)
        calmAtNight = defaults.bool(forKey: Key.calmAtNight)
        saveBattery = defaults.bool(forKey: Key.saveBattery)
        display = DisplayPreference(persisted: defaults.string(forKey: Key.display))
        showInDock = defaults.bool(forKey: Key.showInDock)
        autoUpdateCheck = defaults.bool(forKey: Key.autoUpdateCheck)
    }

    /// Whether an earlier version left settings here. Only keys that are
    /// never registered as defaults count (registered ones always read back).
    static func hasEarlierSettings(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: Key.hideWhenIdleDefault5)
            || [
                Key.capsuleContent, Key.panelLayout, Key.panelContent, Key.lyricLayout, Key.lyricTextSize, Key.reactTo,
                Key.display,
            ].contains { defaults.string(forKey: $0) != nil }
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(capsuleContent.rawValue, forKey: Key.capsuleContent)
        defaults.set(panelLayout.rawValue, forKey: Key.panelLayout)
        defaults.set(panelContent.rawValue, forKey: Key.panelContent)
        defaults.set(islandSize.rawValue, forKey: Key.islandSize)
        defaults.set(pulseStrength, forKey: Key.pulseStrength)
        defaults.set(lyrics, forKey: Key.lyrics)
        defaults.set(lyricLayout.rawValue, forKey: Key.lyricLayout)
        defaults.set(lyricAlignment.rawValue, forKey: Key.lyricAlignment)
        defaults.set(lyricTextSize.rawValue, forKey: Key.lyricTextSize)
        defaults.set(lyricSweep.rawValue, forKey: Key.lyricSweep)
        defaults.set(lyricsFromArtwork, forKey: Key.lyricsFromArtwork)
        defaults.set(showTranslations, forKey: Key.showTranslations)
        defaults.set(LyricsTiming.clamped(lyricsTiming), forKey: Key.lyricsTiming)
        defaults.set(hideWhenIdle, forKey: Key.hideWhenIdle)
        defaults.set(reactTo.rawValue, forKey: Key.reactTo)
        defaults.set(capsuleProgress, forKey: Key.capsuleProgress)
        defaults.set(trackTitles, forKey: Key.trackTitles)
        defaults.set(calmAtNight, forKey: Key.calmAtNight)
        defaults.set(saveBattery, forKey: Key.saveBattery)
        defaults.set(display.rawValue, forKey: Key.display)
        defaults.set(showInDock, forKey: Key.showInDock)
        defaults.set(autoUpdateCheck, forKey: Key.autoUpdateCheck)
    }
}

/// Everything the base island does besides drawing music: the banner
/// queue (mods post into it), the music options, gentle mode, the Dock icon
/// and update checks. The coordinator owns one.
@MainActor
final class IslandExtras {
    let settings = CoveSettings()
    let updates = UpdateChecker()

    private let model: NotchViewModel
    private var queue = BannerQueue()
    private let bannerTimer = MainRunLoopTimer()
    private let gentleTimer = MainRunLoopTimer()
    private var applied: CoveSettings.Snapshot?
    /// Per-song lyric timing nudges (menu › Lyrics Timing).
    private(set) var nudges = LyricsNudges()
    /// The playing track's nudge key (nil: nothing playing).
    private(set) var nudgeKey: String?
    /// Pre-duration fallback key (`title|artist`) so existing saved nudges keep working.
    private var legacyNudgeKey: String?

    private enum NudgeKey {
        static let values = "Cove.lyricsNudges"
        static let order = "Cove.lyricsNudgeOrder"
    }

    /// Banners only while the island is on screen.
    var isOverlayVisible: () -> Bool = { true }
    /// Gentle mode changed what the frame-rate profile should be.
    var onPowerPolicyChange: (() -> Void)?
    /// The display choice changed: relayout.
    var onDisplayPreferenceChange: (() -> Void)?
    /// A music option changed (capsule content, lyrics, hide timer, react-to).
    var onMusicSettingsChange: (() -> Void)?
    /// A banner appeared or went away.
    var onBannerChange: (() -> Void)?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(model: NotchViewModel) {
        self.model = model
    }

    func start() {
        settings.load()
        loadNudges()
        apply()
        if settings.autoUpdateCheck { updates.checkIfDue() }
    }

    func stop() {
        bannerTimer.invalidate()
        gentleTimer.invalidate()
    }

    /// Saves and applies the settings (called whenever the window edits them).
    func settingsChanged() {
        settings.save()
        apply()
    }

    private func apply() {
        let previous = applied
        let current = settings.snapshot
        applied = current

        model.showsCapsuleProgress = current.capsuleProgress
        model.showsTrackTitle = current.trackTitles
        withAnimation(NotchStyle.content) {
            model.capsuleContent = current.capsuleContent
            model.panelLayout = current.panelLayout
            model.panelContent = current.panelContent
            model.pulseStrength = current.pulseStrength
            model.lyricsEnabled = current.lyrics
            model.lyricLayout = current.lyricLayout
            model.lyricAlignment = current.lyricAlignment
            model.lyricTextSize = current.lyricTextSize
            model.lyricsFromArtwork = current.lyricsFromArtwork
            model.showsTranslations = current.showTranslations
        }
        model.lyricSweep = current.lyricSweep
        updateLyricsOffset()
        let musicChanged =
            previous == nil
            || current.capsuleContent != previous?.capsuleContent || current.lyrics != previous?.lyrics
            || current.hideWhenIdle != previous?.hideWhenIdle || current.reactTo != previous?.reactTo
            || current.panelLayout != previous?.panelLayout || current.panelContent != previous?.panelContent
            || current.islandSize != previous?.islandSize
        if musicChanged, previous != nil { onMusicSettingsChange?() }

        if current.calmAtNight != previous?.calmAtNight || previous == nil {
            updateGentle()
            if current.calmAtNight {
                gentleTimer.schedule(interval: 60, tolerance: 15) { [weak self] in self?.updateGentle() }
            } else {
                gentleTimer.invalidate()
            }
        }
        if current.saveBattery != previous?.saveBattery, previous != nil {
            onPowerPolicyChange?()
        }
        if current.display != previous?.display, previous != nil {
            onDisplayPreferenceChange?()
        }
        if current.showInDock != previous?.showInDock {
            NSApp.setActivationPolicy(current.showInDock ? .regular : .accessory)
        }
    }

    // MARK: Lyrics timing

    /// The playing track changed (or stopped): pick up its nudge.
    func setLyricsTrack(title: String?, artist: String?, duration: Double? = nil) {
        let key = title.flatMap { LyricsNudges.key(title: $0, artist: artist ?? "", duration: duration) }
        let legacy = title.flatMap { LyricsNudges.key(title: $0, artist: artist ?? "") }
        guard key != nudgeKey || legacy != legacyNudgeKey else { return }
        nudgeKey = key
        legacyNudgeKey = legacy
        updateLyricsOffset()
    }

    /// The playing song's nudge in seconds (positive: earlier); nil with
    /// nothing playing.
    var currentNudge: Double? {
        nudgeKey.map { nudges.value(for: $0, fallbackKey: legacyNudgeKey) }
    }

    /// Moves the playing song's lyrics `delta` seconds earlier (negative:
    /// later), remembered for that song.
    func nudgeLyrics(by delta: Double) {
        guard let nudgeKey else { return }
        nudges.nudge(nudgeKey, fallbackKey: legacyNudgeKey, by: delta)
        saveNudges()
        updateLyricsOffset()
    }

    func resetLyricsNudge() {
        guard let nudgeKey else { return }
        nudges.reset(nudgeKey, fallbackKey: legacyNudgeKey)
        saveNudges()
        updateLyricsOffset()
    }

    private func updateLyricsOffset() {
        let offset =
            LyricsTiming.clamped(settings.lyricsTiming) + nudges.value(for: nudgeKey, fallbackKey: legacyNudgeKey)
        if model.lyricsOffset != offset { model.lyricsOffset = offset }
    }

    private func loadNudges(from defaults: UserDefaults = .standard) {
        let raw = defaults.dictionary(forKey: NudgeKey.values) ?? [:]
        var values: [String: Double] = [:]
        for (key, value) in raw {
            if let number = value as? Double { values[key] = number }
        }
        nudges = LyricsNudges(values: values, order: defaults.stringArray(forKey: NudgeKey.order) ?? [])
    }

    private func saveNudges(to defaults: UserDefaults = .standard) {
        defaults.set(nudges.values, forKey: NudgeKey.values)
        defaults.set(nudges.order, forKey: NudgeKey.order)
    }

    // MARK: Banners

    func post(_ banner: IslandBanner) {
        guard isOverlayVisible() else { return }
        // While the island is open its own controls show the level.
        if banner.isLevel && model.state.isExpanded { return }
        queue.post(banner, now: now)
        sync()
    }

    private func sync() {
        let hadBanner = model.banner != nil
        if model.banner != queue.current {
            let resizes = (model.banner == nil) != (queue.current == nil)
            withAnimation(resizes ? NotchStyle.morph : NotchStyle.content) {
                model.banner = queue.current
            }
        }
        model.bannerSerial = queue.serial
        if let deadline = queue.nextDeadline {
            bannerTimer.schedule(interval: max(deadline - now, 0.02), repeats: false, tolerance: 0.05) { [weak self] in
                guard let self else { return }
                self.queue.expire(now: self.now)
                self.sync()
            }
        } else {
            bannerTimer.invalidate()
        }
        if hadBanner != (model.banner != nil) { onBannerChange?() }
    }

    /// The island opened, or was hidden: drop whatever was showing.
    func clearBanners() {
        queue.clear()
        sync()
    }

    /// Settings window poll.
    func refreshPermissions() {
        settings.launchAtLogin = LaunchAtLoginManager.state == .enabled
    }

    // MARK: Gentle mode

    private func updateGentle() {
        let hour = Calendar.current.component(.hour, from: Date())
        let policy = settings.gentle
        let motion = policy.motionScale(hour: hour)
        let intensity = policy.intensity(hour: hour)
        guard motion != model.motionScale || intensity != model.visualizerIntensity else { return }
        withAnimation(.smooth(duration: 1.2)) {
            model.motionScale = motion
            model.visualizerIntensity = intensity
        }
    }

    func effectiveProfile(_ profile: PowerProfile) -> PowerProfile {
        settings.gentle.effectiveProfile(profile)
    }
}

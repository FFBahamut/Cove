import AppKit
import CoveCore
import Foundation
import ImageIO

/// Apps Cove can read "Now Playing" from directly.
struct MediaAppDescriptor: Sendable, Hashable {
    enum Kind: Sendable, Hashable {
        case spotify
        case music
        case chromium
        case safari
    }

    let bundleID: String
    let name: String
    let kind: Kind

    static let spotify = MediaAppDescriptor(bundleID: "com.spotify.client", name: "Spotify", kind: .spotify)
    static let music = MediaAppDescriptor(bundleID: "com.apple.Music", name: "Music", kind: .music)

    /// Ordered by preference: players first, then browsers.
    static let all: [MediaAppDescriptor] = [
        .spotify, .music,
        MediaAppDescriptor(bundleID: "com.apple.Safari", name: "Safari", kind: .safari),
        MediaAppDescriptor(bundleID: "com.google.Chrome", name: "Chrome", kind: .chromium),
        MediaAppDescriptor(bundleID: "company.thebrowser.Browser", name: "Arc", kind: .chromium),
        MediaAppDescriptor(bundleID: "com.brave.Browser", name: "Brave", kind: .chromium),
        MediaAppDescriptor(bundleID: "com.microsoft.edgemac", name: "Edge", kind: .chromium),
        MediaAppDescriptor(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", kind: .chromium),
    ]

    var isPlayer: Bool { kind == .spotify || kind == .music }
}

/// Result of one background poll.
struct NowPlayingPollResult: Sendable {
    var candidates: [NowPlayingInfo] = []
    /// Artwork bytes from the system Now Playing session, if any.
    var systemArtwork: Data?
    /// Apps whose Automation permission was denied during this poll.
    var newlyDenied: Set<String> = []
}

// MARK: - MediaRemote (system Now Playing session)

/// dlopen'd bridge to MediaRemote's *read* API. Reports any app that
/// publishes Now Playing info (Spotify, Music, Safari/Chrome/YouTube via the
/// Media Session API, VLC, IINA...). On macOS 15.4+ Apple restricted this API
/// to entitled processes; it then returns nothing and the AppleScript
/// providers take over.
final class MediaRemoteInfoBridge: @unchecked Sendable {
    private typealias GetInfo =
        @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private typealias GetPID = @convention(c) (DispatchQueue, @escaping @convention(block) (Int32) -> Void) -> Void

    // Immutable after init.
    private let handle: UnsafeMutableRawPointer?
    private let getInfo: GetInfo?
    private let getPID: GetPID?
    private let callbackQueue = DispatchQueue(label: "Cove.MediaRemote.callbacks", qos: .utility)

    init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
        self.handle = handle
        if let handle, let symbol = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
            getInfo = unsafeBitCast(symbol, to: GetInfo.self)
        } else {
            getInfo = nil
        }
        if let handle, let symbol = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationPID") {
            getPID = unsafeBitCast(symbol, to: GetPID.self)
        } else {
            getPID = nil
        }
    }

    deinit {
        if let handle { dlclose(handle) }
    }

    /// Thread-safe one-shot result box (the callback may arrive after a timeout).
    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        func set(_ value: Value) {
            lock.lock()
            stored = value
            lock.unlock()
        }
        func get() -> Value? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    enum FetchResult {
        /// No symbol, or no answer within the timeout (restricted API).
        case unavailable
        /// The API answered: nothing is playing.
        case nothing
        case info(NowPlayingInfo, artwork: Data?)
    }

    /// Blocking fetch (<= 2 x 0.4 s). Call only from a background queue.
    func fetch(now: TimeInterval, wakeReferenceTime: Double? = nil) -> FetchResult {
        guard let getInfo else { return .unavailable }
        let infoBox = Box<[String: Any]>()
        let infoDone = DispatchSemaphore(value: 0)
        getInfo(callbackQueue) { dictionary in
            if let dictionary, let swiftDictionary = (dictionary as NSDictionary) as? [String: Any] {
                infoBox.set(swiftDictionary)
            }
            infoDone.signal()
        }
        guard infoDone.wait(timeout: .now() + 0.4) == .success else { return .unavailable }
        guard let info = infoBox.get() else { return .nothing }

        var pid: Int32 = 0
        if let getPID {
            let pidBox = Box<Int32>()
            let pidDone = DispatchSemaphore(value: 0)
            getPID(callbackQueue) { value in
                pidBox.set(value)
                pidDone.signal()
            }
            if pidDone.wait(timeout: .now() + 0.4) == .success { pid = pidBox.get() ?? 0 }
        }

        func string(_ key: String) -> String {
            (info["kMRMediaRemoteNowPlayingInfo\(key)"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""
        }
        func number(_ key: String) -> Double? {
            (info["kMRMediaRemoteNowPlayingInfo\(key)"] as? NSNumber)?.doubleValue
        }
        let title = string("Title")
        guard !title.isEmpty else { return .nothing }
        let rate = number("PlaybackRate") ?? 0
        var elapsed = number("ElapsedTime")
        // ElapsedTime is as of Timestamp; advance it to "now" while playing,
        // and stamp it with monotonic systemUptime (without extrapolating pre-wake timestamps across sleep).
        let sampledAt = ProcessInfo.processInfo.systemUptime
        let referenceTime = Date().timeIntervalSinceReferenceDate
        if let base = elapsed, rate > 0, let stamp = info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date {
            let stampTime = stamp.timeIntervalSinceReferenceDate
            let effectiveStamp: Double
            if let wakeReferenceTime, wakeReferenceTime.isFinite, stampTime < wakeReferenceTime {
                effectiveStamp = wakeReferenceTime
            } else {
                effectiveStamp = stampTime
            }
            elapsed = base + max(referenceTime - effectiveStamp, 0) * rate
        }
        var sourceName = "Now Playing"
        var bundleID: String?
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid) {
            bundleID = app.bundleIdentifier
            sourceName = app.localizedName ?? sourceName
        }
        let result = NowPlayingInfo(
            title: title, artist: string("Artist"), album: string("Album"),
            sourceName: sourceName, sourceBundleID: bundleID, kind: .system,
            playback: rate > 0 ? .playing : .paused,
            duration: number("Duration"), elapsed: elapsed, sampledAt: sampledAt,
            rate: rate > 0 ? rate : 1
        )
        return .info(result, artwork: info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data)
    }
}

// MARK: - Background worker

/// Runs MediaRemote and AppleScript queries on one private serial queue, so
/// Apple Events (which can block for up to their timeout if a target app is
/// busy, or while the user answers an Automation prompt) never stall the UI.
/// All mutable state is confined to `queue`.
final class NowPlayingWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Cove.NowPlaying", qos: .utility)
    private let mediaRemote = MediaRemoteInfoBridge()
    private var scripts: [String: NSAppleScript] = [:]  // queue-confined
    private var denied: Set<String> = []  // queue-confined
    private var mediaRemoteMisses = 0  // queue-confined
    private var pollCount = 0  // queue-confined

    /// errAEEventNotPermitted: the user declined Automation for that app.
    private static let notPermitted = -1743

    /// `reader`: the Now Playing reader's latest snapshot when it's running
    /// (`.some(nil)`: it says nothing is playing), nil when it isn't.
    func poll(
        running: Set<String>, useAppleScript: Bool, now: TimeInterval,
        reader: NowPlayingReaderSnapshot?? = nil,
        wakeReferenceTime: Double? = nil
    ) async -> NowPlayingPollResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(
                    returning: self.pollOnQueue(
                        running: running, useAppleScript: useAppleScript,
                        now: now, reader: reader,
                        wakeReferenceTime: wakeReferenceTime))
            }
        }
    }

    /// Sends a transport command to Spotify / Music via AppleScript.
    func sendPlayerCommand(_ command: MediaCommand, to app: MediaAppDescriptor) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let verb: String
                switch command {
                case .togglePlayPause: verb = "playpause"
                case .nextTrack: verb = "next track"
                case .previousTrack: verb = "previous track"
                }
                let source = """
                    if application id "\(app.bundleID)" is running then
                        with timeout of 2 seconds
                            tell application id "\(app.bundleID)" to \(verb)
                        end timeout
                        return "ok"
                    end if
                    return ""
                    """
                let reply = self.run(source: source, cacheKey: "\(app.bundleID).\(verb)", bundleID: app.bundleID)
                continuation.resume(returning: reply == "ok")
            }
        }
    }

    /// Jumps a scriptable player (Spotify / Music) to `seconds`.
    func seekPlayer(_ app: MediaAppDescriptor, to seconds: Double) async -> Bool {
        let position = MediaGestureMath.appleScriptSeconds(seconds)
        return await withCheckedContinuation { continuation in
            queue.async {
                let source = """
                    if application id "\(app.bundleID)" is running then
                        with timeout of 2 seconds
                            tell application id "\(app.bundleID)" to set player position to \(position)
                        end timeout
                        return "ok"
                    end if
                    return ""
                    """
                // Not cached: the literal differs per seek (rare, user-driven).
                let reply = self.run(source: source, cacheKey: nil, bundleID: app.bundleID)
                continuation.resume(returning: reply == "ok")
            }
        }
    }

    /// Plain lyrics of Music's current track (the ones shown in Music's own
    /// lyrics view), or nil. Never launches Music.
    func musicLyrics() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                let bundleID = MediaAppDescriptor.music.bundleID
                guard !self.denied.contains(bundleID) else {
                    continuation.resume(returning: nil)
                    return
                }
                let source = """
                    if application id "\(bundleID)" is running then
                        with timeout of 3 seconds
                            tell application id "\(bundleID)"
                                if player state is not stopped then return lyrics of current track
                            end tell
                        end timeout
                    end if
                    return ""
                    """
                let reply = self.run(source: source, cacheKey: "\(bundleID).lyrics", bundleID: bundleID)
                let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: text.isEmpty ? nil : text)
            }
        }
    }

    /// Lets the user retry after re-enabling Automation in System Settings.
    func clearDenied() {
        queue.async { self.denied.removeAll() }
    }

    private func pollOnQueue(
        running: Set<String>, useAppleScript: Bool, now: TimeInterval,
        reader: NowPlayingReaderSnapshot??,
        wakeReferenceTime: Double?
    ) -> NowPlayingPollResult {
        var result = NowPlayingPollResult()
        pollCount &+= 1
        var systemTrack: NowPlayingInfo?
        if let reader {
            // The reader sees the system's Now Playing (which app, which tab,
            // its artwork); asking MediaRemote here would only time out.
            if let snapshot = reader {
                let info = Self.candidate(from: snapshot)
                result.candidates.append(info)
                result.systemArtwork = snapshot.state.artwork
                if info.isPlaying { systemTrack = info }
            }
        } else if mediaRemoteMisses < 3 || pollCount % 20 == 0 {
            // Where MediaRemote is restricted (macOS 15.4+) it never answers:
            // after 3 misses only retry it every 20th poll instead of waiting
            // for its timeout every time.
            switch mediaRemote.fetch(now: now, wakeReferenceTime: wakeReferenceTime) {
            case .unavailable:
                mediaRemoteMisses = min(mediaRemoteMisses + 1, 3)
            case .nothing:
                mediaRemoteMisses = 0
            case .info(let info, let artwork):
                mediaRemoteMisses = 0
                result.candidates.append(info)
                result.systemArtwork = artwork
                if info.isPlaying { systemTrack = info }
            }
        }
        guard useAppleScript else { return result }
        // If system Now Playing is already playing, only query the matching
        // scriptable player (Spotify / Music) to get its exact `player position`
        // instead of polling every browser tab.
        let targets: [MediaAppDescriptor]
        if let systemTrack {
            let matchingPlayer = MediaAppDescriptor.all.first {
                $0.isPlayer && $0.bundleID == systemTrack.sourceBundleID
                    && running.contains($0.bundleID) && !denied.contains($0.bundleID)
            }
            guard let matchingPlayer else { return result }
            targets = [matchingPlayer]
        } else {
            targets = MediaAppDescriptor.all.filter { running.contains($0.bundleID) && !denied.contains($0.bundleID) }
        }
        for app in targets {
            let deniedBefore = denied
            switch app.kind {
            case .spotify, .music:
                // The player reads its position somewhere during the call:
                // stamp it with the middle of the call, not the poll's start.
                let asked = ProcessInfo.processInfo.systemUptime
                guard
                    let reply = run(
                        source: Self.playerScript(app), cacheKey: "\(app.bundleID).state", bundleID: app.bundleID),
                    let info = PlayerScriptParser.parse(
                        reply: reply, sourceName: app.name, bundleID: app.bundleID,
                        durationUnit: app.kind == .spotify ? .milliseconds : .seconds,
                        now: (asked + ProcessInfo.processInfo.systemUptime) / 2)
                else { break }
                result.candidates.append(info)
            case .chromium, .safari:
                let asked = ProcessInfo.processInfo.systemUptime
                guard
                    let reply = run(
                        source: Self.browserScript(app), cacheKey: "\(app.bundleID).tabs", bundleID: app.bundleID)
                else { break }
                result.candidates.append(
                    contentsOf: BrowserMediaParser.parseTabList(
                        reply: reply, browserName: app.name, browserBundleID: app.bundleID,
                        now: (asked + ProcessInfo.processInfo.systemUptime) / 2))
            }
            result.newlyDenied.formUnion(denied.subtracting(deniedBefore))
        }
        return result
    }

    /// The reader's snapshot as a candidate, credited to the app it belongs to
    /// (the browser, for a tab), named as the app names itself.
    private static func candidate(from snapshot: NowPlayingReaderSnapshot) -> NowPlayingInfo {
        let state = snapshot.state
        var bundleID = state.appBundleID
        var name: String?
        if state.pid > 0, let app = NSRunningApplication(processIdentifier: state.pid) {
            if bundleID == nil { bundleID = app.bundleIdentifier.map(AudioSourceCatalog.canonicalBundleID) }
            if app.bundleIdentifier.map(AudioSourceCatalog.canonicalBundleID) == bundleID { name = app.localizedName }
        }
        if name == nil, let bundleID {
            name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
        }
        return state.info(
            sourceName: name ?? "Now Playing",
            sourceBundleID: bundleID,
            uptime: ProcessInfo.processInfo.systemUptime,
            anchoredAt: snapshot.arrivalUptime,
            arrivalReferenceTime: snapshot.arrivalReferenceTime,
            wakeReferenceTime: snapshot.wakeReferenceTime
        )
    }

    /// Compiles (once) and runs a script. Returns its string result or nil.
    private func run(source: String, cacheKey: String?, bundleID: String) -> String? {
        let script: NSAppleScript
        if let cacheKey, let cached = scripts[cacheKey] {
            script = cached
        } else {
            guard let compiled = NSAppleScript(source: source) else { return nil }
            var compileError: NSDictionary?
            guard compiled.compileAndReturnError(&compileError) else { return nil }
            if let cacheKey { scripts[cacheKey] = compiled }
            script = compiled
        }
        var error: NSDictionary?
        let descriptor = script.executeAndReturnError(&error)
        if let error {
            if (error[NSAppleScript.errorNumber] as? Int) == Self.notPermitted {
                denied.insert(bundleID)
            }
            return nil
        }
        return descriptor.stringValue
    }

    private static func playerScript(_ app: MediaAppDescriptor) -> String {
        let artwork = app.kind == .spotify ? " & d & (artwork url of t)" : ""
        return """
            if application id "\(app.bundleID)" is running then
                with timeout of 2 seconds
                    tell application id "\(app.bundleID)"
                        try
                            set d to character id 31
                            set s to (player state as text)
                            if s is "stopped" then return "stopped"
                            set t to current track
                            return s & d & (name of t) & d & (artist of t) & d & (album of t) & d & ((duration of t) as text) & d & ((player position) as text)\(artwork)
                        on error
                            return "stopped"
                        end try
                    end tell
                end timeout
            end if
            return "stopped"
            """
    }

    private static func browserScript(_ app: MediaAppDescriptor) -> String {
        let titleProperty = app.kind == .safari ? "name" : "title"
        let frontTab = app.kind == .safari ? "current tab of front window" : "active tab of front window"
        return """
            if application id "\(app.bundleID)" is running then
                set u to {}
                set n to {}
                set f to ""
                with timeout of 2 seconds
                    tell application id "\(app.bundleID)"
                        try
                            set u to URL of every tab of every window
                            set n to \(titleProperty) of every tab of every window
                        on error
                            return ""
                        end try
                        try
                            set f to URL of \(frontTab)
                        end try
                    end tell
                end timeout
                set oldDelimiters to AppleScript's text item delimiters
                set AppleScript's text item delimiters to (character id 30)
                set us to u as text
                set ns to n as text
                set AppleScript's text item delimiters to oldDelimiters
                if f is missing value then set f to ""
                return us & (character id 29) & ns & (character id 29) & f
            end if
            return ""
            """
    }
}

// MARK: - Service

/// Polls "what's playing" (only while the pill is expanded), resolves one
/// source with `NowPlayingArbiter`, loads artwork and routes transport
/// commands to the right app.
@MainActor
final class NowPlayingService {
    private(set) var current: NowPlayingInfo?
    private(set) var artwork: NSImage?
    private(set) var sourceIcon: NSImage?
    private(set) var deniedApps: Set<String> = []
    /// Larger artwork for the immersive panel (decoded from the same data).
    private(set) var largeArtwork: NSImage?

    /// Called after every change of `current`, `artwork` or `sourceIcon`.
    var onChange: (() -> Void)?
    /// Whether the system audio tap currently hears audio (for browser tabs).
    var isAudioActive = false
    /// App the audio is coming from (canonical bundle id): its Now Playing
    /// entry wins when several apps report one.
    var preferredBundleID: String? {
        didSet {
            if preferredBundleID != oldValue, isActive { refreshSoon(delay: 0.1) }
        }
    }
    var useAppleScript = true {
        didSet {
            guard useAppleScript != oldValue else { return }
            if useAppleScript {
                worker.clearDenied()
                deniedApps.removeAll()
            }
            refreshSoon()
        }
    }

    static let pollInterval: TimeInterval = NowPlayingRefresh.standardInterval
    /// Current polling cadence (longer for Spotify / Music, whose change
    /// notifications trigger immediate refreshes).
    private(set) var refreshInterval: TimeInterval = NowPlayingRefresh.standardInterval

    private let worker = NowPlayingWorker()
    private let reader = NowPlayingReader()
    private let fallback: MediaController
    private let timer = MainRunLoopTimer()
    private let refreshTimer = MainRunLoopTimer()
    private var isPolling = false
    /// A refresh asked for while a poll was running: run another as soon
    /// as it returns (a player notification must never be dropped).
    private var pollAgain = false
    private var isActive = false
    /// Closed island: poll more slowly (the capsule only needs the track,
    /// the artwork and roughly where it is, for lyrics).
    private var isRelaxed = false
    /// Closed island is actively displaying floating capsule lyrics.
    private var isClosedLyricsVisible = false
    private var artworkKey: String?
    /// The system artwork currently shown (compared by content: a new
    /// cover of the same size must still replace the old one).
    private var shownSystemArtwork: Data?
    private var artworkTask: Task<Void, Never>?
    private var iconCache: [String: NSImage] = [:]
    private var playerObservers: [any NSObjectProtocol] = []
    private var lastWakeReferenceTime: Double?

    init(fallback: MediaController) {
        self.fallback = fallback
        reader.onChange = { [weak self] in
            guard let self, self.isActive else { return }
            self.refreshSoon(delay: 0.02)
        }
    }

    /// Starts (immediately polls) or stops polling. `relaxed`: at most every
    /// 4 s (or `2 s` when closed-capsule lyrics are visible); otherwise 1.5 s / 5 s.
    func setActive(_ active: Bool, relaxed: Bool = false, closedLyricsVisible: Bool = false) {
        let lyricsVisible = relaxed && closedLyricsVisible
        guard active != isActive || (active && (relaxed != isRelaxed || lyricsVisible != isClosedLyricsVisible)) else {
            return
        }
        let wasActive = isActive
        let wasRelaxed = isRelaxed
        isActive = active
        isRelaxed = relaxed
        isClosedLyricsVisible = lyricsVisible
        if active {
            reader.start()
            if !wasActive || (wasRelaxed && !relaxed) { poll() }
            schedulePolling()
            observePlayers()
        } else {
            reader.stop()
            timer.invalidate()
            refreshTimer.invalidate()
        }
    }

    /// Listens for Spotify / Music announcements even while polling rests,
    /// so a song resumed after a long pause is noticed at once (that's what
    /// wakes a capture parked in standby). Costs nothing until they post.
    func watchPlayers() {
        observePlayers()
    }

    func stop() {
        setActive(false)
        reader.stop()
        removePlayerObservers()
        artworkTask?.cancel()
    }

    private func schedulePolling() {
        let interval = NowPlayingRefresh.pollInterval(
            for: current,
            playerNotificationsEnabled: useAppleScript,
            relaxed: isRelaxed,
            closedLyricsVisible: isClosedLyricsVisible
        )
        timer.schedule(interval: interval, tolerance: interval * 0.2) { [weak self] in self?.poll() }
    }

    /// Plain lyrics from Music (see `NowPlayingWorker.musicLyrics`), only
    /// when it's the current source and scripting it is allowed.
    func musicAppLyrics() async -> String? {
        guard useAppleScript, current?.sourceBundleID == MediaAppDescriptor.music.bundleID,
            !deniedApps.contains(MediaAppDescriptor.music.bundleID)
        else { return nil }
        return await worker.musicLyrics()
    }

    /// Spotify / Music announce track and play-state changes: refresh at
    /// once instead of waiting for the next poll.
    private func observePlayers() {
        guard playerObservers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for name in NowPlayingRefresh.playerNotificationNames {
            let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) {
                @Sendable [weak self] _ in
                MainActor.assumeIsolated { self?.playerAnnounced() }
            }
            playerObservers.append(token)
        }
    }

    /// Polling: refresh now. Resting: one poll, so the island learns the
    /// player started (and everything that follows from it).
    private func playerAnnounced() {
        if isActive {
            refreshSoon(delay: 0.05)
        } else {
            refreshTimer.schedule(interval: 0.05, repeats: false) { [weak self] in self?.poll(requested: true) }
        }
    }

    private func removePlayerObservers() {
        let center = DistributedNotificationCenter.default()
        for token in playerObservers { center.removeObserver(token) }
        playerObservers.removeAll()
    }

    /// Play/pause/next/previous for the current source.
    func send(_ command: MediaCommand) {
        // Optimistic feedback: flip the play state immediately.
        if command == .togglePlayPause, var info = current {
            let now = ProcessInfo.processInfo.systemUptime
            info.elapsed = info.elapsed(at: now)
            info.sampledAt = now
            info.playback = info.isPlaying ? .paused : .playing
            current = info
            onChange?()
        }
        if useAppleScript, let info = current, info.kind != .browser,
            let bundleID = info.sourceBundleID,
            let app = MediaAppDescriptor.all.first(where: { $0.bundleID == bundleID && $0.isPlayer }),
            !deniedApps.contains(bundleID)
        {
            Task { [weak self] in
                guard let self else { return }
                let ok = await self.worker.sendPlayerCommand(command, to: app)
                if !ok { self.fallback.send(command) }
                self.refreshSoon()
            }
        } else if reader.isLive, current?.kind == .system {
            // Straight to the app that's playing (a browser tab included).
            reader.send(command)
            refreshSoon()
        } else {
            fallback.send(command)
            refreshSoon()
        }
    }

    /// Spotify / Music with a known duration (AppleScript `player position`),
    /// or anything the Now Playing reader reports with one.
    var canSeek: Bool {
        guard let info = current, info.duration != nil else { return false }
        if info.kind == .system { return reader.isLive }
        guard useAppleScript, info.kind == .app,
            let bundleID = info.sourceBundleID, !deniedApps.contains(bundleID)
        else { return false }
        return MediaAppDescriptor.all.contains { $0.bundleID == bundleID && $0.isPlayer }
    }

    func seek(to seconds: Double) {
        guard canSeek, var info = current else { return }
        if info.kind == .system {
            info.elapsed = seconds
            info.sampledAt = ProcessInfo.processInfo.systemUptime
            current = info
            onChange?()
            reader.seek(to: seconds)
            refreshSoon(delay: 0.4)
            return
        }
        guard let bundleID = info.sourceBundleID,
            let app = MediaAppDescriptor.all.first(where: { $0.bundleID == bundleID && $0.isPlayer })
        else { return }
        // Optimistic: move the bar now; the follow-up poll confirms.
        info.elapsed = seconds
        info.sampledAt = ProcessInfo.processInfo.systemUptime
        current = info
        onChange?()
        Task { [weak self] in
            guard let self else { return }
            _ = await self.worker.seekPlayer(app, to: seconds)
            self.refreshSoon()
        }
    }

    /// Another app started or stopped making sound: look again now
    /// rather than at the next poll.
    func audioSourcesChanged() {
        refreshSoon(delay: 0.1)
    }

    private func refreshSoon(delay: TimeInterval = 0.35) {
        guard isActive else { return }
        refreshTimer.schedule(interval: delay, repeats: false) { [weak self] in self?.poll(requested: true) }
    }

    /// `requested`: a refresh asked for by an event (a player notification,
    /// a source change). One that lands mid-poll runs right after it; a
    /// regular tick that lands mid-poll is simply skipped.
    /// Refreshes MediaRemote and schedules an immediate poll after system sleep/wake.
    func systemDidWake() {
        let wallNow = Date().timeIntervalSinceReferenceDate
        lastWakeReferenceTime = wallNow
        if reader.isLive {
            reader.refreshAfterWake(referenceTime: wallNow)
        }
        guard isActive else { return }
        if isPolling {
            pollAgain = true
        } else {
            refreshSoon(delay: 0.02)
        }
    }

    private func poll(requested: Bool = false) {
        guard !isPolling else {
            if requested { pollAgain = true }
            return
        }
        isPolling = true
        pollAgain = false
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .intersection(MediaAppDescriptor.all.map(\.bundleID))
        let useScripts = useAppleScript
        let now = ProcessInfo.processInfo.systemUptime
        let readerSnapshot: NowPlayingReaderSnapshot?? = reader.isLive ? .some(reader.snapshot) : nil
        let wakeWall = lastWakeReferenceTime
        Task { [weak self] in
            guard let self else { return }
            let result = await self.worker.poll(
                running: running, useAppleScript: useScripts, now: now,
                reader: readerSnapshot, wakeReferenceTime: wakeWall)
            self.isPolling = false
            self.apply(result)
            if self.pollAgain {
                self.pollAgain = false
                self.refreshSoon(delay: 0.05)
            }
        }
    }

    private func apply(_ result: NowPlayingPollResult) {
        if !result.newlyDenied.isEmpty { deniedApps.formUnion(result.newlyDenied) }
        let chosen = NowPlayingArbiter.choose(
            result.candidates, previous: current, audioActive: isAudioActive,
            preferredBundleID: preferredBundleID)
        let systemOwner = result.candidates.first { $0.kind == .system }?.sourceBundleID
        let iconChanged = updateSourceIcon(for: chosen)
        let artworkChanged = updateArtwork(
            for: chosen, systemArtwork: result.systemArtwork,
            systemBundleID: systemOwner)
        let interval = NowPlayingRefresh.interval(for: chosen, playerNotificationsEnabled: useAppleScript)
        let intervalChanged = interval != refreshInterval
        if intervalChanged {
            refreshInterval = interval
            if isActive { schedulePolling() }
        }
        guard chosen != current || iconChanged || artworkChanged || intervalChanged else { return }
        // Same track, same state, same position: only re-stamped. Keep the
        // old value, so nothing downstream re-runs on every poll.
        if !iconChanged, !artworkChanged, !intervalChanged,
            let chosen, chosen.sameApartFromClock(current, now: ProcessInfo.processInfo.systemUptime)
        {
            return
        }
        current = chosen
        onChange?()
    }

    @discardableResult
    private func updateSourceIcon(for info: NowPlayingInfo?) -> Bool {
        guard let bundleID = info?.sourceBundleID else {
            let changed = sourceIcon != nil
            sourceIcon = nil
            return changed
        }
        let icon: NSImage?
        if let cached = iconCache[bundleID] {
            icon = cached
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let image = NSWorkspace.shared.icon(forFile: url.path)
            image.size = NSSize(width: 32, height: 32)
            iconCache[bundleID] = image
            icon = image
        } else {
            icon = nil
        }
        let changed = icon !== sourceIcon
        sourceIcon = icon
        return changed
    }

    /// Returns true when the artwork was cleared synchronously.
    private func updateArtwork(
        for info: NowPlayingInfo?, systemArtwork: Data?,
        systemBundleID: String? = nil
    ) -> Bool {
        guard let info else {
            artworkKey = nil
            shownSystemArtwork = nil
            artworkTask?.cancel()
            let changed = artwork != nil
            artwork = nil
            largeArtwork = nil
            return changed
        }
        let key: String
        let sameSystemApp =
            info.kind == .system
            || (info.artworkURL == nil && systemBundleID != nil && systemBundleID == info.sourceBundleID)
        if sameSystemApp {
            let systemKey = "system|\(info.trackKey)"
            if let systemArtwork {
                guard systemKey != artworkKey || systemArtwork != shownSystemArtwork else { return false }
                artworkKey = systemKey
                shownSystemArtwork = systemArtwork
                artworkTask?.cancel()
                artwork = Self.thumbnail(from: systemArtwork)
                largeArtwork = Self.thumbnail(from: systemArtwork, maxPixels: Self.largePixels)
                return true
            }
            // The same track for a moment without its artwork (it's sent
            // after the title): keep the cover rather than flash the icon.
            if systemKey == artworkKey { return false }
        }
        shownSystemArtwork = nil
        guard let urlString = info.artworkURL, let url = URL(string: urlString) else {
            guard artworkKey != nil || artwork != nil else { return false }
            artworkKey = nil
            artworkTask?.cancel()
            artwork = nil
            largeArtwork = nil
            return true
        }
        key = urlString
        guard key != artworkKey else { return false }
        artworkKey = key
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                (response as? HTTPURLResponse)?.statusCode == 200,
                data.count < 4_000_000,
                !Task.isCancelled
            else { return }
            guard let self, self.artworkKey == key else { return }
            self.artwork = Self.thumbnail(from: data)
            self.largeArtwork = Self.thumbnail(from: data, maxPixels: Self.largePixels)
            self.onChange?()
        }
        // Keep showing the previous artwork until the new one arrives,
        // unless the track changed (then show the app icon meanwhile).
        if let previous = current, previous.trackKey != info.trackKey, artwork != nil {
            artwork = nil
            largeArtwork = nil
            return true
        }
        return false
    }

    /// Pixel size of the immersive panel's artwork: sharp on Retina up to
    /// the large island's 182 pt cover (decoded once per track).
    static let largePixels = 384

    /// Decodes at most `maxPixels` (96 = Retina 48 pt) -> small memory
    /// footprint: about 36 KB for the thumbnail, about 590 KB for the large one.
    private static func thumbnail(from data: Data, maxPixels: Int = 96) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let points = CGFloat(maxPixels) / 2
        return NSImage(
            cgImage: image,
            size: NSSize(width: points, height: points * CGFloat(image.height) / CGFloat(max(image.width, 1))))
    }
}

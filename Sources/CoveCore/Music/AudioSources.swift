import Foundation

/// What kind of app is making a sound, in priority order: when several
/// play at once, the island follows the highest one.
public enum AudioSourceKind: Int, Sendable, Comparable, CaseIterable, CustomStringConvertible {
    /// Alert sounds, speech, background daemons.
    case system = 0
    /// FaceTime, Zoom, Teams, Discord, Slack huddles…
    case call = 1
    /// Games and everything else.
    case other = 2
    case browser = 3
    case video = 4
    case music = 5

    public static func < (lhs: AudioSourceKind, rhs: AudioSourceKind) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String {
        switch self {
        case .system: return "System"
        case .call: return "Call"
        case .other: return "App"
        case .browser: return "Browser"
        case .video: return "Video"
        case .music: return "Music"
        }
    }
}

/// "React to": music (and other media) only, or any sound at all.
public enum AudioReactMode: String, Sendable, CaseIterable {
    case musicOnly
    case anyAudio

    public init(persisted: String?) {
        self = persisted.flatMap(AudioReactMode.init(rawValue:)) ?? .anyAudio
    }

    public var displayName: String {
        switch self {
        case .musicOnly: return "Music only"
        case .anyAudio: return "Any audio"
        }
    }

    /// One line for Settings.
    public var explanation: String {
        switch self {
        case .musicOnly:
            return
                "The island moves only to music, video and browser tabs. Calls, games and system sounds are left out (on macOS 14.2 and later)."
        case .anyAudio:
            return
                "The island moves to every sound. When several apps play at once, music wins over a call, then the rest; the icon shows the app being followed."
        }
    }

    /// Kinds the island reacts to in this mode.
    public func allows(_ kind: AudioSourceKind) -> Bool {
        switch self {
        case .anyAudio: return true
        case .musicOnly: return kind >= .browser
        }
    }
}

/// One Core Audio process object (macOS 14.2+), as the policy sees it.
public struct AudioSource: Sendable, Equatable, Hashable {
    /// The process's `AudioObjectID` (what a tap excludes).
    public let objectID: UInt32
    public let pid: Int32
    /// The bundle ID Core Audio reports (often a helper's).
    public let rawBundleID: String
    public let isRunningOutput: Bool

    public init(objectID: UInt32, pid: Int32, rawBundleID: String, isRunningOutput: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.rawBundleID = rawBundleID
        self.isRunningOutput = isRunningOutput
    }

    /// The app it belongs to (helpers folded into their app).
    public var bundleID: String { AudioSourceCatalog.canonicalBundleID(rawBundleID) }
    public var kind: AudioSourceKind { AudioSourceCatalog.kind(of: bundleID) }
}

/// Bundle IDs -> apps and kinds.
public enum AudioSourceCatalog {
    public static let music: Set<String> = [
        "com.apple.Music", "com.apple.iTunes", "com.apple.podcasts", "com.spotify.client", "com.tidal.desktop",
        "com.deezer.deezer-desktop", "com.amazon.music", "com.coppertino.Vox", "tv.plex.plexamp",
        "com.soundcloud.desktop", "com.pandora.desktop", "com.ciderapp.Cider", "sh.cider.mac",
        "com.yandex.music", "com.qobuz.QobuzDesktop", "com.roon.Roon", "com.audirvana.Audirvana-Studio",
        "com.swinsian.Swinsian", "com.foobar2000.mac", "com.shabinder.spotiflyer", "fm.overcast.overcast",
        "au.com.shiftyjelly.PocketCasts", "com.vinyls.app", "com.th-ch.youtube-music",
    ]
    public static let video: Set<String> = [
        "com.colliderli.iina", "org.videolan.vlc", "com.apple.QuickTimePlayerX", "com.apple.TV",
        "com.firecore.infuse", "tv.plex.desktop", "com.netflix.Netflix", "io.mpv", "com.movist.MovistPro",
        "com.apple.FinalCut", "org.xbmc.kodi", "com.elmedia.player",
    ]
    public static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.canary",
        "com.google.Chrome.beta", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "company.thebrowser.Browser", "company.thebrowser.dia", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.vivaldi.Vivaldi", "com.kagi.kagimacOS",
        "app.zen-browser.zen", "org.torproject.torbrowser", "com.sigmaos.sigmaos.macos", "ai.perplexity.comet",
    ]
    public static let calls: Set<String> = [
        "com.apple.FaceTime", "com.apple.telephonyutilities.callservicesd", "com.apple.mobilephone",
        "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2", "com.hnc.Discord", "com.hnc.DiscordPTB",
        "com.hnc.DiscordCanary", "com.tinyspeck.slackmacgap", "com.cisco.webexmeetingsapp", "com.webex.meetingmanager",
        "Cisco-Systems.Spark", "com.skype.skype", "net.whatsapp.WhatsApp", "desktop.WhatsApp", "ru.keepcoder.Telegram",
        "com.tdesktop.Telegram", "org.whispersystems.signal-desktop", "com.apple.iChat", "com.google.meet",
        "com.ringcentral.glip", "com.gotomeeting.GoToMeeting", "com.logmein.GoToMeeting", "com.bluejeans.BlueJeans",
        "com.around.Around", "com.loom.desktop", "co.tuple.app", "com.livestorm.app", "com.pop.pop.app",
        "com.microsoft.SkypeForBusiness", "com.viber.osx", "com.facebook.archon", "com.facebook.Messenger",
    ]

    /// Folds helper processes into their app:
    /// "com.google.Chrome.helper.Renderer" -> "com.google.Chrome",
    /// "com.hnc.Discord.helper" -> "com.hnc.Discord", Safari's WebKit
    /// processes -> Safari, Firefox's plugin container -> Firefox, Zoom's
    /// meeting host -> Zoom.
    public static func canonicalBundleID(_ raw: String) -> String {
        let id = raw.trimmingCharacters(in: .whitespaces)
        if id.hasPrefix("com.apple.WebKit.") { return "com.apple.Safari" }
        if id == "org.mozilla.plugincontainer" || id.hasPrefix("org.mozilla.firefox.") { return "org.mozilla.firefox" }
        if id.hasPrefix("us.zoom.") { return "us.zoom.xos" }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        if let helper = parts.firstIndex(where: { $0.lowercased().hasPrefix("helper") }), helper >= 2 {
            return parts[..<helper].joined(separator: ".")
        }
        return id
    }

    public static func kind(of bundleID: String) -> AudioSourceKind {
        let id = canonicalBundleID(bundleID)
        if music.contains(id) { return .music }
        if video.contains(id) { return .video }
        if browsers.contains(id) { return .browser }
        if calls.contains(id) { return .call }
        if id.isEmpty || id.hasPrefix("com.apple.") { return .system }
        let lower = id.lowercased()
        if lower.contains("spotify") || lower.contains("music") || lower.contains("podcast") { return .music }
        return .other
    }
}

/// What the island should listen to right now.
public struct AudioSourceDecision: Sendable, Equatable {
    /// Process objects the capture tap leaves out (sorted).
    public let excluded: [UInt32]
    /// The source the island shows (icon / artwork), nil when nothing it
    /// reacts to is playing.
    public let dominant: AudioSource?
    /// Something the island reacts to is playing.
    public let isRelevantAudioPlaying: Bool

    public init(excluded: [UInt32], dominant: AudioSource?, isRelevantAudioPlaying: Bool) {
        self.excluded = excluded
        self.dominant = dominant
        self.isRelevantAudioPlaying = isRelevantAudioPlaying
    }

    public static let none = AudioSourceDecision(excluded: [], dominant: nil, isRelevantAudioPlaying: false)
}

/// What the player itself says about the track Now Playing shows. Core
/// Audio's "is this process outputting" flag can't tell a paused Spotify
/// that still holds its audio unit open from a playing one, and during a
/// call voice processing can leave the flag off while the music is
/// audible. A player that reports its own state is believed over the flag.
public struct NowPlayingHint: Sendable, Equatable {
    /// Canonical bundle ID of the player.
    public let bundleID: String
    public let isPlaying: Bool

    public init(bundleID: String, isPlaying: Bool) {
        self.bundleID = AudioSourceCatalog.canonicalBundleID(bundleID)
        self.isPlaying = isPlaying
    }
}

/// Which sources count, and which one leads. Pure, so every clash can be
/// tested:
///
/// - "Music only" leaves out calls, system sounds and other apps entirely;
///   music apps, video players and browsers count.
/// - In both modes a call is left out while something ranked above it
///   plays (music on during a Zoom call: the island shows the music and
///   its visualizer ignores the voices). Alone, a call counts in "Any
///   audio".
/// - A `NowPlayingHint` decides whether its player is playing, whatever
///   Core Audio says, and a playing player leads even before Core Audio
///   lists a process for it.
/// - The leader is the highest kind playing; on a tie the previous leader
///   stays (no flapping between two browsers), then the lowest PID.
public enum AudioSourcePolicy {
    public static func decide(
        _ sources: [AudioSource], mode: AudioReactMode, previousLeader: String? = nil,
        nowPlaying hint: NowPlayingHint? = nil
    ) -> AudioSourceDecision {
        var playing = sources.filter { source in
            if let hint, source.bundleID == hint.bundleID { return hint.isPlaying }
            return source.isRunningOutput
        }.map { source in
            // Normalized, so a hinted source reads as playing downstream.
            source.isRunningOutput
                ? source
                : AudioSource(
                    objectID: source.objectID, pid: source.pid, rawBundleID: source.rawBundleID, isRunningOutput: true)
        }
        if let hint, hint.isPlaying, !playing.contains(where: { $0.bundleID == hint.bundleID }) {
            // Not a Core Audio process (yet): leads, but there's nothing to exclude.
            playing.append(AudioSource(objectID: 0, pid: 0, rawBundleID: hint.bundleID, isRunningOutput: true))
        }
        let topPlaying = playing.map(\.kind).filter(mode.allows).max()
        let callsYield = (topPlaying ?? .system) > .call

        var excluded: [UInt32] = []
        for source in sources {
            let kind = source.kind
            if !mode.allows(kind) || (kind == .call && callsYield) {
                excluded.append(source.objectID)
            }
        }
        excluded.sort()
        let excludedSet = Set(excluded)
        let candidates = playing.filter {
            mode.allows($0.kind) && ($0.objectID == 0 || !excludedSet.contains($0.objectID))
        }
        let leader = candidates.min { a, b in
            if a.kind != b.kind { return a.kind > b.kind }
            let aWasLeader = a.bundleID == previousLeader
            let bWasLeader = b.bundleID == previousLeader
            if aWasLeader != bWasLeader { return aWasLeader }
            return a.pid < b.pid
        }
        return AudioSourceDecision(excluded: excluded, dominant: leader, isRelevantAudioPlaying: !candidates.isEmpty)
    }

    /// Whether the Now Playing track belongs to `source`, so its artwork can
    /// stand for it (otherwise the island shows the source app's icon).
    public static func nowPlaying(fromBundleID nowPlayingBundleID: String?, matches source: AudioSource?) -> Bool {
        guard let source else { return true }  // nothing known: trust Now Playing
        guard let nowPlayingBundleID, !nowPlayingBundleID.isEmpty else { return false }
        return AudioSourceCatalog.canonicalBundleID(nowPlayingBundleID) == source.bundleID
    }
}

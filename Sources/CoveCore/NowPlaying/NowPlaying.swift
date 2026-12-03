import Foundation

// Now Playing model: track info and playback state, parsed from player, browser and system replies.
public enum PlaybackState: String, Sendable, Equatable {
    case playing
    case paused
    /// Browser tabs: the page is open but its play state cannot be read.
    case unknown
}

public enum NowPlayingSourceKind: String, Sendable, Equatable {
    /// The system Now Playing session (MediaRemote): any app.
    case system
    /// A scriptable player app (Spotify, Music).
    case app
    /// A media site open in a browser tab (YouTube, Spotify Web...).
    case browser
}

/// What is playing, from which app, and where in the track.
public struct NowPlayingInfo: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// User-facing source, e.g. "Spotify" or "YouTube, Chrome".
    public var sourceName: String
    /// Bundle identifier of the owning app (icon + command routing).
    public var sourceBundleID: String?
    public var kind: NowPlayingSourceKind
    public var playback: PlaybackState
    /// Seconds; nil when unknown (live streams, browser tabs).
    public var duration: Double?
    /// Seconds into the track at `sampledAt`.
    public var elapsed: Double?
    /// Monotonic time (system uptime) at which `elapsed` was read.
    public var sampledAt: TimeInterval
    /// Playback speed multiplier (`1.0` when normal or unknown).
    public var rate: Double
    /// Remote artwork (Spotify album art, YouTube thumbnail).
    public var artworkURL: String?

    public init(
        title: String, artist: String = "", album: String = "", sourceName: String,
        sourceBundleID: String? = nil, kind: NowPlayingSourceKind, playback: PlaybackState,
        duration: Double? = nil, elapsed: Double? = nil, sampledAt: TimeInterval = 0,
        rate: Double = 1, artworkURL: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.sourceName = sourceName
        self.sourceBundleID = sourceBundleID
        self.kind = kind
        self.playback = playback
        self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.elapsed = elapsed.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.sampledAt = sampledAt.isFinite ? sampledAt : 0
        self.rate = rate.isFinite && rate > 0 ? rate : 1
        self.artworkURL = artworkURL
    }

    /// Identity of the track (changes -> the UI animates a track change).
    public var trackKey: String { "\(sourceBundleID ?? sourceName)|\(title)|\(artist)" }

    /// Source identity used for "stickiness" between polls.
    public var sourceKey: String { "\(kind.rawValue)|\(sourceBundleID ?? sourceName)" }

    public var isPlaying: Bool { playback == .playing }

    /// Elapsed time extrapolated to `now` while playing at `rate`, clamped to the duration.
    public func elapsed(at now: TimeInterval) -> Double? {
        guard let elapsed else { return nil }
        var value = elapsed
        let speed = rate.isFinite && rate > 0 ? rate : 1
        if playback == .playing, now.isFinite, now > sampledAt {
            value += (now - sampledAt) * speed
        }
        if let duration { value = min(value, duration) }
        return max(value, 0)
    }

    /// Whether `other` says exactly the same thing, with only the clock
    /// re-read: every field equal, and the two positions agreeing at `now`
    /// within `tolerance` seconds. The Now Playing reader's state is
    /// re-stamped on every poll, so without this each poll looked like news.
    public func sameApartFromClock(_ other: NowPlayingInfo?, now: TimeInterval, tolerance: Double = 0.05) -> Bool {
        guard let other, title == other.title, artist == other.artist, album == other.album,
            sourceName == other.sourceName, sourceBundleID == other.sourceBundleID, kind == other.kind,
            playback == other.playback, rate == other.rate, duration == other.duration,
            artworkURL == other.artworkURL
        else { return false }
        switch (elapsed(at: now), other.elapsed(at: now)) {
        case (nil, nil): return true
        case (let mine?, let theirs?): return abs(mine - theirs) <= tolerance
        default: return false
        }
    }

    /// Fraction `[0, 1]` of the track played at `now`, nil if unknown.
    public func progress(at now: TimeInterval) -> Double? {
        guard let duration, let elapsed = elapsed(at: now) else { return nil }
        return min(max(elapsed / duration, 0), 1)
    }

    /// "m:ss", or "h:mm:ss" from one hour.
    public static func formatTime(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(Int(seconds.rounded(.down)), 0) : 0
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Scriptable players (Spotify, Music)

/// Parses replies of Cove's AppleScript queries. Fields are separated
/// by U+001F: `state | title | artist | album | duration | position [| artworkURL]`.
public enum PlayerScriptParser {
    public static let fieldSeparator: Character = "\u{1F}"

    public enum DurationUnit: Sendable {
        case seconds
        case milliseconds
    }

    public static func parse(
        reply: String, sourceName: String, bundleID: String,
        durationUnit: DurationUnit, now: TimeInterval
    ) -> NowPlayingInfo? {
        let fields = reply.split(separator: fieldSeparator, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let state = fields.first?.lowercased() else { return nil }
        let playback: PlaybackState
        switch state {
        case "playing": playback = .playing
        case "paused": playback = .paused
        default: return nil  // stopped, error, empty
        }
        guard fields.count >= 2 else { return nil }
        let title = cleanField(fields[1])
        guard !title.isEmpty else { return nil }
        let artist = fields.count > 2 ? cleanField(fields[2]) : ""
        let album = fields.count > 3 ? cleanField(fields[3]) : ""
        var duration = fields.count > 4 ? parseNumber(fields[4]) : nil
        if durationUnit == .milliseconds, let value = duration { duration = value / 1000 }
        let position = fields.count > 5 ? parseNumber(fields[5]) : nil
        let artwork = fields.count > 6 ? cleanField(fields[6]) : ""
        return NowPlayingInfo(
            title: title, artist: artist, album: album, sourceName: sourceName,
            sourceBundleID: bundleID, kind: .app, playback: playback,
            duration: duration, elapsed: position, sampledAt: now,
            artworkURL: artwork.hasPrefix("https://") ? artwork : nil)
    }

    /// Locale-tolerant number parsing ("213.5", "213,5", "213000").
    public static func parseNumber(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "missing value" else { return nil }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func cleanField(_ value: String) -> String {
        value == "missing value" ? "" : value
    }
}

// MARK: - Browser tabs

/// Recognises media sites in browser tab titles/URLs.
public enum BrowserMediaParser {
    public static let itemSeparator: Character = "\u{1E}"
    public static let sectionSeparator: Character = "\u{1D}"

    public enum Site: String, CaseIterable, Sendable {
        case youTube, youTubeMusic, spotify, soundCloud, appleMusic, twitch, vimeo, bandcamp, deezer, tidal

        public var displayName: String {
            switch self {
            case .youTube: return "YouTube"
            case .youTubeMusic: return "YouTube Music"
            case .spotify: return "Spotify Web"
            case .soundCloud: return "SoundCloud"
            case .appleMusic: return "Apple Music Web"
            case .twitch: return "Twitch"
            case .vimeo: return "Vimeo"
            case .bandcamp: return "Bandcamp"
            case .deezer: return "Deezer"
            case .tidal: return "TIDAL"
            }
        }
    }

    /// Which media site `url` belongs to (only pages that actually play media).
    public static func site(for url: String) -> Site? {
        guard let components = URLComponents(string: url),
            let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let rawHost = components.host?.lowercased()
        else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        let path = components.path
        switch host {
        case "music.youtube.com":
            return path.hasPrefix("/watch") ? .youTubeMusic : nil
        case "youtube.com", "m.youtube.com":
            return (path.hasPrefix("/watch") || path.hasPrefix("/shorts/") || path.hasPrefix("/live/")) ? .youTube : nil
        case "youtu.be":
            return path.count > 1 ? .youTube : nil
        case "open.spotify.com": return .spotify
        case "soundcloud.com", "m.soundcloud.com": return path.count > 1 ? .soundCloud : nil
        case "music.apple.com": return .appleMusic
        case "twitch.tv", "m.twitch.tv":
            let parts = path.split(separator: "/")
            guard let first = parts.first else { return nil }
            let reserved: Set<String> = ["directory", "search", "settings", "downloads", "p", "jobs", "turbo"]
            return reserved.contains(first.lowercased()) ? nil : .twitch
        case "vimeo.com", "player.vimeo.com":
            return path.split(separator: "/").contains { $0.allSatisfy(\.isNumber) } ? .vimeo : nil
        case "deezer.com": return .deezer
        case "listen.tidal.com", "tidal.com": return .tidal
        default:
            if host.hasSuffix(".bandcamp.com"), path.hasPrefix("/track") || path.hasPrefix("/album") {
                return .bandcamp
            }
            return nil
        }
    }

    /// YouTube video ID from watch / shorts / live / youtu.be URLs.
    public static func youTubeVideoID(from url: String) -> String? {
        guard let components = URLComponents(string: url), let host = components.host?.lowercased() else { return nil }
        var candidate: String?
        if host.hasSuffix("youtu.be") {
            candidate = components.path.split(separator: "/").first.map(String.init)
        } else if host.hasSuffix("youtube.com") {
            let parts = components.path.split(separator: "/").map(String.init)
            if components.path.hasPrefix("/watch") {
                candidate = components.queryItems?.first { $0.name == "v" }?.value
            } else if parts.count >= 2, parts[0] == "shorts" || parts[0] == "live" || parts[0] == "embed" {
                candidate = parts[1]
            }
        }
        guard let id = candidate, (6...20).contains(id.count),
            id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return id
    }

    /// Strips notification counters ("(3) "), play glyphs and noise suffixes.
    public static func cleanTitle(_ raw: String) -> String {
        var title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for glyph in ["▶︎ ", "▶ ", "► ", "🔊 ", "🔈 "] where title.hasPrefix(glyph) {
            title.removeFirst(glyph.count)
        }
        if title.hasPrefix("("), let close = title.firstIndex(of: ")") {
            let inner = title[title.index(after: title.startIndex)..<close]
            if !inner.isEmpty, inner.allSatisfy({ $0.isNumber || $0 == "+" }) {
                title = String(title[title.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes "(Official Video)"-style decorations from a song title.
    public static func stripDecorations(_ title: String) -> String {
        var result = title
        let noise = [
            "official music video", "official video", "official audio", "official lyric video",
            "lyric video", "lyrics", "audio", "visualizer", "official visualizer", "hd", "4k", "mv", "m/v",
        ]
        var changed = true
        while changed {
            changed = false
            let trimmed = result.trimmingCharacters(in: .whitespaces)
            for (open, close) in [("(", ")"), ("[", "]")] where trimmed.hasSuffix(close) {
                guard let start = trimmed.range(of: open, options: .backwards)?.lowerBound else { continue }
                let inner = trimmed[trimmed.index(after: start)..<trimmed.index(before: trimmed.endIndex)]
                if noise.contains(inner.lowercased().trimmingCharacters(in: .whitespaces)) {
                    result = String(trimmed[..<start]).trimmingCharacters(in: .whitespaces)
                    changed = true
                }
            }
        }
        return result.isEmpty ? title : result
    }

    private static func dropSuffix(_ text: String, _ suffixes: [String]) -> String? {
        for suffix in suffixes where text.hasSuffix(suffix) {
            return String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func split(_ text: String, on separator: String) -> (String, String)? {
        guard let range = text.range(of: separator) else { return nil }
        let left = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let right = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !left.isEmpty, !right.isEmpty else { return nil }
        return (left, right)
    }

    /// Title/artist for one tab, or nil if it is not a media page.
    public static func parse(
        url: String, title rawTitle: String, browserName: String,
        browserBundleID: String, now: TimeInterval
    ) -> NowPlayingInfo? {
        guard let site = site(for: url) else { return nil }
        let cleaned = cleanTitle(rawTitle)
        var title = ""
        var artist = ""
        var artworkURL: String?
        switch site {
        case .youTube:
            guard let body = dropSuffix(cleaned, [" - YouTube"]), !body.isEmpty else { return nil }
            if let (left, right) = split(body, on: " - ") {
                artist = left
                title = stripDecorations(right)
            } else {
                title = stripDecorations(body)
            }
            if let id = youTubeVideoID(from: url) {
                artworkURL = "https://i.ytimg.com/vi/\(id)/mqdefault.jpg"
            }
        case .youTubeMusic:
            let body = dropSuffix(cleaned, [" - YouTube Music"]) ?? cleaned
            guard body != "YouTube Music", !body.isEmpty else { return nil }
            if let (left, right) = split(body, on: " • ") {
                title = left
                artist = right
            } else if let (left, right) = split(body, on: " - ") {
                artist = left
                title = right
            } else {
                title = body
            }
            if let id = youTubeVideoID(from: url) {
                artworkURL = "https://i.ytimg.com/vi/\(id)/mqdefault.jpg"
            }
        case .spotify:
            // "Song - Artist" while playing; "Spotify - Web Player" otherwise.
            guard let (left, right) = split(cleaned, on: " • ") else { return nil }
            title = left
            artist = right
        case .soundCloud:
            var body =
                dropSuffix(cleaned, [" | Listen online for free on SoundCloud", " | Free Listening on SoundCloud"])
                ?? cleaned
            if body.hasPrefix("Stream ") { body.removeFirst("Stream ".count) }
            guard body != "SoundCloud", !body.isEmpty else { return nil }
            if let range = body.range(of: " by ", options: .backwards) {
                title = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                artist = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                title = body
            }
        case .appleMusic:
            let body = (dropSuffix(cleaned, [" - Apple Music", " on Apple Music"]) ?? cleaned)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{200E} "))
            guard body != "Apple Music", !body.isEmpty else { return nil }
            if let range = body.range(of: " by ", options: .backwards) {
                title = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                artist = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                title = body
            }
        case .twitch:
            guard let body = dropSuffix(cleaned, [" - Twitch"]), !body.isEmpty else { return nil }
            title = body
            artist = "Live on Twitch"
        case .vimeo:
            guard let body = dropSuffix(cleaned, [" on Vimeo"]), !body.isEmpty else { return nil }
            title = body
        case .bandcamp:
            if let (left, right) = split(cleaned, on: " | ") {
                title = left
                artist = right
            } else {
                title = cleaned
            }
        case .deezer:
            let body = dropSuffix(cleaned, [" - Deezer", " | Deezer"]) ?? cleaned
            guard body != "Deezer", !body.isEmpty else { return nil }
            if let (left, right) = split(body, on: " - ") {
                title = left
                artist = right
            } else {
                title = body
            }
        case .tidal:
            let body = dropSuffix(cleaned, [" on TIDAL", " - TIDAL"]) ?? cleaned
            guard body != "TIDAL", !body.isEmpty else { return nil }
            if let range = body.range(of: " by ", options: .backwards) {
                title = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                artist = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                title = body
            }
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return NowPlayingInfo(
            title: title, artist: artist.isEmpty ? site.displayName : artist,
            sourceName: "\(site.displayName) · \(browserName)",
            sourceBundleID: browserBundleID, kind: .browser, playback: .unknown,
            sampledAt: now, artworkURL: artworkURL)
    }

    /// Parses Cove's browser tab-list script reply:
    /// `urls | titles | frontTabURL`, list items separated by U+001E. Media
    /// tabs are returned with the front window's active tab first.
    public static func parseTabList(
        reply: String, browserName: String, browserBundleID: String,
        now: TimeInterval, limit: Int = 3
    ) -> [NowPlayingInfo] {
        let sections = reply.split(separator: sectionSeparator, omittingEmptySubsequences: false).map(String.init)
        guard sections.count >= 2 else { return [] }
        let urls = sections[0].split(separator: itemSeparator, omittingEmptySubsequences: false).map(String.init)
        let titles = sections[1].split(separator: itemSeparator, omittingEmptySubsequences: false).map(String.init)
        let front = sections.count > 2 ? sections[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        var frontMatch: NowPlayingInfo?
        var others: [NowPlayingInfo] = []
        for index in 0..<min(urls.count, titles.count) {
            let url = urls[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard
                let info = parse(
                    url: url, title: titles[index], browserName: browserName,
                    browserBundleID: browserBundleID, now: now)
            else { continue }
            if frontMatch == nil, !front.isEmpty, url == front {
                frontMatch = info
            } else if !others.contains(info) {
                others.append(info)
            }
        }
        var result: [NowPlayingInfo] = []
        if let frontMatch { result.append(frontMatch) }
        result.append(contentsOf: others)
        return Array(result.prefix(max(limit, 0)))
    }
}

// MARK: - Choosing one source

/// Picks the single "Now Playing" item from all candidates.
///
/// Order: (1) a source that *knows* it is playing (system session, Spotify,
/// Music), sticking with the previous source on ties; (2) while system audio
/// is audible, a browser media tab (front tab first); (3) a paused player;
/// (4) any remaining media tab, shown as paused.
public enum NowPlayingArbiter {
    /// `preferredBundleID`: the app the sound is actually coming from
    /// (`AudioSourcePolicy`'s leader). Its entry wins over other playing
    /// ones, so the island shows what you hear: the music, not the paused
    /// video in another tab, and not the call underneath the music.
    public static func choose(
        _ candidates: [NowPlayingInfo], previous: NowPlayingInfo?, audioActive: Bool,
        preferredBundleID: String? = nil
    ) -> NowPlayingInfo? {
        guard !candidates.isEmpty else { return nil }
        func preferPrevious(_ pool: [NowPlayingInfo]) -> [NowPlayingInfo].Element? {
            guard !pool.isEmpty else { return nil }
            let picked: NowPlayingInfo?
            // The same track first: a browser's tabs all share one source,
            // and focusing another media tab mustn't swap the one shown.
            if let previous, let same = bestVersion(matchingTrackKey: previous.trackKey, in: pool) {
                picked = same
            } else if let previous, let same = pool.first(where: { $0.sourceKey == previous.sourceKey }) {
                picked = same
            } else {
                picked = pool.min { rank($0) < rank($1) }
            }
            guard let picked else { return nil }
            return preferExactPlayer(over: picked, in: pool)
        }
        if let preferredBundleID, !preferredBundleID.isEmpty {
            let matching = candidates.filter {
                $0.sourceBundleID.map(AudioSourceCatalog.canonicalBundleID) == preferredBundleID
            }
            if let playing = preferPrevious(matching.filter { $0.playback == .playing }) { return playing }
            // A tab has no play state of its own: the sound says it plays.
            if audioActive, var tab = preferPrevious(matching.filter { $0.kind == .browser }) {
                tab.playback = .playing
                return tab
            }
        }
        let known = candidates.filter { $0.kind != .browser }
        if let playing = preferPrevious(known.filter { $0.playback == .playing }) { return playing }
        let browser = candidates.filter { $0.kind == .browser }
        if audioActive, var tab = preferPrevious(browser) {
            tab.playback = .playing
            return tab
        }
        if let paused = preferPrevious(known.filter { $0.playback == .paused }) { return paused }
        if var tab = preferPrevious(browser) {
            tab.playback = .paused
            return tab
        }
        return nil
    }

    private static func rank(_ info: NowPlayingInfo) -> Int {
        switch info.kind {
        case .system: return 0
        case .app: return 1
        case .browser: return 2
        }
    }

    private static func bestVersion(matchingTrackKey key: String, in pool: [NowPlayingInfo]) -> NowPlayingInfo? {
        let matches = pool.filter { $0.trackKey == key }
        return matches.first { $0.kind == .app && $0.elapsed != nil } ?? matches.first
    }

    /// When both the coarse system Now Playing session and a direct `.app`
    /// provider (Spotify, Music) report the same source/track, prefer `.app`
    /// because its AppleScript `player position` avoids whole-second / stale
    /// MediaRemote lag. Unrelated `.system` sessions still outrank `.app`.
    private static func preferExactPlayer(over candidate: NowPlayingInfo, in pool: [NowPlayingInfo]) -> NowPlayingInfo {
        guard candidate.kind == .system else { return candidate }
        return pool.first { other in
            guard other.kind == .app, other.elapsed != nil else { return false }
            if let bundle = candidate.sourceBundleID, !bundle.isEmpty,
                let otherBundle = other.sourceBundleID, bundle == otherBundle
            {
                return true
            }
            return !candidate.title.isEmpty
                && other.title == candidate.title
                && other.artist == candidate.artist
        } ?? candidate
    }
}

/// How often the expanded pill re-reads "what's playing".
///
/// Scriptable players (Spotify, Music) announce every track / play-state
/// change with a distributed notification, which triggers an immediate
/// refresh - so polling them only has to correct drift (5 s; progress is
/// extrapolated locally from elapsed time and playback rate). Browser tabs
/// and the system session have no such signal and keep the 1.5 s cadence.
public enum NowPlayingRefresh {
    public static let standardInterval: TimeInterval = 1.5
    public static let notifyingPlayerInterval: TimeInterval = 5
    public static let relaxedInterval: TimeInterval = 4
    public static let relaxedLyricsInterval: TimeInterval = 2

    /// Distributed notifications posted by the scriptable players.
    public static let playerNotificationNames = [
        "com.spotify.client.PlaybackStateChanged",
        "com.apple.Music.playerInfo",
    ]

    public static func interval(for info: NowPlayingInfo?, playerNotificationsEnabled: Bool) -> TimeInterval {
        guard playerNotificationsEnabled, let info, info.kind == .app else { return standardInterval }
        return notifyingPlayerInterval
    }

    /// Effective polling interval considering whether the island is closed
    /// (`relaxed`) and whether closed-capsule lyrics are visibly rendered.
    public static func pollInterval(
        for info: NowPlayingInfo?, playerNotificationsEnabled: Bool,
        relaxed: Bool, closedLyricsVisible: Bool
    ) -> TimeInterval {
        let activeInterval = interval(for: info, playerNotificationsEnabled: playerNotificationsEnabled)
        guard relaxed else { return activeInterval }
        if closedLyricsVisible {
            return relaxedLyricsInterval
        }
        return max(activeInterval, relaxedInterval)
    }
}

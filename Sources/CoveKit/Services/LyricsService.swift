import CoveCore
import Foundation

/// Finds lyrics for the current track.
///
/// Order: LRCLIB's synced lyrics (exact match, then search), then Music's
/// own plain lyrics when Music is the source, then LRCLIB's plain lyrics.
/// Plain lyrics are spread over the track (`Lyrics.estimated`), so they
/// still scroll roughly in time.
///
/// LRCLIB (lrclib.net) is free and needs no key. Following its rules: an
/// identifying User-Agent, one request at a time, and after a 429 / 503 no
/// requests until `Retry-After` (plus jitter) has passed. Only the title,
/// artist, album and length are sent. Results (including "none") are kept
/// in a small cache, so replaying a track costs nothing.
@MainActor
final class LyricsService {
    /// New lyrics for the current track, or nil.
    var onChange: ((Lyrics?) -> Void)?
    /// Music's plain lyrics (provided by `NowPlayingService`).
    var musicAppLyrics: (@MainActor () async -> String?)?

    private(set) var current: Lyrics?
    private var currentKey: String?
    private var cache = LyricsCache(capacity: 32)
    private var task: Task<Void, Never>?
    /// No LRCLIB requests before this (system uptime), after a 429 / 503.
    private var blockedUntil: TimeInterval = 0
    /// The current track's lookup couldn't reach LRCLIB (offline, timed
    /// out, rate limited): ask again after this, on a later update.
    private var retryAt: TimeInterval?
    private var retries = 0
    /// When the current track was last looked up (system uptime).
    private var lastAttempt: TimeInterval = -.infinity
    private var wasPlaying = false
    /// Asking again on request (a lyrics mode picked, the island opened)
    /// waits at least this long after the last try.
    private static let askAgainAfter: TimeInterval = 15

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpAdditionalHeaders = ["User-Agent": LyricsService.userAgent, "Accept": "application/json"]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    nonisolated static var userAgent: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        return "Cove/\(version) (macOS menu-bar music island)"
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Call on every Now Playing change. Looks up a new track (after a short
    /// pause, so skipping through tracks doesn't fire a request each).
    func update(for info: NowPlayingInfo?, enabled: Bool) {
        guard enabled, let info, !info.title.trimmingCharacters(in: .whitespaces).isEmpty else {
            reset()
            return
        }
        let key = LyricsQuery.key(title: info.title, artist: info.artist, duration: info.duration)
        let resumed = info.isPlaying && !wasPlaying
        wasPlaying = info.isPlaying
        if let currentKey,
            key == currentKey
                || LyricsQuery.keepsLookup(
                    current: currentKey, incoming: key, showing: current != nil, asking: task != nil)
        {
            // Same song (maybe with a slightly different length from another
            // source): keep what's shown and any lookup on its way.
            if task == nil, let retryAt, now >= max(retryAt, blockedUntil) {
                lookUp(info, key: currentKey, delay: 0)
            } else if resumed {
                // "Wait for the next play" after the timed retries ran out.
                refreshIfMissing(for: info)
            }
            return
        }
        currentKey = key
        task?.cancel()
        task = nil
        retryAt = nil
        retries = 0
        if let cached = cache.value(for: key) {
            publish(Self.lyrics(in: cached))
            return
        }
        publish(nil)
        // A short pause so skipping through tracks doesn't fire a request
        // each; none when the track is already well under way (Cove just
        // started, or lyrics were switched on), as that's no skip.
        let underWay = (info.elapsed(at: now) ?? 0) > 2
        lookUp(info, key: key, delay: underWay ? 0 : Self.skipPause)
    }

    /// Wait after a track change before asking LRCLIB.
    static let skipPause: Double = 0.2

    /// Looks the current track up again if it has no lyrics and nothing
    /// is on its way: for when someone picks a lyrics mode or opens the
    /// island, and after a pause. Also forgets a "none" from earlier, which
    /// may have come from a bad moment (the length still loading).
    func refreshIfMissing(for info: NowPlayingInfo?) {
        guard let info, let currentKey, current == nil, task == nil, now >= blockedUntil,
            now - lastAttempt >= Self.askAgainAfter
        else { return }
        let key = LyricsQuery.key(title: info.title, artist: info.artist, duration: info.duration)
        guard key == currentKey || LyricsQuery.sameSong(key, currentKey) else { return }
        // Nothing is shown, so nothing is lost by moving to the newer key
        // (it may know the length the old one didn't).
        cache.remove(currentKey)
        cache.remove(key)
        self.currentKey = key
        retries = 0
        lookUp(info, key: key, delay: 0)
    }

    private func lookUp(_ info: NowPlayingInfo, key: String, delay: Double) {
        retryAt = nil
        lastAttempt = now
        task = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            let outcome = await self.lookUp(info)
            guard !Task.isCancelled, self.currentKey == key else { return }
            if let outcome {
                self.cache.store(outcome, for: key)
                self.publish(Self.lyrics(in: outcome))
            } else if self.retries < 4 {
                // 10 s, 20 s, 40 s, 80 s, then wait for the next play.
                self.retryAt = self.now + 10 * Double(1 << self.retries)
                self.retries += 1
            }
            self.task = nil
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        currentKey = nil
        retryAt = nil
        retries = 0
        lastAttempt = -.infinity
        wasPlaying = false
        publish(nil)
    }

    private func publish(_ lyrics: Lyrics?) {
        guard lyrics != current else { return }
        current = lyrics
        onChange?(lyrics)
    }

    private static func lyrics(in outcome: LyricsQuery.Outcome) -> Lyrics? {
        if case .lyrics(let lyrics) = outcome { return lyrics }
        return nil
    }

    // MARK: Lookup

    /// nil = couldn't ask (offline, rate limited): not cached, so the next
    /// play tries again.
    private func lookUp(_ info: NowPlayingInfo) async -> LyricsQuery.Outcome? {
        var fallback: LyricsQuery.Outcome = .notFound
        var reachedServer = false
        var searchFailed = false

        if let url = LyricsQuery.getURL(
            title: info.title, artist: info.artist, album: info.album, duration: info.duration)
        {
            switch await fetch(url) {
            case .ok(let data):
                reachedServer = true
                if let record = LyricsQuery.decodeRecord(data) {
                    let outcome = LyricsQuery.outcome(for: record, duration: info.duration)
                    if case .lyrics(let lyrics) = outcome, lyrics.timing == .synced { return outcome }
                    if outcome == .instrumental { return outcome }
                    fallback = outcome
                }
            case .notFound:
                reachedServer = true
            case .unavailable, .rateLimited:
                break
            }
        }
        if Task.isCancelled { return nil }

        // No exact match: the search is looser about album and length.
        if fallback == .notFound, reachedServer, let url = LyricsQuery.searchURL(title: info.title, artist: info.artist)
        {
            try? await Task.sleep(for: .milliseconds(300))  // LRCLIB asks for a gap between requests
            if Task.isCancelled { return nil }
            switch await fetch(url) {
            case .ok(let data):
                if let record = LyricsQuery.bestMatch(in: data, duration: info.duration, album: info.album) {
                    let outcome = LyricsQuery.outcome(for: record, duration: info.duration)
                    if case .lyrics(let lyrics) = outcome, lyrics.timing == .synced { return outcome }
                    if outcome != .notFound { fallback = outcome }
                }
            case .notFound:
                break
            case .unavailable, .rateLimited:
                searchFailed = true
            }
        }
        if Task.isCancelled { return nil }

        // Music's own lyrics: exact text, no timing.
        if fallback == .notFound || fallback == .instrumental,
            let plain = await musicAppLyrics?(),
            let lyrics = Lyrics.estimated(plain: plain, duration: info.duration ?? 0, source: "Music")
        {
            return .lyrics(lyrics)
        }
        return LyricsQuery.settle(fallback: fallback, reachedServer: reachedServer, searchFailed: searchFailed)
    }

    private enum FetchResult: Sendable {
        case ok(Data)
        case notFound
        /// 429 / 503, with the Retry-After header.
        case rateLimited(retryAfter: String?)
        case unavailable
    }

    private func fetch(_ url: URL) async -> FetchResult {
        guard now >= blockedUntil else { return .unavailable }
        let result = await Self.request(url, session: session)
        if case .rateLimited(let retryAfter) = result {
            blockedUntil = now + LyricsQuery.retryDelay(retryAfter: retryAfter, jitter: Double.random(in: 0...1))
            return .unavailable
        }
        return result
    }

    /// The HTTP part, off the main actor; only Sendable values come back.
    nonisolated private static func request(_ url: URL, session: URLSession) async -> FetchResult {
        guard let (data, response) = try? await session.data(from: url),
            let http = response as? HTTPURLResponse
        else { return .unavailable }
        switch http.statusCode {
        case 200:
            let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            guard type.contains("json"), data.count < 2_000_000 else { return .unavailable }
            return .ok(data)
        case 404:
            return .notFound
        case 429, 503:
            return .rateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        default:
            return .unavailable
        }
    }
}

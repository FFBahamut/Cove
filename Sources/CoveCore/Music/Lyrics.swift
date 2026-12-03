import Foundation

/// One line of lyrics and when it starts (seconds into the track).
public struct LyricLine: Sendable, Equatable {
    public let time: Double
    /// Empty for an instrumental break.
    public let text: String
    /// A translation or romanisation sung at the same time ("" for none).
    /// LRC files carry these as a second line with the same stamp.
    public let sub: String

    public init(time: Double, text: String, sub: String = "") {
        self.time = time
        self.text = text
        self.sub = sub
    }

    public var isBreak: Bool { text.isEmpty }
}

/// Lyrics for one track, ready to follow playback.
public struct Lyrics: Sendable, Equatable {
    public enum Timing: String, Sendable, Equatable {
        /// Real per-line timestamps (LRC).
        case synced
        /// Plain lyrics spread evenly over the track. Close, not exact.
        case estimated
    }

    public let lines: [LyricLine]
    public let timing: Timing
    /// Where they came from ("LRCLIB", "Music").
    public let source: String

    public init(lines: [LyricLine], timing: Timing, source: String) {
        // Sorted by time; a stable sort keeps lines that share a stamp in
        // file order, so they can be paired up.
        let sorted = lines.enumerated()
            .sorted { $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time }
            .map(\.element)
        self.lines = Self.pairedUp(sorted)
        self.timing = timing
        self.source = source
    }

    /// Lines that share a stamp become one: the first with words is the
    /// line, the rest its sub-line (translated files repeat each stamp with
    /// the translation). Before this, the last of them won and the original
    /// words were never shown. A break sharing a stamp with words is dropped.
    static func pairedUp(_ sorted: [LyricLine]) -> [LyricLine] {
        var result: [LyricLine] = []
        result.reserveCapacity(sorted.count)
        var start = 0
        while start < sorted.count {
            var end = start + 1
            while end < sorted.count, abs(sorted[end].time - sorted[start].time) < 0.005 { end += 1 }
            if end - start == 1 {
                result.append(sorted[start])
            } else {
                let group = sorted[start..<end]
                let texts = group.map(\.text).filter { !$0.isEmpty }
                let subs = group.map(\.sub).filter { !$0.isEmpty }
                if let main = texts.first {
                    let sub = (texts.dropFirst() + subs).filter { $0 != main }
                    result.append(LyricLine(time: sorted[start].time, text: main, sub: sub.joined(separator: " / ")))
                } else {
                    result.append(LyricLine(time: sorted[start].time, text: ""))
                }
            }
            start = end
        }
        return result
    }

    public var isEmpty: Bool { !lines.contains { !$0.isBreak } }

    /// Lines are shown this much early, so the eye arrives with the voice.
    public static let lead: Double = 0.25

    /// Index of the line being sung at `position` (nil before the first).
    public func index(at position: Double) -> Int? {
        guard position.isFinite, !lines.isEmpty else { return nil }
        let target = position + Self.lead
        var low = 0
        var high = lines.count - 1
        var found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= target {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return found
    }

    /// The current line's text ("" in a break or before the first line).
    public func text(at position: Double) -> String {
        index(at: position).map { lines[$0].text } ?? ""
    }

    /// The next line with words after `index` (for the dim preview line).
    public func nextText(after index: Int?) -> String {
        let start = (index ?? -1) + 1
        guard start < lines.count else { return "" }
        return lines[start...].first { !$0.isBreak }?.text ?? ""
    }

    /// Everything the lyric view needs at `position`: the line, how far it
    /// has been sung, and whether the band is between lines.
    ///
    /// A gap of `interludeMinimum` or more with no words (the intro, a
    /// break line, the outro after the last break) is an interlude, shown as
    /// dots that fill up until the voice comes back. Shorter breaks keep the
    /// last sung line on screen, fully lit, so the text doesn't blink.
    public func moment(at position: Double, duration: Double?) -> LyricMoment {
        guard position.isFinite, !lines.isEmpty else { return .silent }
        let target = position + Self.lead
        let end = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let index = index(at: position)
        let next = nextWordIndex(after: index)

        if let index, !lines[index].isBreak {
            let start = lines[index].time
            // The line is sung until the next stamp, capped (a stamp far
            // away usually means a missing break line).
            var stop = index + 1 < lines.count ? lines[index + 1].time : (end ?? start + Self.longestLine)
            stop = min(stop, start + Self.longestLine)
            return LyricMoment(
                index: index, text: lines[index].text, nextText: next.map { lines[$0].text } ?? "",
                progress: Self.fraction(target, from: start, to: stop), interlude: nil,
                sub: lines[index].sub)
        }

        // A break, or before the first line.
        if timing == .estimated {
            // Spread-out plain lyrics only guess when the voice starts and
            // stops, so dots would claim a pause that may not be there (the
            // guessed intro is up to 15 s): show the last line sung, or
            // the first one, waiting, instead.
            if let shown = previousWordIndex(before: index.map { $0 + 1 } ?? 0) ?? next {
                let waiting = shown == next && index == nil
                return LyricMoment(
                    index: shown, text: lines[shown].text,
                    nextText: nextWordIndex(after: shown).map { lines[$0].text } ?? "",
                    progress: waiting ? 0 : 1, interlude: nil, sub: lines[shown].sub)
            }
        }
        let gapStart = index.map { lines[$0].time } ?? 0
        let gapEnd = next.map { lines[$0].time } ?? end ?? gapStart
        let previous = previousWordIndex(before: index.map { $0 + 1 } ?? 0)
        // An outro of unknown length counts as long.
        let span = next == nil && end == nil ? Double.infinity : gapEnd - gapStart
        if span < Self.interludeMinimum, let previous {
            return LyricMoment(
                index: previous, text: lines[previous].text, nextText: next.map { lines[$0].text } ?? "",
                progress: 1, interlude: nil, sub: lines[previous].sub)
        }
        return LyricMoment(
            index: index, text: "", nextText: next.map { lines[$0].text } ?? "",
            progress: 0, interlude: gapEnd > gapStart ? Self.fraction(target, from: gapStart, to: gapEnd) : 1)
    }

    /// Breaks shorter than this keep the previous line up.
    public static let interludeMinimum: Double = 3
    /// No line is swept for longer than this.
    public static let longestLine: Double = 10

    private func nextWordIndex(after index: Int?) -> Int? {
        let start = (index ?? -1) + 1
        guard start < lines.count else { return nil }
        return lines[start...].firstIndex { !$0.isBreak }
    }

    private func previousWordIndex(before end: Int) -> Int? {
        guard end > 0 else { return nil }
        return lines[..<min(end, lines.count)].lastIndex { !$0.isBreak }
    }

    private static func fraction(_ value: Double, from start: Double, to stop: Double) -> Double {
        guard stop > start else { return 1 }
        return min(max((value - start) / (stop - start), 0), 1)
    }

    /// Plain lyrics spread over the track: no stamps, so each line gets a
    /// share of the time between a short intro and outro, weighted by its
    /// length (long lines take longer to sing). Blank lines become short
    /// breaks. nil for empty text or an unknown / silly duration.
    public static func estimated(plain: String, duration: Double, source: String) -> Lyrics? {
        guard duration.isFinite, duration >= 20 else { return nil }
        let raw = plain.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // Collapse runs of blank lines and trim them from both ends.
        var texts: [String] = []
        for line in raw {
            if line.isEmpty && (texts.last?.isEmpty ?? true) { continue }
            texts.append(line)
        }
        while texts.last?.isEmpty == true { texts.removeLast() }
        guard texts.contains(where: { !$0.isEmpty }) else { return nil }

        let intro = min(duration * 0.08, 15)
        let outro = min(duration * 0.06, 12)
        let span = max(duration - intro - outro, duration * 0.5)
        let weights = texts.map { $0.isEmpty ? 2.0 : 4.0 + Double(min($0.count, 80)) / 8 }
        let total = weights.reduce(0, +)
        var time = intro
        var lines: [LyricLine] = []
        lines.reserveCapacity(texts.count)
        for (text, weight) in zip(texts, weights) {
            lines.append(LyricLine(time: time, text: text))
            time += span * weight / total
        }
        return Lyrics(lines: lines, timing: .estimated, source: source)
    }
}

/// Where playback is within the lyrics (see `Lyrics.moment`).
public struct LyricMoment: Sendable, Equatable {
    /// Index of the line shown, nil before the first line.
    public let index: Int?
    /// The line being sung; "" during an interlude.
    public let text: String
    /// The next line with words ("" after the last).
    public let nextText: String
    /// How much of `text` has been sung, `[0, 1]` (drives the sweep).
    public let progress: Double
    /// During an interlude, how far through it, `[0, 1]`; nil while singing.
    public let interlude: Double?
    /// The sung line's translation or romanisation ("" for none).
    public let sub: String

    public init(index: Int?, text: String, nextText: String, progress: Double, interlude: Double?, sub: String = "") {
        self.index = index
        self.text = text
        self.nextText = nextText
        self.progress = progress
        self.interlude = interlude
        self.sub = sub
    }

    public static let silent = LyricMoment(index: nil, text: "", nextText: "", progress: 0, interlude: nil)

    /// Changes when the shown line changes (drives the slide transition).
    public var lineID: Int { interlude == nil ? (index ?? -1) : -2 - (index ?? -1) }
}

/// The lyric line riding the beat, Spicetify-style: a small lift and swell
/// on each kick and a glow in the accent colour. Gentler than the island's
/// own pulse; text that jumps around is hard to read.
public enum LyricPulse {
    public static func scale(drive: Float, strength: Float, motion: Float) -> Double {
        1 + min(Double(amount(drive, strength, motion)) * 0.035, 0.05)
    }

    /// Points the line rises on a kick.
    public static func lift(drive: Float, strength: Float, motion: Float) -> Double {
        min(Double(amount(drive, strength, motion)) * 1.6, 2.5)
    }

    /// Opacity of the glow behind the words.
    public static func glow(drive: Float, strength: Float, motion: Float) -> Double {
        min(0.15 + Double(amount(drive, strength, motion)) * 0.6, 0.85) * (strength > 0.01 ? 1 : 0)
    }

    /// Interlude dot `slot` (0, 1, 2): how lit it is as the gap fills, and
    /// a slow breath so a long outro still looks alive without a beat.
    public static func dot(_ slot: Int, progress: Double, breath: Double) -> (opacity: Double, scale: Double) {
        let share = min(max(progress * 3 - Double(slot), 0), 1)
        let breathe = 0.5 + 0.5 * sin(breath * 2 * .pi / 2.4 - Double(slot) * 0.7)
        return (0.25 + 0.75 * share, 0.8 + 0.2 * share + 0.08 * breathe)
    }

    /// Gradient stops for the karaoke sweep: lit up to `lit`, fading out by
    /// `unlit`. Both in [0, 1] and ordered; 0 shows nothing lit, 1 all of it.
    public static func sweep(progress: Double, softness: Double = 0.14) -> (lit: Double, unlit: Double) {
        let p = progress.isFinite ? min(max(progress, 0), 1) : 0
        let soft = min(max(softness, 0), 1)
        let lit = p * (1 + soft) - soft
        return (min(max(lit, 0), 1), min(max(lit + soft, 0), 1))
    }

    private static func amount(_ drive: Float, _ strength: Float, _ motion: Float) -> Float {
        func clamp(_ v: Float, _ upper: Float) -> Float { v.isFinite ? min(max(v, 0), upper) : 0 }
        return clamp(drive, 1) * clamp(strength, 2) * clamp(motion, 1)
    }
}

/// LRC files: `[mm:ss.xx] words`. Handles several stamps on one line,
/// `[mm:ss]`, `[mm:ss.x]`, `[mm:ss.xxx]` and `[mm:ss:xx]`, an `[offset:±ms]`
/// tag, metadata tags (`[ar:...]`, which are skipped) and enhanced-LRC word
/// stamps (`<mm:ss.xx>`, which are removed).
public enum LRCParser {
    public static func parse(_ text: String) -> [LyricLine] {
        var offset: Double = 0
        var lines: [LyricLine] = []
        // `isNewline`: "\r\n" is one Character, so comparing with "\n" misses it.
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var rest = Substring(rawLine).drop { $0 == " " || $0 == "\t" || $0 == "\u{FEFF}" }
            var stamps: [Double] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let seconds = timestamp(tag) {
                    stamps.append(seconds)
                } else if let value = offsetTag(tag) {
                    offset = value
                }
                rest = rest[rest.index(after: close)...]
            }
            guard !stamps.isEmpty else { continue }
            let words = removeWordStamps(String(rest)).trimmingCharacters(in: .whitespaces)
            for stamp in stamps {
                lines.append(LyricLine(time: stamp, text: words))
            }
        }
        // A positive offset means the lyrics come earlier.
        let shift = offset / 1000
        return
            lines
            .map { LyricLine(time: max($0.time - shift, 0), text: $0.text) }
            .enumerated()
            .sorted { $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time }
            .map(\.element)
    }

    /// `mm:ss`, `mm:ss.f…` or `mm:ss:ff` -> seconds; nil for anything else
    /// (metadata tags such as `ar:Artist`).
    static func timestamp(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
            let minutes = Int(parts[0]), minutes >= 0, minutes < 1000
        else { return nil }
        let secondsText: Substring
        var fraction: Double = 0
        if parts.count == 3 {
            secondsText = parts[1]
            guard let hundredths = Int(parts[2]), hundredths >= 0, parts[2].count <= 3 else { return nil }
            fraction = Double(hundredths) / pow(10, Double(parts[2].count))
        } else {
            let pieces = parts[1].split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count <= 2 else { return nil }
            secondsText = pieces[0]
            if pieces.count == 2 {
                guard !pieces[1].isEmpty, pieces[1].count <= 3, let value = Int(pieces[1]) else { return nil }
                fraction = Double(value) / pow(10, Double(pieces[1].count))
            }
        }
        guard secondsText.count == 2, let seconds = Int(secondsText), seconds >= 0, seconds < 60 else { return nil }
        return Double(minutes * 60 + seconds) + fraction
    }

    static func offsetTag(_ tag: Substring) -> Double? {
        guard tag.lowercased().hasPrefix("offset:") else { return nil }
        let value = tag.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)
        guard let number = Double(value), number.isFinite else { return nil }
        return number
    }

    static func removeWordStamps(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "<", let close = text[index...].firstIndex(of: ">"),
                timestamp(text[text.index(after: index)..<close]) != nil
            {
                index = text.index(after: close)
                continue
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result.replacingOccurrences(of: "  ", with: " ")
    }
}

/// What to ask LRCLIB for, and how to read the answer.
public enum LyricsQuery {
    public static let host = "lrclib.net"

    /// Title without the parts that never match a lyrics record:
    /// "Song (Remastered 2011)", "Song - 2019 Remaster", "Song [Live]".
    public static func cleanTitle(_ title: String) -> String {
        var text = title
        for (open, close) in [("(", ")"), ("[", "]")] {
            while let start = text.range(of: open, options: .backwards),
                let end = text.range(of: close, range: start.upperBound..<text.endIndex)
            {
                let inner = text[start.upperBound..<end.lowerBound].lowercased()
                let noise = [
                    "remaster", "live", "version", "edit", "mono", "stereo", "deluxe", "official",
                    "video", "audio", "lyric", "explicit", "clean", "bonus", "mix",
                ]
                guard noise.contains(where: { inner.contains($0) }) else { break }
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        if let dash = text.range(of: " - ", options: .backwards) {
            let tail = text[dash.upperBound...].lowercased()
            if ["remaster", "live", "version", "edit", "mono", "mix"].contains(where: { tail.contains($0) }) {
                text = String(text[..<dash.lowerBound])
            }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Main artist: "A feat. B", "A & B", "A, B" -> "A" (LRCLIB lists the
    /// first artist in most records).
    public static func mainArtist(_ artist: String) -> String {
        var text = artist
        for separator in [" feat. ", " feat ", " ft. ", " featuring ", ", ", " & ", " x ", " · "] {
            if let range = text.range(of: separator, options: .caseInsensitive) {
                text = String(text[..<range.lowerBound])
            }
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// `GET /api/get` for one track. nil without a title or artist.
    public static func getURL(title: String, artist: String, album: String, duration: Double?) -> URL? {
        let track = cleanTitle(title)
        let who = mainArtist(artist)
        guard !track.isEmpty, !who.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/api/get"
        var items = [URLQueryItem(name: "track_name", value: track), URLQueryItem(name: "artist_name", value: who)]
        let albumName = album.trimmingCharacters(in: .whitespaces)
        if !albumName.isEmpty { items.append(URLQueryItem(name: "album_name", value: albumName)) }
        if let duration, duration.isFinite, duration >= 1, duration <= 3600 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components.queryItems = items
        return components.url
    }

    /// `GET /api/search` fallback (title and artist only).
    public static func searchURL(title: String, artist: String) -> URL? {
        let track = cleanTitle(title)
        guard !track.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/api/search"
        var items = [URLQueryItem(name: "track_name", value: track)]
        let who = mainArtist(artist)
        if !who.isEmpty { items.append(URLQueryItem(name: "artist_name", value: who)) }
        components.queryItems = items
        return components.url
    }

    /// One LRCLIB record (only the fields Cove reads).
    public struct Record: Decodable, Sendable, Equatable {
        public var trackName: String?
        public var artistName: String?
        public var albumName: String?
        public var duration: Double?
        public var instrumental: Bool?
        public var plainLyrics: String?
        public var syncedLyrics: String?

        public init(
            trackName: String? = nil, artistName: String? = nil, albumName: String? = nil,
            duration: Double? = nil, instrumental: Bool? = nil,
            plainLyrics: String? = nil, syncedLyrics: String? = nil
        ) {
            self.trackName = trackName
            self.artistName = artistName
            self.albumName = albumName
            self.duration = duration
            self.instrumental = instrumental
            self.plainLyrics = plainLyrics
            self.syncedLyrics = syncedLyrics
        }
    }

    /// What a lookup found.
    public enum Outcome: Sendable, Equatable {
        case lyrics(Lyrics)
        /// The track has no words.
        case instrumental
        case notFound
    }

    /// Synced lyrics if the record has them, else plain lyrics spread over
    /// the track, else instrumental / not found.
    public static func outcome(for record: Record, duration: Double?) -> Outcome {
        if record.instrumental == true { return .instrumental }
        if let synced = record.syncedLyrics {
            let lyrics = Lyrics(lines: LRCParser.parse(synced), timing: .synced, source: "LRCLIB")
            if !lyrics.isEmpty { return .lyrics(lyrics) }
        }
        if let plain = record.plainLyrics,
            let lyrics = Lyrics.estimated(plain: plain, duration: duration ?? record.duration ?? 0, source: "LRCLIB")
        {
            return .lyrics(lyrics)
        }
        return .notFound
    }

    public static func decodeRecord(_ data: Data) -> Record? {
        try? JSONDecoder().decode(Record.self, from: data)
    }

    /// Best search hit: synced first, then matching album (when known and
    /// within the length tolerance), then the closest length (within 4 s when
    /// both lengths are known).
    public static func bestMatch(in data: Data, duration: Double?, album: String? = nil) -> Record? {
        guard let records = try? JSONDecoder().decode([Record].self, from: data) else { return nil }
        let usable = records.filter { record in
            guard let duration, duration > 0, let length = record.duration else { return true }
            return abs(length - duration) <= 4
        }
        let targetAlbum = normalizedAlbum(album)
        return usable.min { a, b in
            let aSynced = a.syncedLyrics?.isEmpty == false
            let bSynced = b.syncedLyrics?.isEmpty == false
            if aSynced != bSynced { return aSynced }
            if !targetAlbum.isEmpty {
                let aAlbum = albumScore(record: a.albumName, target: targetAlbum)
                let bAlbum = albumScore(record: b.albumName, target: targetAlbum)
                if aAlbum != bAlbum { return aAlbum > bAlbum }
            }
            guard let duration else { return false }
            return abs((a.duration ?? .infinity) - duration) < abs((b.duration ?? .infinity) - duration)
        }
    }

    private static func normalizedAlbum(_ raw: String?) -> String {
        guard let raw else { return "" }
        return cleanTitle(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func albumScore(record raw: String?, target: String) -> Int {
        let candidate = normalizedAlbum(raw)
        guard !candidate.isEmpty else { return 0 }
        if candidate == target { return 2 }
        if candidate.contains(target) || target.contains(candidate) { return 1 }
        return 0
    }

    /// Whether two cache keys name the same song: same title and artist,
    /// lengths within 3 s or one of them unknown. Players don't always
    /// agree on the length (one says 115, another 0 while it loads), and
    /// treating that as a new track blanked the lyrics and started over.
    public static func sameSong(_ a: String, _ b: String) -> Bool {
        guard let split = a.lastIndex(of: "|"), let otherSplit = b.lastIndex(of: "|"),
            a[..<split] == b[..<otherSplit]
        else { return false }
        let first = Int(a[a.index(after: split)...]) ?? 0
        let second = Int(b[b.index(after: otherSplit)...]) ?? 0
        return first == 0 || second == 0 || abs(first - second) <= 3
    }

    /// A report with `incoming` arrived while `current` is the track being
    /// shown or looked up: carry on with `current` (true), or start over
    /// with `incoming`? Carries on for the same song while its lyrics show,
    /// or while a lookup is out that's no worse than a new one would be (a
    /// lookup without the length gives way to one with it).
    public static func keepsLookup(current: String, incoming: String, showing: Bool, asking: Bool) -> Bool {
        guard current != incoming else { return true }
        guard sameSong(current, incoming) else { return false }
        if showing { return true }
        return asking && !(current.hasSuffix("|0") && !incoming.hasSuffix("|0"))
    }

    /// What a lookup comes to once every step has had its say. nil means
    /// "couldn't really ask": don't remember it, try again later.
    /// - fallback: the best answer so far (`.notFound` if none).
    /// - reachedServer: the exact lookup got an answer (a record or a 404).
    /// - searchFailed: the search after it didn't get through. A 404 from
    ///   the exact lookup alone doesn't mean there are no lyrics (the search
    ///   is looser), so that "not found" isn't final.
    public static func settle(fallback: Outcome, reachedServer: Bool, searchFailed: Bool) -> Outcome? {
        if fallback != .notFound { return fallback }
        return reachedServer && !searchFailed ? .notFound : nil
    }

    /// Cache key for a track (case- and decoration-insensitive).
    public static func key(title: String, artist: String, duration: Double?) -> String {
        let seconds = duration.map { $0.isFinite ? Int($0.rounded()) : 0 } ?? 0
        return "\(cleanTitle(title).lowercased())|\(mainArtist(artist).lowercased())|\(seconds)"
    }

    /// Seconds to wait after a 429 / 503: the server's `Retry-After` plus up
    /// to 30 % jitter, as LRCLIB asks; 60 s when the header is missing.
    public static func retryDelay(retryAfter header: String?, jitter: Double) -> Double {
        let base = header.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { max($0, 1) } ?? 60
        return min(base * (1 + min(max(jitter, 0), 1) * 0.3), 3600)
    }
}

/// Small least-recently-used cache of lookups (a value type: the owner
/// keeps it on one actor).
public struct LyricsCache: Sendable {
    public let capacity: Int
    private var entries: [String: LyricsQuery.Outcome] = [:]
    private var order: [String] = []

    public init(capacity: Int = 32) {
        self.capacity = max(capacity, 1)
    }

    public var count: Int { entries.count }

    public mutating func value(for key: String) -> LyricsQuery.Outcome? {
        guard let value = entries[key] else { return nil }
        touch(key)
        return value
    }

    public mutating func remove(_ key: String) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }

    public mutating func store(_ value: LyricsQuery.Outcome, for key: String) {
        entries[key] = value
        touch(key)
        while order.count > capacity {
            entries[order.removeFirst()] = nil
        }
    }

    private mutating func touch(_ key: String) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }
}

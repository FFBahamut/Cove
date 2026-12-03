import Foundation

// Settings › Lyrics. The scrolling sheet and word-by-word sweep follow
// LyricalWidget's Split mode (github.com/9headache/LyricalWidget).

/// How the open island lays the lyrics out.
public enum LyricLayout: String, Sendable, CaseIterable {
    /// The sung line with the next one under it.
    case lineAndNext
    /// A sheet that scrolls: the lines before and after stay in view,
    /// fainter and smaller the further they are from the sung one.
    case scrolling

    public init(persisted: String?) {
        self = persisted.flatMap(LyricLayout.init(rawValue:)) ?? .lineAndNext
    }

    public var displayName: String {
        switch self {
        case .lineAndNext: return "Line + Next"
        case .scrolling: return "Scrolling"
        }
    }

    public var symbolName: String {
        switch self {
        case .lineAndNext: return "text.alignleft"
        case .scrolling: return "scroll"
        }
    }
}

/// Where lyric lines sit in the open island.
public enum LyricAlignment: String, Sendable, CaseIterable {
    /// Left in the immersive layout, centred in the classic one.
    case automatic
    case left
    case centre

    public init(persisted: String?) {
        self = persisted.flatMap(LyricAlignment.init(rawValue:)) ?? .automatic
    }

    public var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .left: return "Left"
        case .centre: return "Centre"
        }
    }

    /// `.left` or `.centre`; automatic takes the layout's own choice.
    public func resolved(layoutDefault: LyricAlignment) -> LyricAlignment {
        guard self == .automatic else { return self }
        return layoutDefault == .automatic ? .left : layoutDefault
    }
}

/// Lyric text size in the open island.
public enum LyricTextSize: String, Sendable, CaseIterable {
    case smaller
    case standard
    case larger

    public init(persisted: String?) {
        self = persisted.flatMap(LyricTextSize.init(rawValue:)) ?? .standard
    }

    public var displayName: String {
        switch self {
        case .smaller: return "Smaller"
        case .standard: return "Standard"
        case .larger: return "Larger"
        }
    }

    /// Multiplies `PanelLyricsSize`'s sizes.
    public var factor: Double {
        switch self {
        case .smaller: return 0.86
        case .standard: return 1
        case .larger: return 1.1
        }
    }

    /// How far a long sung line may shrink. Larger text gives more back so
    /// a two-row line still fits the smallest lyric area.
    public var minimumScale: Double {
        self == .larger ? 0.72 : 0.8
    }
}

/// How a line lights up as it's sung.
public enum LyricSweep: String, Sendable, CaseIterable {
    /// One soft edge moving left to right through the line.
    case smooth
    /// Word by word: each word fills, rises a little and glows as it's
    /// sung, overlapping the next, then settles.
    case wordByWord

    public init(persisted: String?) {
        self = persisted.flatMap(LyricSweep.init(rawValue:)) ?? .smooth
    }

    public var displayName: String {
        switch self {
        case .smooth: return "Smooth"
        case .wordByWord: return "Word by Word"
        }
    }
}

/// The global "show lyrics earlier / later" choice, in seconds (positive:
/// earlier). Snapped to `step` within `range`.
public enum LyricsTiming {
    public static let step = 0.1
    public static let range: ClosedRange<Double> = -2...2

    public static func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        let snapped = (seconds / step).rounded() * step
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    /// "On time", "0.3 s earlier", "1.0 s later".
    public static func label(_ seconds: Double) -> String {
        let value = clamped(seconds)
        if abs(value) < step / 2 { return "On time" }
        return String(format: "%.1f s %@", abs(value), value > 0 ? "earlier" : "later")
    }
}

/// Per-song timing nudges, for lyrics that run a little ahead or behind on
/// one track. Keyed by title and artist; the oldest are forgotten past
/// `capacity`. A value type: the owner persists it.
public struct LyricsNudges: Sendable, Equatable {
    public static let step = 0.25
    public static let limit = 5.0
    public static let capacity = 200

    public private(set) var values: [String: Double]
    /// Keys, least recently changed first.
    public private(set) var order: [String]

    /// Restores saved nudges, dropping anything malformed.
    public init(values: [String: Double] = [:], order: [String] = []) {
        var kept: [String: Double] = [:]
        for (key, value) in values where !key.isEmpty && value.isFinite {
            let clamped = Self.clamped(value)
            if clamped != 0 { kept[key] = clamped }
        }
        var seen = Set<String>()
        var ordered = order.filter { kept[$0] != nil && seen.insert($0).inserted }
        // Keys missing from the saved order go first (oldest).
        let missing = kept.keys.filter { !seen.contains($0) }.sorted()
        ordered.insert(contentsOf: missing, at: 0)
        while ordered.count > Self.capacity {
            kept[ordered.removeFirst()] = nil
        }
        self.values = kept
        self.order = ordered
    }

    /// Legacy key for a track: cleaned title and main artist, lower-cased. nil
    /// without a title.
    public static func key(title: String, artist: String) -> String? {
        let cleanTitle = LyricsQuery.cleanTitle(title).lowercased()
        guard !cleanTitle.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return cleanTitle + "|" + LyricsQuery.mainArtist(artist).lowercased()
    }

    /// Version-aware key for a track: appends rounded duration (seconds) when
    /// known so a radio edit and album version can keep distinct nudges.
    public static func key(title: String, artist: String, duration: Double?) -> String? {
        guard let base = key(title: title, artist: artist) else { return nil }
        guard let duration, duration.isFinite, duration >= 1 else { return base }
        return "\(base)|\(Int(duration.rounded()))"
    }

    /// Extracts the legacy `title|artist` key from a duration-qualified key
    /// (`title|artist|seconds`), or nil if `key` is already un-durationed.
    public static func legacyKey(for key: String) -> String? {
        guard let split = key.lastIndex(of: "|") else { return nil }
        let prefix = key[..<split]
        let suffix = key[key.index(after: split)...]
        guard prefix.contains("|"), !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else { return nil }
        return String(prefix)
    }

    public func value(for key: String?, fallbackKey: String? = nil) -> Double {
        guard let key else { return 0 }
        if let exact = values[key] { return exact }
        if let fallback = fallbackKey ?? Self.legacyKey(for: key), fallback != key,
            let legacy = values[fallback]
        {
            return legacy
        }
        return 0
    }

    /// Moves the track's lyrics by `delta` seconds (positive: earlier) and
    /// returns the new nudge. If a legacy un-durationed entry existed, migrates it
    /// to the duration-qualified key so subsequent resets do not revert to it.
    @discardableResult
    public mutating func nudge(_ key: String, fallbackKey: String? = nil, by delta: Double) -> Double {
        guard !key.isEmpty, delta.isFinite else { return value(for: key, fallbackKey: fallbackKey) }
        let fallback = fallbackKey ?? Self.legacyKey(for: key)
        let updated = Self.clamped(value(for: key, fallbackKey: fallback) + delta)
        if let fallback, fallback != key {
            values[fallback] = nil
            order.removeAll { $0 == fallback }
        }
        order.removeAll { $0 == key }
        if updated == 0 {
            values[key] = nil
        } else {
            values[key] = updated
            order.append(key)
            while order.count > Self.capacity {
                values[order.removeFirst()] = nil
            }
        }
        return updated
    }

    public mutating func reset(_ key: String, fallbackKey: String? = nil) {
        values[key] = nil
        order.removeAll { $0 == key }
        let fallback = fallbackKey ?? Self.legacyKey(for: key)
        if let fallback, fallback != key {
            values[fallback] = nil
            order.removeAll { $0 == fallback }
        }
    }

    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let snapped = (value / 0.05).rounded() * 0.05
        let result = min(max(snapped, -limit), limit)
        return abs(result) < 0.025 ? 0 : result
    }
}

/// The word-by-word sweep: how far each word of a line has been sung, and
/// the rise-and-settle each word does on the way.
///
/// Without per-word stamps a word's turn is its share of the characters.
/// The sweep finishes a little before the line's end (singers rarely hold
/// the last word up to the next stamp), and each word's window runs into
/// the next one's so the wave rolls instead of stepping.
public enum WordWave {
    /// One word, and whether a space follows it.
    public struct Token: Sendable, Equatable {
        public let text: String
        public let spaceAfter: Bool

        public init(text: String, spaceAfter: Bool) {
            self.text = text
            self.spaceAfter = spaceAfter
        }
    }

    /// The share of the line the sweep takes.
    public static let sweepShare = 0.92
    /// How far each word's window runs into the next one (share of the line).
    /// At most 1 / sweepShare - 1, so the last word is full when the line ends.
    public static let overlap = 0.08

    /// Words of `text`. Spaced text splits at spaces; unspaced Chinese,
    /// Japanese or Korean splits per character so it can wrap and sweep.
    public static func tokens(in text: String) -> [Token] {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{3000}" }).map(String.init)
        if words.count == 1, let only = words.first, only.count > 1, only.unicodeScalars.contains(where: isCJK) {
            return only.map { Token(text: String($0), spaceAfter: false) }
        }
        return words.indices.map { Token(text: words[$0], spaceAfter: $0 < words.count - 1) }
    }

    /// Each word's progress, `[0, 1]`, for the line's `progress`.
    public static func progress(of tokens: [Token], lineProgress: Double) -> [Double] {
        guard !tokens.isEmpty else { return [] }
        let p = lineProgress.isFinite ? min(max(lineProgress, 0), 1) : 0
        if p >= 1 { return Array(repeating: 1, count: tokens.count) }
        let weights = tokens.map { Double(max($0.text.count, 1)) }
        let total = weights.reduce(0, +)
        let swept = p / sweepShare
        var start = 0.0
        var result: [Double] = []
        result.reserveCapacity(tokens.count)
        for weight in weights {
            let share = weight / total
            let value = (swept - start) / (share + overlap)
            result.append(min(max(value, 0), 1))
            start += share
        }
        return result
    }

    /// The rise and glow of a word: 0 before and after its turn, 1 halfway
    /// through.
    public static func crest(_ wordProgress: Double) -> Double {
        guard wordProgress.isFinite else { return 0 }
        return sin(min(max(wordProgress, 0), 1) * .pi)
    }

    /// Points a word rises at its crest, for a font size.
    public static func lift(fontSize: Double) -> Double {
        max(fontSize, 0) * 0.16
    }

    /// Rows a greedy wrap needs for words `widths` wide, each followed by
    /// its `gaps` entry when another word comes after it on the row.
    public static func rows(widths: [Double], gaps: [Double], maxWidth: Double) -> Int {
        guard !widths.isEmpty else { return 0 }
        var rows = 1
        var x = 0.0
        for index in widths.indices {
            let width = widths[index]
            if x > 0, x + width > maxWidth + 0.5 {
                rows += 1
                x = 0
            }
            x += width + (index < gaps.count ? gaps[index] : 0)
        }
        return rows
    }

    /// The largest scale, `minimumScale...1`, at which the words wrap into
    /// `maxRows` rows of `maxWidth` with no word wider than a row; nil when
    /// even `minimumScale` doesn't do it.
    public static func fitScale(
        widths: [Double], gaps: [Double], maxWidth: Double, maxRows: Int,
        minimumScale: Double
    ) -> Double? {
        guard maxWidth.isFinite, maxWidth > 0, maxRows > 0, !widths.isEmpty else { return nil }
        let floor = min(max(minimumScale.isFinite ? minimumScale : 1, 0.1), 1)
        func fits(_ scale: Double) -> Bool {
            let scaled = widths.map { $0 * scale }
            guard scaled.allSatisfy({ $0.isFinite && $0 <= maxWidth + 0.5 }) else { return false }
            return rows(widths: scaled, gaps: gaps.map { $0 * scale }, maxWidth: maxWidth) <= maxRows
        }
        if fits(1) { return 1 }
        guard fits(floor) else { return nil }
        var low = floor
        var high = 1.0
        for _ in 0..<12 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        return low
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return true
        default: return false
        }
    }
}

/// The scrolling sheet: every line laid out once, top to bottom, and the
/// sheet shifted so the sung line sits a little above the middle. Long
/// breaks get a row of dots; short ones don't (the last line stays lit,
/// as in `Lyrics.moment`).
public struct LyricSheet: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case words
        case pause
    }

    public struct Row: Sendable, Equatable {
        /// Index into `Lyrics.lines`; -1 for the intro.
        public let line: Int
        public let kind: Kind
        public let top: Double
        public let height: Double
        /// The row has a sub-line under its words.
        public let hasSub: Bool

        public var centre: Double { top + height / 2 }
    }

    public let rows: [Row]

    /// Where the sung line's centre sits, as a share of the height.
    public static let focusPoint = 0.42
    /// Rows drawn on each side of the sung one.
    public static let reach = 3

    public init(
        lyrics: Lyrics, rowHeight: Double, subHeight: Double, pauseHeight: Double, gap: Double,
        showsSubs: Bool
    ) {
        let lines = lyrics.lines
        var rows: [Row] = []
        var y = 0.0
        func add(_ line: Int, _ kind: Kind, _ height: Double, sub: Bool = false) {
            rows.append(Row(line: line, kind: kind, top: y, height: height, hasSub: sub))
            y += height + gap
        }
        let firstWords = lines.firstIndex { !$0.isBreak }
        if let firstWords, lines[firstWords].time > Lyrics.lead {
            add(-1, .pause, pauseHeight)
        }
        for index in lines.indices {
            let line = lines[index]
            if !line.isBreak {
                let sub = showsSubs && !line.sub.isEmpty
                add(index, .words, rowHeight + (sub ? subHeight : 0), sub: sub)
                continue
            }
            // One row of dots per run of breaks, only for a long gap after words.
            guard index > 0, !lines[index - 1].isBreak else { continue }
            let next = lines[(index + 1)...].first { !$0.isBreak }
            let span = next.map { $0.time - line.time } ?? .infinity
            if span >= Lyrics.interludeMinimum { add(index, .pause, pauseHeight) }
        }
        self.rows = rows
    }

    /// The row in focus at `moment`: the sung line's, or during an
    /// interlude the dots row it falls in. nil without rows.
    public func focus(for moment: LyricMoment) -> Int? {
        guard !rows.isEmpty else { return nil }
        let line = moment.index ?? -1
        if moment.interlude == nil, let exact = rows.firstIndex(where: { $0.line == line && $0.kind == .words }) {
            return exact
        }
        return rows.lastIndex { $0.line <= line } ?? 0
    }

    /// How far to move the sheet so row `focus` sits at the focus point of
    /// a `viewport` points tall area.
    public func shift(focus: Int, viewport: Double) -> Double {
        guard rows.indices.contains(focus) else { return 0 }
        return viewport * Self.focusPoint - rows[focus].centre
    }

    /// Rows worth drawing around `focus`.
    public func window(around focus: Int) -> Range<Int> {
        guard !rows.isEmpty else { return 0..<0 }
        let centre = min(max(focus, 0), rows.count - 1)
        return max(centre - Self.reach, 0)..<min(centre + Self.reach + 1, rows.count)
    }

    /// Opacity and scale of a row `distance` rows from the sung one.
    public static func style(distance: Int) -> (opacity: Double, scale: Double) {
        switch abs(distance) {
        case 0: return (1, 1)
        case 1: return (0.42, 0.88)
        case 2: return (0.2, 0.82)
        default: return (0.1, 0.78)
        }
    }

    /// When the sung line changes, rows further from it start moving a
    /// little later, so the sheet settles in a ripple.
    public static func delay(distance: Int) -> Double {
        0.06 * Double(min(abs(distance), 4))
    }

    /// A move of more than this many rows is a seek: snap, don't glide.
    public static let jumpRows = 2

    public static func isJump(from previous: Int?, to focus: Int) -> Bool {
        guard let previous else { return true }
        return abs(focus - previous) > jumpRows
    }
}

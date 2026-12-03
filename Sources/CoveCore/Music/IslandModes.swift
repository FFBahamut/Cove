import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// What the closed capsule shows while music plays.
public enum CapsuleContent: String, Sendable, CaseIterable {
    case albumVisualizer
    case visualizer
    case lyrics
    case albumLyrics

    public init(persisted: String?) {
        self = persisted.flatMap(CapsuleContent.init(rawValue:)) ?? .albumVisualizer
    }

    public var displayName: String {
        switch self {
        case .albumVisualizer: return "Album + Visualizer"
        case .visualizer: return "Visualizer"
        case .lyrics: return "Lyrics"
        case .albumLyrics: return "Album + Lyrics"
        }
    }

    public var symbolName: String {
        switch self {
        case .albumVisualizer: return "square.and.line.vertical.and.square"
        case .visualizer: return "waveform"
        case .lyrics: return "quote.bubble"
        case .albumLyrics: return "text.below.photo"
        }
    }

    public var showsArtwork: Bool { self == .albumVisualizer || self == .albumLyrics }
    public var showsLyrics: Bool { self == .lyrics || self == .albumLyrics }

    /// What can actually be shown: lyrics need a lying-down floating
    /// capsule (there's no room for a line of text upright or in the notch
    /// wings) and lyrics for this track; otherwise the matching visualizer
    /// mode is used.
    public func resolved(floating: Bool, vertical: Bool, hasLyrics: Bool) -> CapsuleContent {
        guard showsLyrics else { return self }
        if floating && !vertical && hasLyrics { return self }
        return self == .albumLyrics ? .albumVisualizer : .visualizer
    }

    /// Playing-capsule length for this content (lyrics need more room).
    public var activityLength: CGFloat {
        showsLyrics ? CapsuleLyricsFit.baseLength : NotchMetrics.floatingActivityWidth
    }

    /// Length for the current lyric line `lineWidth` points wide (nil: no
    /// line measured yet, or between lines): longer lines stretch the
    /// capsule so the whole line shows.
    public func activityLength(lineWidth: CGFloat?) -> CGFloat {
        guard showsLyrics else { return activityLength }
        guard let lineWidth else { return CapsuleLyricsFit.baseLength }
        return CapsuleLyricsFit.length(forTextWidth: lineWidth, showsArtwork: showsArtwork)
    }
}

/// What the open island shows beside (Immersive) or under (Classic) the
/// player.
public enum PanelContent: String, Sendable, CaseIterable {
    /// The visualizer with the lyrics laid over it.
    case lyricsVisualizer
    /// Lyrics alone, larger.
    case lyrics
    /// The visualizer alone.
    case visualizer

    public init(persisted: String?) {
        self = persisted.flatMap(PanelContent.init(rawValue:)) ?? .lyricsVisualizer
    }

    public var displayName: String {
        switch self {
        case .lyricsVisualizer: return "Lyrics + Visualizer"
        case .lyrics: return "Lyrics"
        case .visualizer: return "Visualizer"
        }
    }

    public var symbolName: String {
        switch self {
        case .lyricsVisualizer: return "text.quote"
        case .lyrics: return "quote.bubble"
        case .visualizer: return "waveform"
        }
    }

    public var showsLyrics: Bool { self != .visualizer }

    /// What can be shown: without lyrics for the track (or with Lyrics
    /// turned off) both lyric choices fall back to the visualizer, so the
    /// panel is never empty.
    public func resolved(hasLyrics: Bool) -> PanelContent {
        hasLyrics ? self : .visualizer
    }
}

/// Hides the idle island after a delay the user picks (or never).
public struct IdleHideTimer: Sendable, Equatable {
    /// Menu / Settings choices, in seconds (nil = never).
    public static let choices: [TimeInterval?] = [nil, 3, 5, 10, 30, 60, 300]
    /// Out of the box the idle island fades after 5 seconds.
    public static let defaultDelay: TimeInterval = 5

    public private(set) var delay: TimeInterval?
    public private(set) var isHidden = false
    private var idleSince: TimeInterval?

    public init(delay: TimeInterval? = nil) {
        self.delay = Self.sanitized(delay)
    }

    /// 0 / negative / non-finite = never.
    public static func sanitized(_ delay: TimeInterval?) -> TimeInterval? {
        guard let delay, delay.isFinite, delay > 0 else { return nil }
        return min(delay, 3600)
    }

    /// Stored as seconds, 0 meaning never.
    public init(persisted seconds: Double) {
        self.init(delay: seconds)
    }

    public var persistedValue: Double { delay ?? 0 }

    public static func label(for delay: TimeInterval?) -> String {
        guard let delay = sanitized(delay) else { return "Never" }
        if delay < 60 {
            let seconds = Int(delay.rounded())
            return seconds == 1 ? "1 second" : "\(seconds) seconds"
        }
        let minutes = Int((delay / 60).rounded())
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    public mutating func setDelay(_ newDelay: TimeInterval?, idle: Bool, now: TimeInterval) {
        delay = Self.sanitized(newDelay)
        update(idle: idle, now: now)
    }

    /// Feeds the current idle state; returns whether the island is hidden.
    /// Anything not idle shows it again at once and restarts the wait.
    @discardableResult
    public mutating func update(idle: Bool, now: TimeInterval) -> Bool {
        guard let delay, idle, now.isFinite else {
            idleSince = nil
            isHidden = false
            return false
        }
        let since = idleSince ?? now
        idleSince = since
        isHidden = now - since >= delay
        return isHidden
    }

    /// When the island will hide (for a one-shot timer).
    public var deadline: TimeInterval? {
        guard let delay, let idleSince, !isHidden else { return nil }
        return idleSince + delay
    }
}

/// The island "breathing" with the music: a small scale and glow from the
/// beat envelope and the level.
public enum BeatPulse {
    /// Strength choices (Off / Subtle / Normal / Strong).
    public static let strengths: [Float] = [0, 0.5, 1, 1.6]

    public static func label(for strength: Float) -> String {
        switch strength {
        case ..<0.01: return "Off"
        case ..<0.75: return "Subtle"
        case ..<1.3: return "Normal"
        default: return "Strong"
        }
    }

    /// Drive in [0, 1]: mostly the kick envelope, a little loudness.
    public static func drive(beat: Float, level: Float) -> Float {
        let b = beat.isFinite ? min(max(beat, 0), 1) : 0
        let l = level.isFinite ? min(max(level * 6, 0), 1) : 0
        return min(0.75 * b + 0.25 * l * l, 1)
    }

    /// Scale of the island for a drive. Capped so the capsule never grows
    /// more than about 7 % (it would start hitting the menu bar).
    public static func scale(drive: Float, strength: Float, motion: Float) -> CGFloat {
        let amount = clamp(drive) * clamp(strength, upper: 2) * clamp(motion)
        return 1 + min(CGFloat(amount) * 0.045, 0.07)
    }

    /// Scale of the album cover in the open island. It has room around it,
    /// so it swings further than the capsule: up to 9 %, about 5 % on an
    /// ordinary kick at Normal.
    public static func coverScale(drive: Float, strength: Float, motion: Float) -> CGFloat {
        let amount = clamp(drive) * clamp(strength, upper: 2) * clamp(motion)
        return 1 + min(CGFloat(amount) * 0.075, 0.09)
    }

    /// Opacity of the glow ring around the island.
    public static func glow(drive: Float, strength: Float, motion: Float) -> Double {
        let amount = clamp(drive) * clamp(strength, upper: 2) * clamp(motion)
        return min(Double(amount) * 0.55, 0.8)
    }

    private static func clamp(_ value: Float, upper: Float = 1) -> Float {
        value.isFinite ? min(max(value, 0), upper) : 0
    }
}

/// How big the open island is. Large is the default for new installs;
/// settings saved by an older version keep Standard (see `CoveSettings`).
public enum OpenIslandSize: String, Sendable, CaseIterable {
    /// The size every version before this one used.
    case standard
    /// Wider and taller: bigger artwork, lyrics and visualizer.
    case large

    /// What a new install starts with.
    public static let newInstallDefault: OpenIslandSize = .large

    /// A stored choice; nil or unknown values give `fallback`.
    public init(persisted: String?, fallback: OpenIslandSize = .newInstallDefault) {
        self = persisted.flatMap(OpenIslandSize.init(rawValue:)) ?? fallback
    }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .large: return "Large"
        }
    }
}

/// How the open panel lays out the player.
public enum PanelLayout: String, Sendable, CaseIterable {
    /// Big artwork down the left side over a blurred, full-bleed copy of it.
    case immersive
    /// Player row across the top, wide visualizer below.
    case classic

    public init(persisted: String?) {
        self = persisted.flatMap(PanelLayout.init(rawValue:)) ?? .immersive
    }

    public var displayName: String {
        switch self {
        case .immersive: return "Immersive"
        case .classic: return "Classic"
        }
    }
}

import Foundation

/// Controls that appear while the pointer is on the artwork (play / pause,
/// the volume bar, the immersive progress bar) and must stay put while the
/// pointer travels to them. Pointing at the artwork shows them; after that
/// the controls' own frames keep them up too, and leaving everything gives
/// a short grace before they go, enough to cross the gap between the cover
/// and a bar. Pointing at a control first never shows them.
public struct HoverReveal: Sendable, Equatable {
    /// Seconds the controls wait after the pointer leaves them all.
    public static let grace: Double = 0.45

    public private(set) var isShown = false
    /// When the pointer left the artwork and controls (nil: still on them).
    private var leftAt: Double?

    public init() {}

    /// Updates from the pointer and returns whether the controls show.
    @discardableResult
    public mutating func update(onArtwork: Bool, onControls: Bool, now: Double) -> Bool {
        if onArtwork || (isShown && onControls) {
            isShown = true
            leftAt = nil
        } else if isShown {
            let left = leftAt ?? now
            leftAt = left
            if now - left >= Self.grace || !now.isFinite {
                isShown = false
                leftAt = nil
            }
        }
        return isShown
    }

    /// When to look again (the grace runs out) without the pointer moving.
    public var deadline: Double? {
        guard isShown, let leftAt else { return nil }
        return leftAt + Self.grace
    }

    /// The island closed or the controls went away: hide at once.
    public mutating func reset() {
        isShown = false
        leftAt = nil
    }
}

/// How the open island shares its lyric area between lyrics and the
/// visualizer when it shows both. Before 2.3.5 the bars were dimmed to 40 %
/// and the lyrics sat on a 55 % black band, which together hid the bars
/// almost completely. Now the bars stay bright, the band is a light veil,
/// and the words carry their own dark outline and halo, so both read.
public enum PanelBlend {
    /// Visualizer opacity under lyrics (alone it's 1).
    public static let visualizerUnderLyrics: Double = 0.78
    /// Darkest point of the veil behind the lyrics.
    public static let veil: Double = 0.2
    /// The tight dark outline around each glyph.
    public static let outlineOpacity: Double = 0.85
    public static let outlineRadius: Double = 1.2
    /// The softer halo around the words, relative to the font size.
    public static let haloOpacity: Double = 0.6
    public static let haloRadiusPerPoint: Double = 0.22

    /// How much of the visualizer still shows through where the lyrics
    /// sit: its opacity times what the veil lets through.
    public static var visibleBehindLyrics: Double {
        visualizerUnderLyrics * (1 - veil)
    }
}

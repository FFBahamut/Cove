import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Lyric colours taken from the album: the sung part of a line is swept in
/// the cover's two most vivid colours, lifted towards white until it reads
/// on the dark island; the unsung part and the next line are fainter
/// versions of the same tint, and the beat glow is the cover's strongest
/// colour. Without artwork it falls back to the visualizer theme.
public struct LyricTint: Equatable, Sendable {
    /// Start of the sung gradient (left end of the sweep).
    public let sung: RGBAColor
    /// End of the sung gradient.
    public let sungEnd: RGBAColor
    /// Not yet sung (translucent).
    public let unsung: RGBAColor
    /// The dimmed next line (translucent).
    public let upcoming: RGBAColor
    /// The glow on the beat.
    public let glow: RGBAColor

    /// Sung text is at least this light (relative luminance, 0...1).
    public static let minimumLuminance = 0.72

    public init(sung: RGBAColor, sungEnd: RGBAColor, unsung: RGBAColor, upcoming: RGBAColor, glow: RGBAColor) {
        self.sung = sung
        self.sungEnd = sungEnd
        self.unsung = unsung
        self.upcoming = upcoming
        self.glow = glow
    }

    /// Tint for `palette` (album colours, or the theme's).
    public init(palette: VisualizerPalette) {
        let samples = palette.resampled(count: 9)
        // The two most colourful samples, kept apart along the gradient so a
        // two-colour cover gives two colours rather than one twice.
        let ranked = samples.indices.sorted { Self.saturation(samples[$0]) > Self.saturation(samples[$1]) }
        let first = ranked[0]
        let second = ranked.dropFirst().first { abs($0 - first) >= 3 } ?? ranked[min(1, ranked.count - 1)]
        let vivid = samples[first]
        let start = Self.lifted(vivid)
        let end = Self.lifted(samples[second])
        let soft = start.mixed(with: RGBAColor(1, 1, 1), fraction: 0.35)
        self.init(
            sung: start,
            sungEnd: end,
            unsung: RGBAColor(soft.red, soft.green, soft.blue, 0.4),
            upcoming: RGBAColor(soft.red, soft.green, soft.blue, 0.46),
            glow: RGBAColor(vivid.red, vivid.green, vivid.blue)
        )
    }

    /// For lyrics laid over the visualizer, which is drawn in the same
    /// album colours: the sung sweep moves most of the way to white (the
    /// hue stays), and the unsung part and the next line are more opaque,
    /// so the words stand apart from the bars instead of blending into them.
    public var overVisualizer: LyricTint {
        let white = RGBAColor(1, 1, 1)
        let start = sung.mixed(with: white, fraction: Self.overVisualizerLift)
        let end = sungEnd.mixed(with: white, fraction: Self.overVisualizerLift)
        let soft = start.mixed(with: white, fraction: 0.4)
        return LyricTint(
            sung: RGBAColor(start.red, start.green, start.blue),
            sungEnd: RGBAColor(end.red, end.green, end.blue),
            unsung: RGBAColor(soft.red, soft.green, soft.blue, 0.62),
            upcoming: RGBAColor(soft.red, soft.green, soft.blue, 0.66),
            glow: glow)
    }

    static let overVisualizerLift = 0.55

    /// White lyrics, for "Colour from the artwork" switched off.
    public static let plain = LyricTint(
        sung: RGBAColor(1, 1, 1), sungEnd: RGBAColor(0.93, 0.95, 1),
        unsung: RGBAColor(1, 1, 1, 0.4), upcoming: RGBAColor(1, 1, 1, 0.46),
        glow: RGBAColor(0.85, 0.9, 1))

    /// Relative luminance (Rec. 709 weights on the sRGB values; plenty for
    /// "is it light enough on near-black").
    public static func luminance(_ color: RGBAColor) -> Double {
        0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
    }

    static func saturation(_ color: RGBAColor) -> Double {
        max(color.red, color.green, color.blue) - min(color.red, color.green, color.blue)
    }

    /// Mixed towards white just enough to reach `minimumLuminance`
    /// (luminance is linear in the mix, so it's one step). Opaque.
    static func lifted(_ color: RGBAColor) -> RGBAColor {
        let opaque = RGBAColor(color.red, color.green, color.blue)
        let current = luminance(opaque)
        guard current < minimumLuminance else { return opaque }
        let fraction = (minimumLuminance - current) / max(1 - current, 1e-9)
        return opaque.mixed(with: RGBAColor(1, 1, 1), fraction: fraction + 0.001)
    }
}

/// How long the lying-down capsule gets for the current lyric line: the
/// usual length for ordinary lines (short ones sit centred in it), longer
/// for a line that wouldn't fit, up to a limit.
public enum CapsuleLyricsFit {
    /// Length for lyrics when the line fits (same as before lines could grow it).
    public static let baseLength: CGFloat = 320
    /// Longest the capsule grows for one line.
    public static let maximumLength: CGFloat = NotchMetrics.floatingMaxActivityLength

    /// Space in the capsule that isn't text: the round ends, the artwork and
    /// its gap when shown, and a little slack for the beat lift and glow.
    public static func chrome(showsArtwork: Bool) -> CGFloat {
        (showsArtwork ? 6 + 20 + 10 : 12) + 12 + 4 + 10
    }

    /// Capsule length for a line `textWidth` points wide (at full size).
    /// Non-finite or negative widths count as an empty line.
    public static func length(forTextWidth textWidth: CGFloat, showsArtwork: Bool) -> CGFloat {
        let width = textWidth.isFinite ? max(textWidth, 0) : 0
        let wanted = (width + chrome(showsArtwork: showsArtwork)).rounded(.up)
        return min(max(wanted, baseLength), maximumLength)
    }

    /// Whether a line of `textWidth` fits the longest capsule at full size
    /// (longer ones are drawn slightly smaller).
    public static func fits(textWidth: CGFloat, showsArtwork: Bool) -> Bool {
        textWidth + chrome(showsArtwork: showsArtwork) <= maximumLength
    }
}

/// Text sizes for the open island's lyrics. Its lyric area is about 68 pt
/// tall in the classic layout (more in the immersive one); the sizes are as
/// large as fits there: a sung line that wraps to two lines, plus the next
/// line under it, without clipping.
public enum PanelLyricsSize {
    /// Over the visualizer (Lyrics + Visualizer).
    public static let overVisualizer: CGFloat = 17
    /// Lyrics alone, which have the area to themselves.
    public static let alone: CGFloat = 20
    /// The next line, relative to the sung one.
    public static let nextLineScale: CGFloat = 0.82
    /// How far a sung line may shrink when it doesn't fit.
    public static let minimumScale: CGFloat = 0.8
    /// The lyric area in the classic layout, the smaller of the two.
    public static let smallestArea: CGFloat = 68

    /// The classic lyric area in a player `bodyHeight` points tall: the
    /// extra height of a bigger island all goes to it.
    public static func smallestArea(bodyHeight: CGFloat) -> CGFloat {
        smallestArea + max(bodyHeight - referencePlayer.height, 0)
    }
    /// Vertical padding plus the gap between the two rows.
    static let chrome: CGFloat = 2 * 2 + 3
    /// A line's height for its font size (rounded system font).
    static let lineHeight: CGFloat = 1.2

    public static func fontSize(alone: Bool, size: LyricTextSize = .standard) -> CGFloat {
        (alone ? Self.alone : overVisualizer) * CGFloat(size.factor)
    }

    // Scaling with the island. The sizes above are for the standard island's
    // player (440 x 160 pt floating; attached is wider but just as tall), so
    // that island gets exactly them; a bigger player gets proportionally
    // bigger text, held between the limits below.

    /// The player (width, body height) the base sizes are for.
    public static let referencePlayer = CGSize(width: 440, height: 160)
    /// Least and most the island may scale the base sizes.
    public static let islandScaleRange: ClosedRange<CGFloat> = 0.85...1.3
    /// Smallest and largest lyric font, after the user's size choice.
    public static let fontRange: ClosedRange<CGFloat> = 12...28

    /// How much a player of `player` points scales the text: the smaller of
    /// its width and height ratios to `referencePlayer` (text must fit both
    /// ways), clamped to `islandScaleRange`. Non-finite or empty sizes: 1.
    public static func islandScale(player: CGSize) -> CGFloat {
        guard player.width.isFinite, player.height.isFinite, player.width > 0, player.height > 0 else { return 1 }
        let ratio = min(player.width / referencePlayer.width, player.height / referencePlayer.height)
        return min(max(ratio, islandScaleRange.lowerBound), islandScaleRange.upperBound)
    }

    /// Lyric font for a player of `player` points: base size x island scale
    /// x the user's Smaller / Standard / Larger, clamped to `fontRange`.
    public static func fontSize(alone: Bool, size: LyricTextSize = .standard, player: CGSize) -> CGFloat {
        let wanted = fontSize(alone: alone, size: size) * islandScale(player: player)
        return min(max(wanted, fontRange.lowerBound), fontRange.upperBound)
    }

    /// How far a sung line may shrink at `size`.
    public static func shrinkLimit(for size: LyricTextSize) -> CGFloat {
        CGFloat(size.minimumScale)
    }

    /// Height of the sung line (`lines` rows at `scale`) plus the next line.
    public static func height(fontSize: CGFloat, lines: Int, scale: CGFloat = 1) -> CGFloat {
        let sung = CGFloat(max(lines, 1)) * fontSize * scale * lineHeight
        let next = fontSize * nextLineScale * lineHeight
        return sung + next + chrome
    }

    /// Whether the worst case fits: two rows, shrunk as far as allowed.
    public static func fits(
        fontSize: CGFloat, shrinkLimit: CGFloat = PanelLyricsSize.minimumScale,
        in area: CGFloat = smallestArea
    ) -> Bool {
        height(fontSize: fontSize, lines: 2, scale: shrinkLimit) <= area
    }

    // The scrolling sheet: rows laid out at the sung line's size (the others
    // are drawn smaller around their own centres).

    /// A row's height for a font size (one line of text and a little air).
    public static func sheetRowHeight(fontSize: CGFloat) -> CGFloat { (fontSize * 1.32).rounded(.up) }
    /// A sub-line (translation) under a row, relative to the font size.
    public static let subLineScale: CGFloat = 0.62
    public static func sheetSubHeight(fontSize: CGFloat) -> CGFloat { (fontSize * subLineScale * 1.25).rounded(.up) }
    /// The dots row for a long break.
    public static func sheetPauseHeight(fontSize: CGFloat) -> CGFloat { (fontSize * 0.95).rounded(.up) }
    public static func sheetGap(fontSize: CGFloat) -> CGFloat { (fontSize * 0.22).rounded() }
    /// A long line in the sheet shrinks this far before its end is cut.
    public static let sheetMinimumScale: CGFloat = 0.62
}

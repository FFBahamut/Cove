import Foundation

/// Where the island sits.
public enum IslandStyle: String, CaseIterable, Sendable {
    /// A detached capsule just below the menu bar, like the iPhone's
    /// Dynamic Island.
    case floating
    /// Grows out of the camera housing at the top edge of the screen.
    case attached

    public var displayName: String {
        switch self {
        case .floating: return "Floating Island"
        case .attached: return "Attached to Notch"
        }
    }

    public init(persisted raw: String?) {
        self = raw.flatMap(IslandStyle.init(rawValue:)) ?? .floating
    }
}

/// One colour stop of a top-to-bottom fill.
public struct SurfaceStop: Equatable, Sendable {
    public let color: RGBAColor
    public let location: Double

    public init(_ color: RGBAColor, _ location: Double) {
        self.color = color
        self.location = RGBAColor.clamp(location)
    }
}

/// Everything a background is made of, as plain data. SwiftUI draws it;
/// keeping it here means the readability rule below can be unit tested.
public struct IslandSurface: Equatable, Sendable {
    /// Top-to-bottom fill. Alpha below 1 lets the blur show through.
    public let fill: [SurfaceStop]
    /// Behind-window blur under the fill.
    public let usesBlur: Bool
    /// Soft radial glows over the fill (bottom-left, bottom-right, top).
    public let glows: [RGBAColor]
    /// Fine horizontal streaks, for brushed metal.
    public let brushed: Bool
    /// Specular band fading down from the top edge.
    public let reflection: RGBAColor?
    /// 1 pt rim, top colour to bottom colour.
    public let rimTop: RGBAColor
    public let rimBottom: RGBAColor

    public init(
        fill: [SurfaceStop], usesBlur: Bool = false, glows: [RGBAColor] = [], brushed: Bool = false,
        reflection: RGBAColor? = nil, rimTop: RGBAColor, rimBottom: RGBAColor
    ) {
        self.fill = fill.isEmpty ? [SurfaceStop(RGBAColor(0, 0, 0), 0)] : fill
        self.usesBlur = usesBlur
        self.glows = glows
        self.brushed = brushed
        self.reflection = reflection
        self.rimTop = rimTop
        self.rimBottom = rimBottom
    }

    /// What a blurred surface can end up on top of. The dark HUD material
    /// over a white page settles around mid grey, which is the worst case
    /// for white text.
    public static let worstCaseBackdrop = RGBAColor(0.5, 0.5, 0.5)

    /// The lightest colour white text can land on: every fill stop, every
    /// glow at full strength, and the reflection, composited the way they
    /// are drawn.
    public var lightestBackground: RGBAColor {
        let backdrop = usesBlur ? Self.worstCaseBackdrop : RGBAColor(0, 0, 0)
        var candidates = fill.map { $0.color.over(backdrop) }
        for base in candidates {
            for glow in glows { candidates.append(glow.over(base)) }
            if let reflection { candidates.append(reflection.over(base)) }
        }
        return candidates.max { $0.relativeLuminance < $1.relativeLuminance } ?? RGBAColor(0, 0, 0)
    }

    /// WCAG contrast of white text on the lightest spot.
    public var whiteTextContrast: Double {
        RGBAColor(1, 1, 1).contrastRatio(with: lightestBackground)
    }
}

/// The island's background, chosen in the menu (separate from the
/// visualizer colours).
public enum IslandBackground: String, CaseIterable, Sendable {
    case midnight
    case glass
    case metallic
    case chrome
    case graphite
    case aurora
    /// Tinted from the current track's artwork.
    case album

    public var displayName: String {
        switch self {
        case .midnight: return "Midnight"
        case .glass: return "Glass"
        case .metallic: return "Metallic"
        case .chrome: return "Chrome"
        case .graphite: return "Graphite"
        case .aurora: return "Aurora"
        case .album: return "Album"
        }
    }

    public init(persisted raw: String?) {
        self = raw.flatMap(IslandBackground.init(rawValue:)) ?? .midnight
    }

    /// Two colours for the menu swatch.
    public var swatch: [RGBAColor] {
        switch self {
        case .album: return [RGBAColor(hex: 0x3A2A55), RGBAColor(hex: 0x14324A)]
        default: return surface(expanded: true).fill.map(\.color)
        }
    }

    /// - Parameters:
    ///   - expanded: the full panel (Midnight only turns to glass there).
    ///   - artwork: palette of the current artwork, for Album.
    public func surface(expanded: Bool, artwork: VisualizerPalette? = nil) -> IslandSurface {
        let white = { (alpha: Double) in RGBAColor(1, 1, 1, alpha) }
        let black = { (alpha: Double) in RGBAColor(0, 0, 0, alpha) }
        switch self {
        case .midnight:
            guard expanded else {
                return IslandSurface(fill: [SurfaceStop(black(1), 0)], rimTop: white(0), rimBottom: white(0.08))
            }
            // The original look: black, turning to smoked glass lower down.
            return IslandSurface(
                fill: [SurfaceStop(black(1), 0), SurfaceStop(black(0.72), 0.45), SurfaceStop(black(0.62), 1)],
                usesBlur: true,
                glows: [RGBAColor(0, 0.898, 1, 0.10), RGBAColor(0.62, 0.52, 1, 0.10)],
                rimTop: white(0), rimBottom: white(0.22)
            )
        case .glass:
            return IslandSurface(
                fill: [SurfaceStop(black(0.40), 0), SurfaceStop(black(0.30), 1)],
                usesBlur: true,
                reflection: white(0.10),
                rimTop: white(0.38), rimBottom: white(0.10)
            )
        case .metallic:
            // Brushed titanium.
            return IslandSurface(
                fill: [
                    SurfaceStop(RGBAColor(hex: 0x5A5E66), 0), SurfaceStop(RGBAColor(hex: 0x3D4047), 0.35),
                    SurfaceStop(RGBAColor(hex: 0x2A2C31), 0.7), SurfaceStop(RGBAColor(hex: 0x1E1F23), 1),
                ],
                brushed: true,
                rimTop: white(0.32), rimBottom: white(0.06)
            )
        case .chrome:
            // Polished, with a dark horizon line like a reflected sky.
            return IslandSurface(
                fill: [
                    SurfaceStop(RGBAColor(hex: 0x686D75), 0), SurfaceStop(RGBAColor(hex: 0x3E4248), 0.38),
                    SurfaceStop(RGBAColor(hex: 0x121316), 0.5), SurfaceStop(RGBAColor(hex: 0x1E2024), 0.78),
                    SurfaceStop(RGBAColor(hex: 0x34373D), 1),
                ],
                rimTop: white(0.50), rimBottom: white(0.16)
            )
        case .graphite:
            return IslandSurface(
                fill: [
                    SurfaceStop(RGBAColor(hex: 0x3A3B40), 0), SurfaceStop(RGBAColor(hex: 0x2A2B2F), 0.5),
                    SurfaceStop(RGBAColor(hex: 0x222326), 1),
                ],
                rimTop: white(0.12), rimBottom: white(0.04)
            )
        case .aurora:
            return IslandSurface(
                fill: [SurfaceStop(RGBAColor(hex: 0x0B0D17), 0), SurfaceStop(RGBAColor(hex: 0x090A12), 1)],
                glows: [RGBAColor(0, 0.898, 1, 0.30), RGBAColor(0.62, 0.52, 1, 0.30), RGBAColor(1, 0.42, 0.78, 0.22)],
                rimTop: white(0.10), rimBottom: white(0.20)
            )
        case .album:
            let palette = artwork ?? VisualizerTheme.aurora.palette
            let accent = palette.accent
            return IslandSurface(
                // Dark enough that even a white cover leaves white text readable.
                fill: [
                    SurfaceStop(accent.mixed(with: black(1), fraction: 0.74), 0),
                    SurfaceStop(palette.color(at: 0.9).mixed(with: black(1), fraction: 0.84), 1),
                ],
                glows: [palette.color(at: 0.1).withAlpha(0.20), accent.withAlpha(0.20)],
                rimTop: white(0.14), rimBottom: accent.withAlpha(0.30)
            )
        }
    }
}

extension RGBAColor {
    public func withAlpha(_ alpha: Double) -> RGBAColor {
        RGBAColor(red, green, blue, alpha)
    }

    /// Source-over compositing onto an opaque colour.
    public func over(_ background: RGBAColor) -> RGBAColor {
        RGBAColor(
            red * alpha + background.red * (1 - alpha),
            green * alpha + background.green * (1 - alpha),
            blue * alpha + background.blue * (1 - alpha), 1)
    }

    /// WCAG 2 relative luminance (alpha ignored).
    public var relativeLuminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public func contrastRatio(with other: RGBAColor) -> Double {
        let a = relativeLuminance
        let b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

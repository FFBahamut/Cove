import Foundation

/// The visualizer drawn in the expanded pill. Click the visualizer (or use
/// the menu) to cycle through them.
public enum VisualizerStyle: String, CaseIterable, Sendable {
    /// Mirror-symmetric rounded bars centred vertically (bass in the middle).
    case bars
    /// Bars rising from a floor with a glassy reflection and falling peak caps.
    case mirror
    /// Smooth, layered liquid waveform (Catmull-Rom spline).
    case wave
    /// Segmented LED/VU meter with peak-hold cells.
    case led

    public var displayName: String {
        switch self {
        case .bars: return "Bars"
        case .mirror: return "Mirror"
        case .wave: return "Wave"
        case .led: return "LED Meter"
        }
    }

    /// SF Symbol used in the menu.
    public var symbolName: String {
        switch self {
        case .bars: return "chart.bar.fill"
        case .mirror: return "chart.bar.xaxis"
        case .wave: return "water.waves"
        case .led: return "square.grid.3x3.fill"
        }
    }

    /// The next style in the cycle (wraps around).
    public var next: VisualizerStyle {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + 1) % all.count]
    }

    /// Parses a persisted value, falling back to `.bars` (also for styles
    /// that no longer exist, like the old "orbit").
    public init(persisted raw: String?) {
        self = raw.flatMap(VisualizerStyle.init(rawValue:)) ?? .bars
    }
}

/// A platform-neutral sRGB colour (components clamped to `[0, 1]`).
public struct RGBAColor: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
        self.red = RGBAColor.clamp(red)
        self.green = RGBAColor.clamp(green)
        self.blue = RGBAColor.clamp(blue)
        self.alpha = RGBAColor.clamp(alpha)
    }

    public init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255, alpha)
    }

    /// Linear interpolation towards `other` (`fraction` clamped, NaN -> 0).
    public func mixed(with other: RGBAColor, fraction: Double) -> RGBAColor {
        let t = RGBAColor.clamp(fraction)
        return RGBAColor(
            red + (other.red - red) * t,
            green + (other.green - green) * t,
            blue + (other.blue - blue) * t,
            alpha + (other.alpha - alpha) * t
        )
    }

    static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}

/// Colour palettes for the visualizers and ambient wings.
public enum VisualizerTheme: String, CaseIterable, Sendable {
    case aurora
    case sunset
    case neon
    case ocean
    case ember
    case prism
    case mono
    /// Colours extracted from the current track's artwork (falls back to
    /// Aurora when nothing is playing or the artwork is unavailable).
    case albumArt

    public var displayName: String {
        switch self {
        case .aurora: return "Aurora"
        case .sunset: return "Sunset"
        case .neon: return "Neon"
        case .ocean: return "Ocean"
        case .ember: return "Ember"
        case .prism: return "Prism"
        case .mono: return "Mono"
        case .albumArt: return "Album Art"
        }
    }

    /// Gradient stops ordered bass -> treble (also bottom -> top for meters).
    public var stops: [RGBAColor] {
        switch self {
        case .aurora, .albumArt:
            // The original Cove look: mint bass, cyan mids, violet highs.
            // (Also Album Art's fallback before any artwork is known.)
            return [RGBAColor(0.35, 1.0, 0.78), RGBAColor(0.0, 0.898, 1.0), RGBAColor(0.62, 0.52, 1.0)]
        case .sunset:
            return [
                RGBAColor(hex: 0xFFD166), RGBAColor(hex: 0xFF7A59), RGBAColor(hex: 0xEF476F), RGBAColor(hex: 0x9B5DE5),
            ]
        case .neon:
            return [RGBAColor(hex: 0x39FF14), RGBAColor(hex: 0x00F5FF), RGBAColor(hex: 0xFF00E5)]
        case .ocean:
            return [RGBAColor(hex: 0x5EEAD4), RGBAColor(hex: 0x38BDF8), RGBAColor(hex: 0x3B5BFF)]
        case .ember:
            return [RGBAColor(hex: 0xFF3D00), RGBAColor(hex: 0xFF9100), RGBAColor(hex: 0xFFE57F)]
        case .prism:
            return [
                RGBAColor(hex: 0xFF3B30), RGBAColor(hex: 0xFF9500), RGBAColor(hex: 0xFFCC00),
                RGBAColor(hex: 0x34C759), RGBAColor(hex: 0x00C7FF), RGBAColor(hex: 0x5856D6), RGBAColor(hex: 0xAF52DE),
            ]
        case .mono:
            return [RGBAColor(1, 1, 1, 0.95), RGBAColor(0.82, 0.86, 0.92, 0.9), RGBAColor(0.6, 0.66, 0.75, 0.85)]
        }
    }

    /// The theme's static palette.
    public var palette: VisualizerPalette { VisualizerPalette(stops: stops) }

    /// Accent colour (glows, dots, the ambient wings' highlight).
    public var accent: RGBAColor { palette.accent }

    /// Samples the gradient at `position` in `[0, 1]` (NaN / out of range clamped).
    public func color(at position: Double) -> RGBAColor {
        palette.color(at: position)
    }

    /// True for themes whose colours come from the playing track.
    public var isDynamic: Bool { self == .albumArt }

    public var next: VisualizerTheme {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + 1) % all.count]
    }

    public init(persisted raw: String?) {
        self = raw.flatMap(VisualizerTheme.init(rawValue:)) ?? .aurora
    }
}

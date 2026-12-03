import Foundation

/// A colour gradient for the visualizers, ordered bass -> treble (also
/// bottom -> top for meters). Static themes and album-art palettes share this
/// type so every renderer takes one value.
public struct VisualizerPalette: Equatable, Sendable {
    /// Always at least one stop.
    public let stops: [RGBAColor]

    /// An empty `stops` array falls back to white.
    public init(stops: [RGBAColor]) {
        self.stops = stops.isEmpty ? [RGBAColor(1, 1, 1)] : stops
    }

    /// Samples the gradient at `position` in `[0, 1]` (NaN / out of range clamped).
    public func color(at position: Double) -> RGBAColor {
        guard stops.count > 1 else { return stops[0] }
        let t = RGBAColor.clamp(position) * Double(stops.count - 1)
        let lower = min(Int(t), stops.count - 2)
        return stops[lower].mixed(with: stops[lower + 1], fraction: t - Double(lower))
    }

    /// Accent colour (glows, status dot, badges).
    public var accent: RGBAColor { color(at: 0.45) }

    /// Colour for a horizontal position across a mirror-symmetric visualizer
    /// (`x` in `[0, 1]`): bass colour in the centre, treble at both edges.
    public func mirroredColor(atHorizontal x: Double) -> RGBAColor {
        let clamped = RGBAColor.clamp(x)
        return color(at: abs(2 * clamped - 1))
    }

    /// `count` evenly spaced samples (>= 2) of the gradient.
    public func resampled(count: Int) -> [RGBAColor] {
        let n = max(count, 2)
        return (0..<n).map { color(at: Double($0) / Double(n - 1)) }
    }

    /// Stop-wise blend towards `other` after resampling both to the same
    /// stop count (`fraction` clamped, NaN -> 0).
    public func mixed(with other: VisualizerPalette, fraction: Double) -> VisualizerPalette {
        let t = RGBAColor.clamp(fraction)
        if t <= 0 { return self }
        if t >= 1 { return other }
        let n = max(stops.count, other.stops.count, 2)
        let a = resampled(count: n)
        let b = other.resampled(count: n)
        return VisualizerPalette(stops: zip(a, b).map { $0.mixed(with: $1, fraction: t) })
    }
}

/// Smoothly cross-fades palette changes (theme switch, new album artwork)
/// on the render clock with an ease-in-out curve.
public struct PaletteBlender: Sendable {
    public var duration: TimeInterval
    public private(set) var current: VisualizerPalette
    public private(set) var target: VisualizerPalette
    private var origin: VisualizerPalette
    private var progress: Double = 1

    public init(palette: VisualizerPalette, duration: TimeInterval = 0.6) {
        self.duration = duration
        current = palette
        target = palette
        origin = palette
    }

    /// True while a transition is still running.
    public var isAnimating: Bool { progress < 1 }

    /// Starts a transition from the currently displayed colours.
    public mutating func retarget(_ palette: VisualizerPalette) {
        guard palette != target else { return }
        origin = current
        target = palette
        progress = 0
    }

    /// Jumps straight to the target (used when rendering is paused).
    public mutating func snap() {
        current = target
        origin = target
        progress = 1
    }

    /// Advances the transition; returns the palette to draw.
    @discardableResult
    public mutating func advance(deltaTime: TimeInterval) -> VisualizerPalette {
        guard progress < 1 else { return current }
        let step = deltaTime.isFinite ? max(deltaTime, 0) : 0
        progress = duration > 0 ? min(progress + step / duration, 1) : 1
        // Smoothstep ease-in-out.
        let eased = progress * progress * (3 - 2 * progress)
        current = progress >= 1 ? target : origin.mixed(with: target, fraction: eased)
        return current
    }
}

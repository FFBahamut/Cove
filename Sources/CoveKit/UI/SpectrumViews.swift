import CoveCore
import SwiftUI

// SwiftUI Canvas visualizers (open, compact, mini bars) and the media control buttons.
extension RGBAColor {
    public var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}

extension VisualizerPalette {
    /// Treble -> bass -> treble across the width (bars are mirror-symmetric).
    var mirroredGradient: Gradient {
        let colors = stops.map(\.color)
        return Gradient(colors: Array(colors.reversed()) + Array(colors.dropFirst()))
    }
}

/// Values captured once per frame on the main actor and handed to the
/// (non-isolated) Canvas renderer. Arrays are shared copy-on-write.
struct VisualizerSnapshot: Sendable {
    var bars: [Float]
    var peaks: [Float]
    var beat: Float
}

/// Canvas fallback for the expanded visualizer (used only when Metal is
/// unavailable - see `VisualizerSurface`). One `TimelineView` clock, capped
/// at the pacer's rate (0 -> fully paused when the picture has settled in
/// silence) instead of the display's native rate (120 Hz on ProMotion).
struct VisualizerView: View {
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter?
    let style: VisualizerStyle
    let theme: VisualizerPalette
    let frameRate: Double
    /// Multiplier for beat-driven effects (0 with Reduce Motion).
    var beatScale: Float = 1

    var body: some View {
        TimelineView(.animation(minimumInterval: frameRate > 0 ? 1 / frameRate : nil, paused: frameRate <= 0)) {
            context in
            let snapshot = VisualizerSnapshot(
                bars: spectrum.bars, peaks: spectrum.peaks, beat: spectrum.beat * beatScale)
            let _ = meter?.markFrame(at: context.date)
            Canvas(opaque: false, rendersAsynchronously: false) { graphics, size in
                VisualizerRenderer.draw(style: style, theme: theme, snapshot: snapshot, in: &graphics, size: size)
            }
        }
        .drawingGroup()
        .accessibilityLabel("Audio visualizer, \(style.displayName)")
    }
}

/// 4 + 4 mini bars for the Ambient Pulse wings (30 fps cap).
struct MiniBarsView: View {
    let spectrum: SpectrumFrame
    /// Only one view per frame should count frames for the debug FPS.
    let meter: FrameRateMeter?
    /// Left wing: bass nearest the notch (reverse order).
    let mirrored: Bool
    let theme: VisualizerPalette
    let frameRate: Double
    var beatScale: Float = 1

    var body: some View {
        TimelineView(.animation(minimumInterval: frameRate > 0 ? 1 / frameRate : nil, paused: frameRate <= 0)) {
            context in
            let levels = spectrum.ambientLevels
            let beat = spectrum.beat * beatScale
            let _ = meter?.markFrame(at: context.date)
            Canvas(opaque: false, rendersAsynchronously: false) { graphics, size in
                VisualizerRenderer.drawMiniBars(
                    levels, beat: beat, mirrored: mirrored, theme: theme, in: &graphics, size: size)
            }
        }
        // No `.drawingGroup()`: for 4 tiny rounded bars an offscreen Metal
        // layer costs more memory (a backing texture per wing) than it saves.
    }
}

/// The closed floating capsule's visualizer: the style picked for the open
/// panel, in its compact form (`CompactVisualizer`), lying down or upright.
struct CompactVisualizerView: View {
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter?
    let style: VisualizerStyle
    let theme: VisualizerPalette
    let frameRate: Double
    var beatScale: Float = 1
    var vertical = false

    var body: some View {
        TimelineView(.animation(minimumInterval: frameRate > 0 ? 1 / frameRate : nil, paused: frameRate <= 0)) {
            context in
            let levels = spectrum.compactLevels
            let beat = spectrum.beat * beatScale
            let _ = meter?.markFrame(at: context.date)
            Canvas(opaque: false, rendersAsynchronously: false) { graphics, size in
                VisualizerRenderer.drawCompact(
                    style: style, levels: levels, beat: beat, theme: theme,
                    vertical: vertical, in: &graphics, size: size)
            }
        }
    }
}

/// Pure drawing routines (value inputs only). Glows are drawn as inflated,
/// translucent copies of the shapes with per-draw alpha - no Gaussian blur
/// filters and no transparency layers, which were the most expensive part
/// of a frame.
enum VisualizerRenderer {
    static func draw(
        style: VisualizerStyle, theme: VisualizerPalette, snapshot: VisualizerSnapshot,
        in graphics: inout GraphicsContext, size: CGSize
    ) {
        let layout = VisualizerGeometry.layout(
            style: style, values: snapshot.bars, peaks: snapshot.peaks,
            size: size, beat: snapshot.beat)
        guard !layout.isEmpty else { return }
        let beat = CGFloat(snapshot.beat.isFinite ? min(max(snapshot.beat, 0), 1) : 0)
        switch style {
        case .bars: drawBars(layout, theme: theme, beat: beat, in: &graphics, size: size)
        case .mirror: drawMirror(layout, theme: theme, beat: beat, in: &graphics, size: size)
        case .wave: drawWave(layout, theme: theme, beat: beat, in: &graphics, size: size)
        case .led: drawLED(layout, theme: theme, beat: beat, in: &graphics, size: size)
        }
    }

    private static func horizontalShading(_ theme: VisualizerPalette, size: CGSize) -> GraphicsContext.Shading {
        .linearGradient(
            theme.mirroredGradient,
            startPoint: CGPoint(x: 0, y: size.height / 2),
            endPoint: CGPoint(x: size.width, y: size.height / 2))
    }

    private static func roundedBars(_ rects: [CGRect], inflate: CGFloat = 0) -> Path {
        var path = Path()
        for rect in rects {
            let r = rect.insetBy(dx: -inflate, dy: -inflate)
            let radius = min(r.width, r.height) / 2
            path.addRoundedRect(in: r, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }
        return path
    }

    private static func withOpacity(
        _ graphics: GraphicsContext, _ opacity: CGFloat, _ body: (inout GraphicsContext) -> Void
    ) {
        var context = graphics
        context.opacity = Double(min(max(opacity, 0), 1))
        body(&context)
    }

    // MARK: Bars

    private static func drawBars(
        _ layout: VisualizerLayout, theme: VisualizerPalette, beat: CGFloat,
        in graphics: inout GraphicsContext, size: CGSize
    ) {
        let shading = horizontalShading(theme, size: size)
        let bars = roundedBars(layout.primary)
        withOpacity(graphics, 0.22) { $0.fill(roundedBars(layout.markers), with: shading) }
        withOpacity(graphics, 0.22 + 0.28 * beat) { $0.fill(roundedBars(layout.primary, inflate: 1.6), with: shading) }
        graphics.fill(bars, with: shading)
        withOpacity(graphics, 0.16 + 0.2 * beat) {
            $0.fill(
                bars,
                with: .linearGradient(
                    Gradient(colors: [.white, .white.opacity(0)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height / 2)))
        }
    }

    // MARK: Mirror

    private static func drawMirror(
        _ layout: VisualizerLayout, theme: VisualizerPalette, beat: CGFloat,
        in graphics: inout GraphicsContext, size: CGSize
    ) {
        let shading = horizontalShading(theme, size: size)
        withOpacity(graphics, 0.2 + 0.25 * beat) { $0.fill(roundedBars(layout.primary, inflate: 1.4), with: shading) }
        graphics.fill(roundedBars(layout.primary), with: shading)
        // Reflection: same colours, fading out below the floor.
        var reflection = graphics
        reflection.opacity = 0.28
        reflection.fill(roundedBars(layout.secondary), with: shading)
        var floor = Path()
        floor.move(to: CGPoint(x: 0, y: layout.baseline + 0.5))
        floor.addLine(to: CGPoint(x: size.width, y: layout.baseline + 0.5))
        graphics.stroke(
            floor,
            with: .linearGradient(
                Gradient(colors: [.white.opacity(0), .white.opacity(0.22), .white.opacity(0)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)), lineWidth: 0.5)
        var caps = Path()
        for rect in layout.markers { caps.addRoundedRect(in: rect, cornerSize: CGSize(width: 0.75, height: 0.75)) }
        graphics.fill(caps, with: .color(.white.opacity(0.9)))
    }

    // MARK: Wave

    private static func smoothPath(_ points: [CGPoint], mirroredAbout baseline: CGFloat, bounds: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for segment in VisualizerGeometry.catmullRomSegments(through: points, clampingTo: bounds) {
            path.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2)
        }
        let lower = points.reversed().map { CGPoint(x: $0.x, y: 2 * baseline - $0.y) }
        for segment in VisualizerGeometry.catmullRomSegments(through: lower, clampingTo: bounds) {
            path.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2)
        }
        path.closeSubpath()
        return path
    }

    private static func drawWave(
        _ layout: VisualizerLayout, theme: VisualizerPalette, beat: CGFloat,
        in graphics: inout GraphicsContext, size: CGSize
    ) {
        let bounds = CGRect(origin: .zero, size: size)
        let shading = horizontalShading(theme, size: size)
        let body = smoothPath(layout.curve, mirroredAbout: layout.baseline, bounds: bounds)
        let ghost = smoothPath(layout.peakCurve, mirroredAbout: layout.baseline, bounds: bounds)
        withOpacity(graphics, 0.16) { $0.fill(ghost, with: shading) }
        withOpacity(graphics, 0.5) { $0.stroke(ghost, with: shading, lineWidth: 0.75) }
        withOpacity(graphics, 0.85) { $0.fill(body, with: shading) }
        // Inner bright core (same shape squashed towards the axis) for depth.
        let squash = CGAffineTransform(translationX: 0, y: layout.baseline)
            .scaledBy(x: 1, y: 0.45)
            .translatedBy(x: 0, y: -layout.baseline)
        withOpacity(graphics, 0.22 + 0.25 * beat) { $0.fill(body.applying(squash), with: .color(.white)) }
        graphics.stroke(body, with: shading, lineWidth: 1 + 0.8 * beat)
    }

    // MARK: LED

    private static func drawLED(
        _ layout: VisualizerLayout, theme: VisualizerPalette, beat: CGFloat,
        in graphics: inout GraphicsContext, size: CGSize
    ) {
        var unlit = Path()
        for rect in layout.secondary { unlit.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1)) }
        graphics.fill(unlit, with: .color(.white.opacity(0.07)))
        // One path per row level (<= 10 fills per frame).
        var rows: [Float: Path] = [:]
        for (rect, level) in zip(layout.primary, layout.primaryLevels) {
            rows[level, default: Path()].addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1))
        }
        for (level, path) in rows {
            let color = theme.color(at: Double(level)).color
            withOpacity(graphics, 0.25 + 0.25 * beat) { $0.stroke(path, with: .color(color), lineWidth: 2) }
            graphics.fill(path, with: .color(color))
        }
        var peaks = Path()
        for rect in layout.markers { peaks.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1)) }
        graphics.fill(peaks, with: .color(theme.color(at: 1).color.opacity(0.95)))
    }

    // MARK: Ambient wings

    static func drawCompact(
        style: VisualizerStyle, levels: [Float], beat rawBeat: Float, theme: VisualizerPalette,
        vertical: Bool, in graphics: inout GraphicsContext, size: CGSize
    ) {
        let layout = CompactVisualizer.layout(style: style, levels: levels, size: size, vertical: vertical)
        guard !layout.isEmpty else { return }
        let beat = CGFloat(rawBeat.isFinite ? min(max(rawBeat, 0), 1) : 0)
        // The theme's gradient runs along the capsule, whichever way it lies.
        let shading: GraphicsContext.Shading =
            vertical
            ? .linearGradient(
                theme.mirroredGradient, startPoint: CGPoint(x: size.width / 2, y: 0),
                endPoint: CGPoint(x: size.width / 2, y: size.height))
            : horizontalShading(theme, size: size)
        switch style {
        case .bars, .mirror:
            withOpacity(graphics, 0.2 + 0.3 * beat) {
                $0.fill(roundedBars(layout.primary, inflate: 1.2 + beat), with: shading)
            }
            graphics.fill(roundedBars(layout.primary), with: shading)
        case .wave:
            var band = Path()
            let bounds = CGRect(origin: .zero, size: size)
            if let first = layout.curve.first {
                band.move(to: first)
                for segment in VisualizerGeometry.catmullRomSegments(through: layout.curve, clampingTo: bounds) {
                    band.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2)
                }
                let back = Array(layout.peakCurve.reversed())
                for segment in VisualizerGeometry.catmullRomSegments(through: back, clampingTo: bounds) {
                    band.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2)
                }
                band.closeSubpath()
            }
            withOpacity(graphics, 0.25 + 0.3 * beat) {
                $0.stroke(band, with: shading, lineWidth: 2 + beat)
            }
            graphics.fill(band, with: shading)
        case .led:
            var unlit = Path()
            for rect in layout.secondary { unlit.addEllipse(in: rect) }
            graphics.fill(unlit, with: .color(.white.opacity(0.12)))
            var lit = Path()
            for rect in layout.primary { lit.addEllipse(in: rect) }
            withOpacity(graphics, 0.2 + 0.3 * beat) {
                var glow = Path()
                for rect in layout.primary { glow.addEllipse(in: rect.insetBy(dx: -1, dy: -1)) }
                $0.fill(glow, with: shading)
            }
            graphics.fill(lit, with: shading)
        }
    }

    static func drawMiniBars(
        _ levels: [Float], beat rawBeat: Float, mirrored: Bool, theme: VisualizerPalette,
        in graphics: inout GraphicsContext, size: CGSize
    ) {
        guard !levels.isEmpty, size.width > 0, size.height > 0 else { return }
        let beat = CGFloat(rawBeat.isFinite ? min(max(rawBeat, 0), 1) : 0)
        let count = levels.count
        let horizontalInset: CGFloat = 5
        let usableWidth = max(size.width - 2 * horizontalInset, 1)
        let slot = usableWidth / CGFloat(count)
        let barWidth = max(2, slot * 0.6)
        let maxHeight = max(size.height - 14, 4)
        let midY = size.height / 2
        var path = Path()
        for slotIndex in 0..<count {
            let levelIndex = mirrored ? (count - 1 - slotIndex) : slotIndex
            let raw = levels[levelIndex]
            let value = CGFloat(raw.isFinite ? min(max(raw, 0), 1) : 0)
            let height = max(barWidth, value * maxHeight)
            let x = horizontalInset + CGFloat(slotIndex) * slot + (slot - barWidth) / 2
            let rect = CGRect(x: x, y: midY - height / 2, width: barWidth, height: height)
            path.addRoundedRect(
                in: rect, cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2), style: .continuous)
        }
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [theme.color(at: 0).color, theme.color(at: 0.5).color]),
            startPoint: CGPoint(x: 0, y: midY - maxHeight / 2),
            endPoint: CGPoint(x: 0, y: midY + maxHeight / 2)
        )
        withOpacity(graphics, 0.3 + 0.35 * beat) {
            $0.stroke(path, with: shading, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        }
        graphics.fill(path, with: shading)
    }
}

/// Previous / play-pause / next. The middle symbol reflects the play state.
struct MediaControlsView: View {
    let isPlaying: Bool
    let send: (MediaCommand) -> Void

    var body: some View {
        HStack(spacing: 6) {
            button("backward.fill", .previousTrack, "Previous track", size: 11)
            button(isPlaying ? "pause.fill" : "play.fill", .togglePlayPause, isPlaying ? "Pause" : "Play", size: 15)
            button("forward.fill", .nextTrack, "Next track", size: 11)
        }
        .frame(height: 28)
    }

    private func button(_ symbol: String, _ command: MediaCommand, _ help: String, size: CGFloat) -> some View {
        Button {
            send(command)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
                .modifier(HoverHighlight())
        }
        .buttonStyle(PressableButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}

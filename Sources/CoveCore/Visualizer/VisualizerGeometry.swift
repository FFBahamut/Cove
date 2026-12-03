import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// A cubic Bézier segment (the start point is the previous segment's end).
public struct BezierSegment: Equatable, Sendable {
    public var control1: CGPoint
    public var control2: CGPoint
    public var end: CGPoint
}

/// Resolution-independent drawing primitives for one visualizer frame.
/// Produced by pure maths (unit-tested); the SwiftUI layer only turns them
/// into paths and fills.
public struct VisualizerLayout: Equatable, Sendable {
    /// Bars, mirror bars or lit LED cells.
    public var primary: [CGRect] = []
    /// Per `primary` rect: its value (bars) or row height fraction (LED), `[0, 1]`.
    public var primaryLevels: [Float] = []
    /// Mirror reflections or unlit LED cells.
    public var secondary: [CGRect] = []
    /// Peak ghosts (bars), peak caps (mirror) or peak-hold cells (LED).
    public var markers: [CGRect] = []
    /// Wave: upper contour, left edge -> right edge (mirrored about `baseline`).
    public var curve: [CGPoint] = []
    /// Wave: upper contour of the peak-hold values.
    public var peakCurve: [CGPoint] = []
    /// Horizontal axis: centre line (bars, wave) or floor (mirror, LED).
    public var baseline: CGFloat = 0

    public init() {}

    public var isEmpty: Bool {
        primary.isEmpty && secondary.isEmpty && curve.isEmpty
    }

    /// Empties every array but keeps its storage, so a layout that is reused
    /// frame after frame stops allocating once it has warmed up.
    mutating func reset() {
        primary.removeAll(keepingCapacity: true)
        primaryLevels.removeAll(keepingCapacity: true)
        secondary.removeAll(keepingCapacity: true)
        markers.removeAll(keepingCapacity: true)
        curve.removeAll(keepingCapacity: true)
        peakCurve.removeAll(keepingCapacity: true)
        baseline = 0
    }
}

/// Geometry for every `VisualizerStyle`. All outputs are finite and lie inside
/// `CGRect(origin: .zero, size: size)` for any input (NaN, +/-∞, negative,
/// > 1 values are clamped; degenerate sizes give an empty layout).
public enum VisualizerGeometry {
    /// Bars never get wider than this (few-bar layouts stay elegant).
    public static let maximumBarWidth: CGFloat = 14

    /// LED rows for a given height (~ 5.5 pt per segment, 3...10 rows).
    public static func ledRows(forHeight height: CGFloat) -> Int {
        guard height.isFinite, height > 0 else { return 0 }
        return min(max(Int(height / 5.5), 3), 10)
    }

    public static func layout(
        style: VisualizerStyle,
        values: [Float],
        peaks: [Float],
        size: CGSize,
        beat: Float = 0
    ) -> VisualizerLayout {
        var layout = VisualizerLayout()
        build(into: &layout, style: style, values: values, peaks: peaks, size: size, beat: beat)
        return layout
    }

    /// Same as `layout(...)` but refills an existing layout in place.
    public static func build(
        into layout: inout VisualizerLayout, style: VisualizerStyle, values: [Float],
        peaks: [Float], size: CGSize, beat: Float = 0
    ) {
        layout.reset()
        guard !values.isEmpty,
            size.width.isFinite, size.height.isFinite,
            size.width >= 1, size.height >= 1
        else { return }
        switch style {
        case .bars: bars(values, peaks, size, &layout)
        case .mirror: mirror(values, peaks, size, &layout)
        case .wave: wave(values, peaks, size, &layout)
        case .led: led(values, peaks, size, &layout)
        }
    }

    // MARK: Styles

    private static func bars(_ values: [Float], _ peaks: [Float], _ size: CGSize, _ layout: inout VisualizerLayout) {
        let n = values.count
        let slot = size.width / CGFloat(n)
        let barWidth = min(max(1.5, slot * 0.56), slot, maximumBarWidth)
        // Resting "dot": round, but never more than a fifth of the height.
        let minimumHeight = min(barWidth, size.height * 0.2)
        let midY = size.height / 2
        layout.baseline = midY
        layout.primary.reserveCapacity(n)
        layout.primaryLevels.reserveCapacity(n)
        for index in 0..<n {
            let value = unit(values[index])
            let height = max(minimumHeight, CGFloat(value) * size.height)
            let x = CGFloat(index) * slot + (slot - barWidth) / 2
            layout.primary.append(CGRect(x: x, y: midY - height / 2, width: barWidth, height: height))
            layout.primaryLevels.append(value)
            let peakHeight = max(minimumHeight, CGFloat(peak(peaks, index)) * size.height)
            if peakHeight > height + 1 {
                layout.markers.append(CGRect(x: x, y: midY - peakHeight / 2, width: barWidth, height: peakHeight))
            }
        }
    }

    private static func mirror(_ values: [Float], _ peaks: [Float], _ size: CGSize, _ layout: inout VisualizerLayout) {
        let n = values.count
        let slot = size.width / CGFloat(n)
        let barWidth = min(max(1.5, slot * 0.6), slot, maximumBarWidth)
        let floor = (size.height * 0.68).rounded(.down)
        let reflectionSpace = max(size.height - floor - 1, 0)
        let minimumHeight = min(2, floor)
        let capHeight = min(1.5, floor)
        layout.baseline = floor
        layout.primary.reserveCapacity(n)
        layout.primaryLevels.reserveCapacity(n)
        layout.secondary.reserveCapacity(n)
        for index in 0..<n {
            let value = unit(values[index])
            let height = max(minimumHeight, CGFloat(value) * floor)
            let x = CGFloat(index) * slot + (slot - barWidth) / 2
            layout.primary.append(CGRect(x: x, y: floor - height, width: barWidth, height: height))
            layout.primaryLevels.append(value)
            if reflectionSpace > 0 {
                layout.secondary.append(
                    CGRect(x: x, y: floor + 1, width: barWidth, height: min(height * 0.45, reflectionSpace)))
            }
            let peakHeight = CGFloat(peak(peaks, index)) * floor
            if peakHeight > height + 2 {
                let capY = min(max(floor - peakHeight - capHeight, 0), floor - capHeight)
                layout.markers.append(CGRect(x: x, y: capY, width: barWidth, height: capHeight))
            }
        }
    }

    private static func wave(_ values: [Float], _ peaks: [Float], _ size: CGSize, _ layout: inout VisualizerLayout) {
        let n = values.count
        let slot = size.width / CGFloat(n)
        let midY = size.height / 2
        let amplitude = max(midY - 1, 0)
        layout.baseline = midY
        layout.curve.reserveCapacity(n + 2)
        layout.peakCurve.reserveCapacity(n + 2)
        layout.curve.append(CGPoint(x: 0, y: midY))
        layout.peakCurve.append(CGPoint(x: 0, y: midY))
        for index in 0..<n {
            let x = (CGFloat(index) + 0.5) * slot
            let value = CGFloat(unit(values[index]))
            let peakValue = max(CGFloat(peak(peaks, index)), value)
            layout.curve.append(CGPoint(x: x, y: midY - max(value * amplitude, min(0.5, amplitude))))
            layout.peakCurve.append(CGPoint(x: x, y: midY - max(peakValue * amplitude, min(0.5, amplitude))))
        }
        layout.curve.append(CGPoint(x: size.width, y: midY))
        layout.peakCurve.append(CGPoint(x: size.width, y: midY))
    }

    private static func led(_ values: [Float], _ peaks: [Float], _ size: CGSize, _ layout: inout VisualizerLayout) {
        let n = values.count
        let rows = ledRows(forHeight: size.height)
        guard rows > 0 else { return }
        let slot = size.width / CGFloat(n)
        let cellWidth = min(max(1, slot * 0.72), slot, maximumBarWidth)
        let gap = min(1.5, size.height / CGFloat(rows * 4))
        let cellHeight = max((size.height - CGFloat(rows - 1) * gap) / CGFloat(rows), 0.25)
        layout.baseline = size.height
        layout.primary.reserveCapacity(n * rows / 2)
        layout.secondary.reserveCapacity(n * rows)
        for index in 0..<n {
            let value = unit(values[index])
            let lit = min(Int((value * Float(rows)).rounded()), rows)
            let x = CGFloat(index) * slot + (slot - cellWidth) / 2
            for row in 0..<rows {
                let y = max(size.height - CGFloat(row + 1) * cellHeight - CGFloat(row) * gap, 0)
                let cell = CGRect(x: x, y: y, width: cellWidth, height: min(cellHeight, size.height - y))
                if row < lit {
                    layout.primary.append(cell)
                    layout.primaryLevels.append((Float(row) + 0.5) / Float(rows))
                } else {
                    layout.secondary.append(cell)
                }
            }
            let peakValue = peak(peaks, index)
            let peakRow = min(Int(peakValue * Float(rows)), rows - 1)
            if peakValue > 0.02, peakRow >= lit {
                let y = max(size.height - CGFloat(peakRow + 1) * cellHeight - CGFloat(peakRow) * gap, 0)
                layout.markers.append(CGRect(x: x, y: y, width: cellWidth, height: min(cellHeight, size.height - y)))
            }
        }
    }

    // MARK: Compact capsule waveform

    /// Bars in the closed capsule's waveform (mirror-symmetric, bass in the
    /// middle).
    public static let compactBarCount = 24

    /// Thin rounded bars filling the capsule's free width, centred on the
    /// middle line and growing both ways, slightly calmer towards the ends so
    /// the row reads as one shape. Silence leaves a dotted line, not
    /// nothing. Always `levels.count` rects inside `size` (empty for
    /// degenerate sizes); values are clamped, NaN counts as 0.
    public static func compactBars(_ levels: [Float], size: CGSize) -> [CGRect] {
        let count = levels.count
        guard count > 0, size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return [] }
        let slot = size.width / CGFloat(count)
        // Half the slot, at least 1 pt and at most 4 pt, but never wider than
        // the slot itself (tiny sizes) or the height (so the dots stay round).
        let barWidth = min(max(slot * 0.5, 1), 4, size.height, slot * 0.8)
        let minHeight = barWidth
        let maxHeight = max(size.height, minHeight)
        let midY = size.height / 2
        var rects: [CGRect] = []
        rects.reserveCapacity(count)
        for index in 0..<count {
            // 0.6 at the outer ends -> 1 in the middle.
            let taper = 0.6 + 0.4 * CGFloat(sin(Double.pi * (Double(index) + 0.5) / Double(count)))
            let value = CGFloat(unit(levels[index])) * taper
            let height = minHeight + value * (maxHeight - minHeight)
            let x = CGFloat(index) * slot + (slot - barWidth) / 2
            rects.append(CGRect(x: x, y: midY - height / 2, width: barWidth, height: height))
        }
        return rects
    }

    // MARK: Smoothing

    /// Catmull-Rom -> cubic Bézier conversion through `points` (>= 2). Control
    /// points are clamped into `bounds`, so the smoothed curve never
    /// overshoots the view (Catmull-Rom alone can).
    public static func catmullRomSegments(through points: [CGPoint], tension: CGFloat = 0.5, clampingTo bounds: CGRect)
        -> [BezierSegment]
    {
        guard points.count >= 2 else { return [] }
        let k = (tension.isFinite ? min(max(tension, 0), 1) : 0.5) / 3
        var segments: [BezierSegment] = []
        segments.reserveCapacity(points.count - 1)
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) * k, y: p1.y + (p2.y - p0.y) * k)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) * k, y: p2.y - (p3.y - p1.y) * k)
            segments.append(BezierSegment(control1: clamp(c1, in: bounds), control2: clamp(c2, in: bounds), end: p2))
        }
        return segments
    }

    // MARK: Helpers

    @inline(__always)
    static func unit(_ value: Float) -> Float {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    @inline(__always)
    private static func peak(_ peaks: [Float], _ index: Int) -> Float {
        index < peaks.count ? unit(peaks[index]) : 0
    }

    private static func clamp(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }

    static func clamp(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }
}

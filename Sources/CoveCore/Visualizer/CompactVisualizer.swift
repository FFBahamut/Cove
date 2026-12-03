import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// The closed capsule's small visualizer: the same style the user picked for
/// the open panel, redrawn for a strip about 20 pt thick.
///
/// - Bars: thin bars centred on the middle line (rest as round dots).
/// - Mirror: thin bars rising from the floor.
/// - Wave: a smooth band, thick where it's loud, pinched at the ends.
/// - LED Meter: a dot matrix lit outwards from the middle row; silence
///   leaves a dotted line.
///
/// Layouts are computed lying down (left to right) and transposed for an
/// upright capsule, so both orientations are the same picture: index 0 is at
/// the left, or at the top.
public enum CompactVisualizer {
    /// Builds the layout for `levels` (mirror-symmetric, see
    /// `SpectrumMath.fillSymmetric`) in `size`.
    ///
    /// - `primary`: bars, or lit dots (LED);
    /// - `secondary`: unlit dots (LED);
    /// - `curve` / `peakCurve`: the wave's two edges, drawn as one closed
    ///   shape (`curve` forwards, `peakCurve` back);
    /// - `baseline`: the middle line (the floor for Mirror), along the
    ///   thickness axis.
    ///
    /// Everything lies inside `size`; degenerate sizes or no levels give an
    /// empty layout. NaN / out-of-range levels are clamped.
    public static func layout(style: VisualizerStyle, levels: [Float], size: CGSize, vertical: Bool) -> VisualizerLayout
    {
        var layout = VisualizerLayout()
        guard !levels.isEmpty, size.width.isFinite, size.height.isFinite,
            size.width >= 1, size.height >= 1
        else { return layout }
        let lying = vertical ? CGSize(width: size.height, height: size.width) : size
        switch style {
        case .bars:
            layout.primary = VisualizerGeometry.compactBars(levels, size: lying)
            layout.primaryLevels = levels.map(VisualizerGeometry.unit)
            layout.baseline = lying.height / 2
        case .mirror:
            floorBars(levels, lying, &layout)
        case .wave:
            band(levels, lying, &layout)
        case .led:
            dots(levels, lying, &layout)
        }
        if vertical { transpose(&layout) }
        return layout
    }

    /// Dims the outer bars a little so the row reads as one shape.
    static func taper(_ index: Int, of count: Int) -> CGFloat {
        0.6 + 0.4 * CGFloat(sin(Double.pi * (Double(index) + 0.5) / Double(max(count, 1))))
    }

    // MARK: Styles

    private static func slot(_ count: Int, _ size: CGSize) -> (slot: CGFloat, bar: CGFloat) {
        let slot = size.width / CGFloat(count)
        let bar = min(max(slot * 0.5, 1), 4, size.height, slot * 0.8)
        return (slot, bar)
    }

    private static func floorBars(_ levels: [Float], _ size: CGSize, _ layout: inout VisualizerLayout) {
        let count = levels.count
        let (slot, bar) = slot(count, size)
        layout.primary.reserveCapacity(count)
        for index in 0..<count {
            let value = VisualizerGeometry.unit(levels[index])
            let height = bar + CGFloat(value) * taper(index, of: count) * (size.height - bar)
            let x = CGFloat(index) * slot + (slot - bar) / 2
            layout.primary.append(CGRect(x: x, y: size.height - height, width: bar, height: height))
            layout.primaryLevels.append(value)
        }
        layout.baseline = size.height
    }

    private static func band(_ levels: [Float], _ size: CGSize, _ layout: inout VisualizerLayout) {
        let count = levels.count
        let slot = size.width / CGFloat(count)
        let mid = size.height / 2
        let minimum = min(CGFloat(1.5), size.height)
        layout.curve.reserveCapacity(count + 2)
        layout.peakCurve.reserveCapacity(count + 2)
        layout.curve.append(CGPoint(x: 0, y: mid))
        layout.peakCurve.append(CGPoint(x: 0, y: mid))
        for index in 0..<count {
            let value = CGFloat(VisualizerGeometry.unit(levels[index])) * taper(index, of: count)
            let half = (minimum + value * (size.height - minimum)) / 2
            let x = (CGFloat(index) + 0.5) * slot
            layout.curve.append(CGPoint(x: x, y: max(mid - half, 0)))
            layout.peakCurve.append(CGPoint(x: x, y: min(mid + half, size.height)))
        }
        layout.curve.append(CGPoint(x: size.width, y: mid))
        layout.peakCurve.append(CGPoint(x: size.width, y: mid))
        layout.baseline = mid
    }

    /// Rows of dots that fit the thickness (always odd, so there's a middle
    /// row, at most 5).
    public static func ledRows(dot: CGFloat, gap: CGFloat, height: CGFloat) -> Int {
        guard dot > 0, gap >= 0, height.isFinite, height >= dot else { return 1 }
        var rows = Int((height + gap) / (dot + gap))
        rows = min(max(rows, 1), 5)
        if rows % 2 == 0 { rows -= 1 }
        return max(rows, 1)
    }

    private static func dots(_ levels: [Float], _ size: CGSize, _ layout: inout VisualizerLayout) {
        let count = levels.count
        let (slot, dot) = slot(count, size)
        let gap = max(dot * 0.6, 1)
        let rows = ledRows(dot: dot, gap: gap, height: size.height)
        let stack = CGFloat(rows) * dot + CGFloat(rows - 1) * gap
        let top = max((size.height - stack) / 2, 0)
        let middle = rows / 2
        layout.primary.reserveCapacity(count * rows)
        for index in 0..<count {
            let value = CGFloat(VisualizerGeometry.unit(levels[index])) * taper(index, of: count)
            // Middle dot always on; then pairs outwards as the level rises.
            let pairs = Int((value * CGFloat(middle)).rounded())
            let x = CGFloat(index) * slot + (slot - dot) / 2
            for row in 0..<rows {
                let y = min(top + CGFloat(row) * (dot + gap), size.height - dot)
                let rect = CGRect(x: x, y: max(y, 0), width: dot, height: dot)
                if abs(row - middle) <= pairs {
                    layout.primary.append(rect)
                    layout.primaryLevels.append(Float(1 - CGFloat(abs(row - middle)) / CGFloat(max(middle, 1)) * 0.5))
                } else {
                    layout.secondary.append(rect)
                }
            }
        }
        layout.baseline = size.height / 2
    }

    // MARK: Orientation

    private static func transpose(_ layout: inout VisualizerLayout) {
        func flip(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width)
        }
        layout.primary = layout.primary.map(flip)
        layout.secondary = layout.secondary.map(flip)
        layout.markers = layout.markers.map(flip)
        layout.curve = layout.curve.map { CGPoint(x: $0.y, y: $0.x) }
        layout.peakCurve = layout.peakCurve.map { CGPoint(x: $0.y, y: $0.x) }
    }
}

import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Builds the GPU buffers for the Metal renderer (panel points, top-left
/// origin).
///
/// Shapes are 16 floats each, one instanced quad per shape:
///   0-1 centre, 2-3 unit axis, 4-5 half length / half width, 6 corner radius,
///   7 glow radius, 8-11 RGBA, 12 glow alpha, 13 sheen, 14 fade, 15 unused.
/// Fill vertices are 6 floats each (x, y, r, g, b, a) as a triangle list.
///
/// Storage is allocated once at the cap and written through pointers, so a
/// frame never allocates and the GPU buffers can't overflow. It's
/// copy-on-write, so copying a builder is safe.
public struct VisualizerMeshBuilder: Sendable {
    public static let shapeStride = 16
    public static let vertexStride = 6
    /// Spline subdivisions per Catmull-Rom segment for the Wave style.
    public static let waveSubdivisions = 3
    /// Colour lookup resolution (per palette; rebuilt only when it changes).
    static let lutSize = 64

    public let maximumShapes: Int
    public let maximumVertices: Int
    /// Primitives skipped because a cap was reached (0 in practice).
    public private(set) var droppedPrimitives = 0
    public private(set) var shapeCount = 0
    public private(set) var vertexCount = 0
    private var storage: MeshStorage
    private var layout = VisualizerLayout()
    private var scratch: [CGPoint] = []
    private var lutPalette: VisualizerPalette?
    private var gradientLUT: [RGBAColor] = []
    private var mirroredLUT: [RGBAColor] = []
    /// `mirroredLUT` as float RGBA, for the per-vertex fill loop.
    private var mirroredVertexLUT: [SIMD4<Float>] = []
    private var ghostScratch: [CGPoint] = []

    /// The current frame's shapes (`shapeCount * shapeStride` floats). Only
    /// valid until the builder is next mutated.
    public var shapes: UnsafeBufferPointer<Float> {
        UnsafeBufferPointer(start: storage.shapes, count: shapeCount * Self.shapeStride)
    }

    /// The current frame's fill vertices (`vertexCount * vertexStride` floats).
    public var vertices: UnsafeBufferPointer<Float> {
        UnsafeBufferPointer(start: storage.vertices, count: vertexCount * Self.vertexStride)
    }

    public init(maximumShapes: Int = 1_024, maximumVertices: Int = 4_096) {
        self.maximumShapes = max(maximumShapes, 0)
        self.maximumVertices = max(maximumVertices - maximumVertices % 3, 0)
        storage = MeshStorage(
            shapeFloats: self.maximumShapes * Self.shapeStride,
            vertexFloats: self.maximumVertices * Self.vertexStride)
    }

    /// Rebuilds both buffers for one frame.
    public mutating func build(
        style: VisualizerStyle, values: [Float], peaks: [Float], size: CGSize,
        beat rawBeat: Float, palette: VisualizerPalette
    ) {
        if !isKnownUniquelyReferenced(&storage) {
            storage = storage.copy()
        }
        shapeCount = 0
        vertexCount = 0
        droppedPrimitives = 0
        let beat = VisualizerGeometry.unit(rawBeat)
        updateLUT(for: palette)
        VisualizerGeometry.build(into: &layout, style: style, values: values, peaks: peaks, size: size, beat: beat)
        guard !layout.isEmpty else { return }
        let layout = self.layout
        switch style {
        case .bars: buildBars(layout, size: size, beat: beat, palette: palette)
        case .mirror: buildMirror(layout, size: size, beat: beat, palette: palette)
        case .wave: buildWave(layout, size: size, beat: beat, palette: palette)
        case .led: buildLED(layout, beat: beat, palette: palette)
        }
    }

    // MARK: Styles

    private mutating func buildBars(_ layout: VisualizerLayout, size: CGSize, beat: Float, palette: VisualizerPalette) {
        for rect in layout.markers {
            addRect(rect, color: mirrored(Double(rect.midX / size.width)), alpha: 0.22)
        }
        for rect in layout.primary {
            addRect(
                rect, color: mirrored(Double(rect.midX / size.width)), alpha: 1,
                glow: 2.5 + 2.5 * beat, glowAlpha: 0.35 + 0.3 * beat, sheen: 0.16 + 0.2 * beat)
        }
    }

    private mutating func buildMirror(_ layout: VisualizerLayout, size: CGSize, beat: Float, palette: VisualizerPalette)
    {
        for rect in layout.secondary {
            // Axis points down: the fade runs from the floor downwards.
            addRect(
                rect, color: mirrored(Double(rect.midX / size.width)), alpha: 0.28,
                fade: 1, pointingDown: true)
        }
        for rect in layout.primary {
            addRect(
                rect, color: mirrored(Double(rect.midX / size.width)), alpha: 1,
                glow: 2 + 2 * beat, glowAlpha: 0.3 + 0.3 * beat, sheen: 0.12 + 0.15 * beat)
        }
        let floorY = min(layout.baseline + 0.5, size.height)
        addSegment(
            from: CGPoint(x: 0, y: floorY), to: CGPoint(x: size.width, y: floorY), halfWidth: 0.25,
            color: RGBAColor(1, 1, 1), alpha: 0.18)
        for rect in layout.markers {
            addRect(rect, color: RGBAColor(1, 1, 1), alpha: 0.9, corner: 0.75, glow: 1.5, glowAlpha: 0.3)
        }
    }

    private mutating func buildWave(_ layout: VisualizerLayout, size: CGSize, beat: Float, palette: VisualizerPalette) {
        let bounds = CGRect(origin: .zero, size: size)
        let baseline = layout.baseline
        let white = RGBAColor(1, 1, 1)

        Self.sample(layout.peakCurve, bounds: bounds, into: &ghostScratch)
        Self.sample(layout.curve, bounds: bounds, into: &scratch)
        let ghost = ghostScratch
        let body = scratch

        addMirroredFill(ghost, baseline: baseline, squash: 1, size: size, palette: palette, solid: nil, alpha: 0.16)
        addMirroredFill(body, baseline: baseline, squash: 1, size: size, palette: palette, solid: nil, alpha: 0.85)
        addMirroredFill(
            body, baseline: baseline, squash: 0.45, size: size, palette: palette, solid: white,
            alpha: 0.22 + 0.25 * beat)

        addMirroredStroke(
            ghost, baseline: baseline, size: size, palette: palette, halfWidth: 0.375, alpha: 0.5,
            glow: 0, glowAlpha: 0)
        addMirroredStroke(
            body, baseline: baseline, size: size, palette: palette, halfWidth: (1 + 0.8 * beat) / 2,
            alpha: 1, glow: 2.5, glowAlpha: 0.35 + 0.3 * beat)
    }

    private mutating func buildLED(_ layout: VisualizerLayout, beat: Float, palette: VisualizerPalette) {
        for rect in layout.secondary {
            addRect(rect, color: RGBAColor(1, 1, 1), alpha: 0.07, corner: 1)
        }
        for (rect, level) in zip(layout.primary, layout.primaryLevels) {
            addRect(
                rect, color: gradient(Double(level)), alpha: 1, corner: 1,
                glow: 2, glowAlpha: 0.25 + 0.25 * beat)
        }
        let peakColor = gradient(1)
        for rect in layout.markers {
            addRect(rect, color: peakColor, alpha: 0.95, corner: 1, glow: 1.5, glowAlpha: 0.35)
        }
    }

    // MARK: Primitive writers

    /// Axis-aligned rounded box; the axis points up (sheen at the top) or
    /// down (reflections fading downwards).
    private mutating func addRect(
        _ rect: CGRect, color: RGBAColor, alpha: Float, corner: Float? = nil,
        glow: Float = 0, glowAlpha: Float = 0, sheen: Float = 0, fade: Float = 0,
        pointingDown: Bool = false
    ) {
        guard rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 else { return }
        let halfLength = Float(rect.height) / 2
        let halfWidth = Float(rect.width) / 2
        appendShape(
            centerX: Float(rect.midX), centerY: Float(rect.midY),
            axisX: 0, axisY: pointingDown ? 1 : -1,
            halfLength: halfLength, halfWidth: halfWidth,
            corner: min(corner ?? min(halfLength, halfWidth), halfLength, halfWidth),
            glow: glow, color: color, alpha: alpha, glowAlpha: glowAlpha, sheen: sheen, fade: fade)
    }

    /// Capsule from `start` to `end` (round caps).
    private mutating func addSegment(
        from start: CGPoint, to end: CGPoint, halfWidth: Float, color: RGBAColor,
        alpha: Float, glow: Float = 0, glowAlpha: Float = 0
    ) {
        let dx = Float(end.x - start.x)
        let dy = Float(end.y - start.y)
        guard dx.isFinite, dy.isFinite, halfWidth.isFinite, halfWidth > 0 else { return }
        let length = (dx * dx + dy * dy).squareRoot()
        let axisX = length > 1e-5 ? dx / length : 1
        let axisY = length > 1e-5 ? dy / length : 0
        appendShape(
            centerX: Float(start.x) + dx / 2, centerY: Float(start.y) + dy / 2,
            axisX: axisX, axisY: axisY,
            halfLength: length / 2 + halfWidth, halfWidth: halfWidth, corner: halfWidth,
            glow: glow, color: color, alpha: alpha, glowAlpha: glowAlpha, sheen: 0, fade: 0)
    }

    private mutating func appendShape(
        centerX: Float, centerY: Float, axisX: Float, axisY: Float,
        halfLength: Float, halfWidth: Float, corner: Float, glow: Float,
        color: RGBAColor, alpha: Float, glowAlpha: Float, sheen: Float, fade: Float
    ) {
        guard shapeCount < maximumShapes else {
            droppedPrimitives += 1
            return
        }
        let out = storage.shapes + shapeCount * Self.shapeStride
        out[0] = centerX
        out[1] = centerY
        out[2] = axisX
        out[3] = axisY
        out[4] = max(halfLength, 0)
        out[5] = max(halfWidth, 0)
        out[6] = max(corner, 0)
        out[7] = Self.unitless(glow)
        out[8] = Float(color.red)
        out[9] = Float(color.green)
        out[10] = Float(color.blue)
        out[11] = Self.unit(Float(color.alpha) * alpha)
        out[12] = Self.unit(glowAlpha)
        out[13] = Self.unit(sheen)
        out[14] = Self.unit(fade)
        out[15] = 0
        shapeCount += 1
    }

    /// Filled band between a contour and its mirror image about `baseline`
    /// (optionally squashed towards the axis), one quad per sample interval.
    /// The hot loop of the Wave style, so it works on locals only.
    private mutating func addMirroredFill(
        _ points: [CGPoint], baseline: CGFloat, squash: CGFloat, size: CGSize,
        palette: VisualizerPalette, solid: RGBAColor?, alpha: Float
    ) {
        guard points.count >= 2 else { return }
        let wanted = points.count - 1
        let quads = min(wanted, max(maximumVertices - vertexCount, 0) / 6)
        droppedPrimitives += wanted - quads
        guard quads > 0 else { return }
        let fixed = solid.map { SIMD4<Float>(Float($0.red), Float($0.green), Float($0.blue), Float($0.alpha)) }
        let alphaScale = SIMD4<Float>(1, 1, 1, alpha)
        let invWidth = 1 / size.width
        var out = storage.vertices + vertexCount * Self.vertexStride
        mirroredVertexLUT.withUnsafeBufferPointer { lut in
            @inline(__always) func color(_ x: CGFloat) -> SIMD4<Float> {
                var c = (fixed ?? lut[Self.lutIndex(Double(x * invWidth))]) * alphaScale
                c.w = Self.unit(c.w)
                return c
            }
            @inline(__always) func emit(_ x: CGFloat, _ y: CGFloat, _ c: SIMD4<Float>) {
                out[0] = Float(x)
                out[1] = Float(y)
                out[2] = c.x
                out[3] = c.y
                out[4] = c.z
                out[5] = c.w
                out += Self.vertexStride
            }
            for index in 0..<quads {
                let a = points[index]
                let b = points[index + 1]
                let topA = baseline + (a.y - baseline) * squash
                let topB = baseline + (b.y - baseline) * squash
                let bottomA = baseline - (a.y - baseline) * squash
                let bottomB = baseline - (b.y - baseline) * squash
                let colorA = color(a.x)
                let colorB = color(b.x)
                emit(a.x, topA, colorA)
                emit(b.x, topB, colorB)
                emit(b.x, bottomB, colorB)
                emit(a.x, topA, colorA)
                emit(b.x, bottomB, colorB)
                emit(a.x, bottomA, colorA)
            }
        }
        vertexCount += quads * 6
    }

    /// Outline of a contour and its mirror image as glowing capsule segments.
    private mutating func addMirroredStroke(
        _ points: [CGPoint], baseline: CGFloat, size: CGSize,
        palette: VisualizerPalette, halfWidth: Float, alpha: Float,
        glow: Float, glowAlpha: Float
    ) {
        guard points.count >= 2 else { return }
        for index in 0..<(points.count - 1) {
            let a = points[index]
            let b = points[index + 1]
            let color = mirrored(Double((a.x + b.x) / 2 / size.width))
            addSegment(
                from: a, to: b, halfWidth: halfWidth, color: color, alpha: alpha, glow: glow, glowAlpha: glowAlpha)
            addSegment(
                from: CGPoint(x: a.x, y: 2 * baseline - a.y), to: CGPoint(x: b.x, y: 2 * baseline - b.y),
                halfWidth: halfWidth, color: color, alpha: alpha, glow: glow, glowAlpha: glowAlpha)
        }
    }

    /// Samples the Catmull-Rom spline through `points` into `output`.
    /// Same maths as `VisualizerGeometry.catmullRomSegments` (tension 0.5),
    /// done inline so no segment array is allocated per frame.
    private static func sample(_ points: [CGPoint], bounds: CGRect, into output: inout [CGPoint]) {
        output.removeAll(keepingCapacity: true)
        guard let first = points.first else { return }
        output.append(first)
        guard points.count >= 2 else { return }
        let k: CGFloat = 0.5 / 3
        let steps = Self.waveSubdivisions
        let last = points.count - 1
        for i in 0..<last {
            let p0 = points[max(i - 1, 0)]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = points[min(i + 2, last)]
            let c1 = VisualizerGeometry.clamp(
                CGPoint(x: p1.x + (p2.x - p0.x) * k, y: p1.y + (p2.y - p0.y) * k), in: bounds)
            let c2 = VisualizerGeometry.clamp(
                CGPoint(x: p2.x - (p3.x - p1.x) * k, y: p2.y - (p3.y - p1.y) * k), in: bounds)
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                let u = 1 - t
                let x = u * u * u * p1.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * p2.x
                let y = u * u * u * p1.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * p2.y
                output.append(
                    CGPoint(
                        x: min(max(x, bounds.minX), bounds.maxX),
                        y: min(max(y, bounds.minY), bounds.maxY)))
            }
        }
    }

    // MARK: Colour lookup

    private mutating func updateLUT(for palette: VisualizerPalette) {
        guard palette != lutPalette else { return }
        lutPalette = palette
        let n = Self.lutSize
        gradientLUT.removeAll(keepingCapacity: true)
        mirroredLUT.removeAll(keepingCapacity: true)
        mirroredVertexLUT.removeAll(keepingCapacity: true)
        for i in 0..<n {
            let t = Double(i) / Double(n - 1)
            gradientLUT.append(palette.color(at: t))
            let mirrored = palette.mirroredColor(atHorizontal: t)
            mirroredLUT.append(mirrored)
            mirroredVertexLUT.append(
                SIMD4(
                    Float(mirrored.red), Float(mirrored.green),
                    Float(mirrored.blue), Float(mirrored.alpha)))
        }
    }

    /// Gradient colour at `position` in `[0, 1]` (LUT, NaN-safe).
    @inline(__always)
    private func gradient(_ position: Double) -> RGBAColor {
        gradientLUT[Self.lutIndex(position)]
    }

    /// Mirror-symmetric colour for a horizontal fraction (LUT, NaN-safe).
    @inline(__always)
    private func mirrored(_ x: Double) -> RGBAColor {
        mirroredLUT[Self.lutIndex(x)]
    }

    @inline(__always)
    private static func lutIndex(_ t: Double) -> Int {
        guard t.isFinite else { return 0 }
        return Int((min(max(t, 0), 1) * Double(lutSize - 1)).rounded())
    }

    @inline(__always)
    private static func unit(_ value: Float) -> Float {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    @inline(__always)
    private static func unitless(_ value: Float) -> Float {
        value.isFinite ? min(max(value, 0), 64) : 0
    }
}

/// Raw float storage for `VisualizerMeshBuilder` (allocated once, freed on
/// deinit). Only mutated through a uniquely referenced builder, hence
/// `@unchecked Sendable` (the same contract as Array's buffer).
private final class MeshStorage: @unchecked Sendable {
    let shapes: UnsafeMutablePointer<Float>
    let vertices: UnsafeMutablePointer<Float>
    let shapeFloats: Int
    let vertexFloats: Int

    init(shapeFloats: Int, vertexFloats: Int) {
        self.shapeFloats = max(shapeFloats, 1)
        self.vertexFloats = max(vertexFloats, 1)
        shapes = .allocate(capacity: self.shapeFloats)
        shapes.initialize(repeating: 0, count: self.shapeFloats)
        vertices = .allocate(capacity: self.vertexFloats)
        vertices.initialize(repeating: 0, count: self.vertexFloats)
    }

    func copy() -> MeshStorage {
        let clone = MeshStorage(shapeFloats: shapeFloats, vertexFloats: vertexFloats)
        clone.shapes.update(from: shapes, count: shapeFloats)
        clone.vertices.update(from: vertices, count: vertexFloats)
        return clone
    }

    deinit {
        shapes.deallocate()
        vertices.deallocate()
    }
}

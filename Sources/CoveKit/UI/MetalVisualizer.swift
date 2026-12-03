import AppKit
import CoveCore
import Metal
import MetalKit
import SwiftUI

/// Shader source, compiled at launch with `makeLibrary(source:)` because the
/// Command Line Tools don't ship the `metal` compiler.
///
/// `cove_shape_*` draws instanced rounded boxes from a signed distance field
/// (anti-aliasing, glow, sheen and fade in one pass; layout in
/// `VisualizerMeshBuilder`). `cove_fill_*` is a plain triangle list for the
/// Wave fills. Output is premultiplied alpha.
enum VisualizerShaders {
    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct Uniforms {
            float2 viewport;
            float scale;
            float reserved;
        };

        struct ShapeOut {
            float4 position [[position]];
            float2 local;
            float2 halfSize;
            float corner;
            float glow;
            float4 color;
            float glowAlpha;
            float sheen;
            float fade;
        };

        vertex ShapeOut cove_shape_vertex(uint vid [[vertex_id]],
                                        uint iid [[instance_id]],
                                        const device float *shapes [[buffer(0)]],
                                        constant Uniforms &u [[buffer(1)]]) {
            const device float *s = shapes + iid * 16;
            float2 center = float2(s[0], s[1]);
            float2 axis = float2(s[2], s[3]);
            float2 halfSize = float2(s[4], s[5]);
            float glow = s[7];
            float pad = glow + 1.5 / max(u.scale, 1.0);
            float2 cornerSign = float2((vid & 1u) ? 1.0 : -1.0, (vid & 2u) ? 1.0 : -1.0);
            float2 local = cornerSign * (halfSize + pad);
            float2 perpendicular = float2(-axis.y, axis.x);
            float2 world = center + axis * local.x + perpendicular * local.y;

            ShapeOut out;
            out.position = float4(world.x / u.viewport.x * 2.0 - 1.0,
                                  1.0 - world.y / u.viewport.y * 2.0,
                                  0.0, 1.0);
            out.local = local;
            out.halfSize = halfSize;
            out.corner = min(s[6], min(halfSize.x, halfSize.y));
            out.glow = glow;
            out.color = float4(s[8], s[9], s[10], s[11]);
            out.glowAlpha = s[12];
            out.sheen = s[13];
            out.fade = s[14];
            return out;
        }

        fragment float4 cove_shape_fragment(ShapeOut in [[stage_in]]) {
            float2 q = abs(in.local) - in.halfSize + in.corner;
            float d = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - in.corner;
            float aa = max(fwidth(d), 0.0001);
            float fill = 1.0 - smoothstep(-0.5 * aa, 0.5 * aa, d);

            float glow = 0.0;
            if (in.glow > 0.0) {
                float t = saturate(1.0 - max(d, 0.0) / in.glow);
                glow = in.glowAlpha * t * t;
            }

            // 0 at the start of the axis, 1 at its end (top of a bar).
            float along = saturate(in.local.x / max(in.halfSize.x, 0.0001) * 0.5 + 0.5);
            float3 rgb = mix(in.color.rgb, float3(1.0), in.sheen * smoothstep(0.35, 1.0, along));
            float alpha = in.color.a * fill * (1.0 - in.fade * along);
            float glowAlpha = glow * (1.0 - alpha);
            float total = alpha + glowAlpha;
            if (total <= 0.0005) {
                discard_fragment();
            }
            return float4(rgb * alpha + in.color.rgb * glowAlpha, total);
        }

        struct FillOut {
            float4 position [[position]];
            float4 color;
        };

        vertex FillOut cove_fill_vertex(uint vid [[vertex_id]],
                                      const device float *vertices [[buffer(0)]],
                                      constant Uniforms &u [[buffer(1)]]) {
            const device float *v = vertices + vid * 6;
            FillOut out;
            out.position = float4(v[0] / u.viewport.x * 2.0 - 1.0,
                                  1.0 - v[1] / u.viewport.y * 2.0,
                                  0.0, 1.0);
            out.color = float4(v[2], v[3], v[4], v[5]);
            return out;
        }

        fragment float4 cove_fill_fragment(FillOut in [[stage_in]]) {
            return float4(in.color.rgb * in.color.a, in.color.a);
        }
        """
}

/// Device, queue and pipelines, created once and shared by every Metal
/// visualizer view. `nil` (-> Canvas fallback) if Metal is unavailable or the
/// shaders fail to compile.
@MainActor
final class MetalVisualizerResources {
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let shapePipeline: any MTLRenderPipelineState
    let fillPipeline: any MTLRenderPipelineState

    /// Created lazily on first use; a failure is remembered (no retry storm).
    static let shared: MetalVisualizerResources? = MetalVisualizerResources()

    /// Set when initialisation failed (shown in the debug overlay).
    private(set) static var failureReason: String?

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            Self.failureReason = "no Metal device"
            return nil
        }
        guard let queue = device.makeCommandQueue() else {
            Self.failureReason = "no command queue"
            return nil
        }
        queue.label = "Cove.visualizer"
        do {
            let options = MTLCompileOptions()
            options.fastMathEnabled = true
            let library = try device.makeLibrary(source: VisualizerShaders.source, options: options)
            func pipeline(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: vertex)
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                let attachment = descriptor.colorAttachments[0]
                attachment?.pixelFormat = Self.pixelFormat
                attachment?.isBlendingEnabled = true
                attachment?.rgbBlendOperation = .add
                attachment?.alphaBlendOperation = .add
                attachment?.sourceRGBBlendFactor = .one
                attachment?.sourceAlphaBlendFactor = .one
                attachment?.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            shapePipeline = try pipeline("cove_shape_vertex", "cove_shape_fragment")
            fillPipeline = try pipeline("cove_fill_vertex", "cove_fill_fragment")
        } catch {
            Self.failureReason = "shader setup failed: \(error.localizedDescription)"
            return nil
        }
        self.device = device
        self.queue = queue
    }
}

/// Draws the expanded visualizer with Metal.
///
/// Reads `SpectrumFrame` directly on each tick (no SwiftUI invalidation),
/// paces itself with `preferredFramesPerSecond` and pauses when idle. Buffers
/// are triple-buffered; if the GPU falls three frames behind we skip a frame
/// rather than block the main thread. `hitTest` returns nil so the SwiftUI
/// gestures on the container still work.
@MainActor
final class MetalVisualizerNSView: MTKView {
    private static let maximumShapes = 1_024
    private static let maximumVertices = 4_096
    private static let framesInFlight = 3

    private let resources: MetalVisualizerResources
    private var shapeBuffers: [any MTLBuffer] = []
    private var vertexBuffers: [any MTLBuffer] = []
    private var bufferIndex = 0
    private let inFlight = DispatchSemaphore(value: MetalVisualizerNSView.framesInFlight)
    private var mesh = VisualizerMeshBuilder(
        maximumShapes: MetalVisualizerNSView.maximumShapes,
        maximumVertices: MetalVisualizerNSView.maximumVertices)
    private var blender = PaletteBlender(palette: VisualizerTheme.aurora.palette)
    private var lastFrameTime: TimeInterval = 0

    var spectrum: SpectrumFrame?
    weak var meter: FrameRateMeter?
    var style: VisualizerStyle = .bars {
        didSet { if style != oldValue { redrawIfPaused() } }
    }
    /// Multiplier for beat-driven effects (0 with Reduce Motion).
    var beatScale: Float = 1

    /// The expanded panel is rebuilt on every hover, and building a fresh
    /// MTKView each time (six buffers, mesh scratch space, a new CAMetalLayer)
    /// cost a visible hitch and memory churn on open. Views are kept and
    /// handed back whenever they're off screen. Two, because reopening while
    /// the closing panel is still fading out needs a second one; with only
    /// one kept, every quick close-and-reopen built a new view.
    private static var pool: [MetalVisualizerNSView] = []
    private static let poolLimit = 2

    static func reusable(resources: MetalVisualizerResources) -> MetalVisualizerNSView? {
        if let view = pool.first(where: { $0.superview == nil && $0.owner == nil }) { return view }
        if let view = pool.first(where: { $0.superview == nil }) { return view }
        guard let view = MetalVisualizerNSView(resources: resources) else { return nil }
        if pool.count < poolLimit { pool.append(view) }
        return view
    }

    init?(resources: MetalVisualizerResources) {
        self.resources = resources
        super.init(frame: .zero, device: resources.device)
        for index in 0..<Self.framesInFlight {
            guard
                let shapes = resources.device.makeBuffer(
                    length: Self.maximumShapes * VisualizerMeshBuilder.shapeStride * 4,
                    options: .storageModeShared),
                let vertices = resources.device.makeBuffer(
                    length: Self.maximumVertices * VisualizerMeshBuilder.vertexStride * 4,
                    options: .storageModeShared)
            else { return nil }
            shapes.label = "Cove.shapes.\(index)"
            vertices.label = "Cove.vertices.\(index)"
            shapeBuffers.append(shapes)
            vertexBuffers.append(vertices)
        }
        colorPixelFormat = MetalVisualizerResources.pixelFormat
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        framebufferOnly = true
        sampleCount = 1
        enableSetNeedsDisplay = false
        autoResizeDrawable = true
        isPaused = true
        preferredFramesPerSecond = Int(RenderPacer.fullRate)
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer?.isOpaque = false
    }

    /// Only ever created in code (`MetalVisualizerView.makeNSView`); there
    /// is no nib or storyboard in this app that could decode one.
    required init(coder: NSCoder) {
        preconditionFailure("MetalVisualizerNSView is created in code only")
    }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var acceptsFirstResponder: Bool { false }

    /// Sets the pacing: 0 pauses the display link entirely.
    func setFrameRate(_ rate: Double) {
        if rate <= 0 || !rate.isFinite {
            if !isPaused {
                isPaused = true
                blender.snap()
                redrawIfPaused()
            }
        } else {
            let fps = max(Int(rate.rounded()), 1)
            if preferredFramesPerSecond != fps { preferredFramesPerSecond = fps }
            if isPaused {
                lastFrameTime = 0
                isPaused = false
            }
        }
    }

    func setPalette(_ palette: VisualizerPalette) {
        guard palette != blender.target else { return }
        blender.retarget(palette)
        if isPaused {
            blender.snap()
            redrawIfPaused()
        }
    }

    /// While paused, property changes (style, palette, resize) need one
    /// explicit frame.
    private func redrawIfPaused() {
        guard isPaused, window != nil, bounds.width >= 1, bounds.height >= 1 else { return }
        draw()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        redrawIfPaused()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redrawIfPaused()
    }

    /// A reused view comes back paused: show the current frame right away.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        redrawIfPaused()
    }

    /// The representable currently showing this view. Pooled views change
    /// hands, and SwiftUI can dismantle the old panel after the new one has
    /// already taken the view; only the current owner may park it.
    weak var owner: AnyObject?

    /// Off screen: stop the display link and give the drawables back.
    /// Buffers stay, so the next open doesn't reallocate them.
    func park() {
        isPaused = true
        lastFrameTime = 0
        releaseDrawables()
    }

    override func draw(_ dirtyRect: NSRect) {
        renderFrame()
    }

    private func renderFrame() {
        let size = bounds.size
        guard let spectrum, size.width >= 1, size.height >= 1 else { return }
        // Never block the main thread on the GPU: skip if 3 frames are queued.
        guard inFlight.wait(timeout: .now()) == .success else { return }
        guard let pass = currentRenderPassDescriptor,
            let drawable = currentDrawable,
            let commandBuffer = resources.queue.makeCommandBuffer()
        else {
            inFlight.signal()
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let deltaTime = lastFrameTime > 0 ? min(max(now - lastFrameTime, 0), 0.1) : 1.0 / 60
        lastFrameTime = now
        meter?.markFrame(at: Date())

        let palette = blender.advance(deltaTime: deltaTime)
        mesh.build(
            style: style, values: spectrum.bars, peaks: spectrum.peaks, size: size,
            beat: spectrum.beat * beatScale, palette: palette)

        let shapeBuffer = shapeBuffers[bufferIndex]
        let vertexBuffer = vertexBuffers[bufferIndex]
        bufferIndex = (bufferIndex + 1) % Self.framesInFlight
        let shapeCount = mesh.shapeCount
        let vertexCount = mesh.vertexCount
        shapeBuffer.upload(mesh.shapes)
        vertexBuffer.upload(mesh.vertices)

        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clearColor
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            inFlight.signal()
            return
        }
        // SIMD value on the stack (no per-frame allocation); matches the
        // shader's `Uniforms` (float2 viewport, float scale, float reserved).
        var uniforms = SIMD4<Float>(
            Float(size.width), Float(size.height),
            Float(window?.backingScaleFactor ?? 2), 0)
        let uniformLength = MemoryLayout<SIMD4<Float>>.size
        if vertexCount > 0 {
            encoder.setRenderPipelineState(resources.fillPipeline)
            encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: uniformLength, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
        }
        if shapeCount > 0 {
            encoder.setRenderPipelineState(resources.shapePipeline)
            encoder.setVertexBuffer(shapeBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: uniformLength, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: shapeCount)
        }
        encoder.endEncoding()
        commandBuffer.present(drawable)
        // Explicitly @Sendable: runs on a Metal completion thread, so it must
        // not inherit the main actor's isolation (no runtime executor check).
        let semaphore = inFlight
        commandBuffer.addCompletedHandler { @Sendable _ in
            semaphore.signal()
        }
        commandBuffer.commit()
    }
}

/// SwiftUI wrapper for the Metal visualizer.
struct MetalVisualizerView: NSViewRepresentable {
    let resources: MetalVisualizerResources
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter?
    let style: VisualizerStyle
    let palette: VisualizerPalette
    let frameRate: Double
    let beatScale: Float

    func makeNSView(context: Context) -> NSView {
        guard let view = MetalVisualizerNSView.reusable(resources: resources) else {
            // Buffer allocation failed: an empty, transparent view.
            return NSView(frame: .zero)
        }
        view.owner = context.coordinator
        configure(view)
        return view
    }

    /// Identity token for `MetalVisualizerNSView.owner`.
    final class Coordinator {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? MetalVisualizerNSView else { return }
        configure(view)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        guard let view = nsView as? MetalVisualizerNSView, view.owner === coordinator else { return }
        view.owner = nil
        view.park()
    }

    private func configure(_ view: MetalVisualizerNSView) {
        view.spectrum = spectrum
        view.meter = meter
        view.beatScale = beatScale
        view.style = style
        view.setPalette(palette)
        view.setFrameRate(frameRate)
    }
}

/// The expanded visualizer: Metal when available, otherwise the SwiftUI
/// Canvas renderer (identical geometry, CPU rasterised).
struct VisualizerSurface: View {
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter?
    let style: VisualizerStyle
    let palette: VisualizerPalette
    let frameRate: Double
    let beatScale: Float

    var body: some View {
        if let resources = MetalVisualizerResources.shared {
            MetalVisualizerView(
                resources: resources, spectrum: spectrum, meter: meter, style: style,
                palette: palette, frameRate: frameRate, beatScale: beatScale)
        } else {
            VisualizerView(
                spectrum: spectrum, meter: meter, style: style, theme: palette,
                frameRate: frameRate, beatScale: beatScale)
        }
    }
}

/// `Cove --self-test`: proves on the actual Mac that the runtime-compiled
/// shaders build, both pipelines are valid and every style renders visible
/// pixels - without opening a window. Used by `verify.sh` and CI.
@MainActor
enum MetalVisualizerSelfTest {
    static func run() -> (passed: Bool, report: String) {
        guard let resources = MetalVisualizerResources.shared else {
            return (
                false,
                "Metal unavailable: \(MetalVisualizerResources.failureReason ?? "unknown") (Canvas fallback would be used)"
            )
        }
        let width = 360
        let height = 92
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: MetalVisualizerResources.pixelFormat,
            width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = resources.device.hasUnifiedMemory ? .shared : .managed
        guard let texture = resources.device.makeTexture(descriptor: descriptor) else {
            return (false, "could not allocate a \(width)×\(height) render target")
        }
        var lines = ["device: \(resources.device.name)"]
        var passed = true
        var mesh = VisualizerMeshBuilder(maximumShapes: 1_024, maximumVertices: 4_096)
        let values = (0..<SpectrumFrame.barCount).map { Float(0.25 + 0.7 * abs(sin(Double($0) * 0.37))) }
        let palette = VisualizerTheme.aurora.palette
        for style in VisualizerStyle.allCases {
            mesh.build(
                style: style, values: values, peaks: values.map { min($0 + 0.08, 1) },
                size: CGSize(width: width, height: height), beat: 0.5, palette: palette)
            let lit = render(mesh: mesh, into: texture, resources: resources)
            let ok = lit > 0
            passed = passed && ok
            lines.append(
                "\(style.displayName): \(mesh.shapeCount) shapes, \(mesh.vertexCount) vertices, "
                    + "\(lit) lit pixels \(ok ? "✓" : "✗ (nothing drawn)")")
        }
        return (passed, lines.joined(separator: "\n"))
    }

    /// Renders one frame offscreen and counts pixels with non-zero alpha.
    private static func render(
        mesh: VisualizerMeshBuilder, into texture: any MTLTexture,
        resources: MetalVisualizerResources
    ) -> Int {
        let device = resources.device
        let shapeBytes = max(mesh.shapes.count, 1) * MemoryLayout<Float>.stride
        let vertexBytes = max(mesh.vertices.count, 1) * MemoryLayout<Float>.stride
        guard let shapeBuffer = device.makeBuffer(length: shapeBytes, options: .storageModeShared),
            let vertexBuffer = device.makeBuffer(length: vertexBytes, options: .storageModeShared),
            let commandBuffer = resources.queue.makeCommandBuffer()
        else { return 0 }
        shapeBuffer.upload(mesh.shapes)
        vertexBuffer.upload(mesh.vertices)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return 0 }
        var uniforms = SIMD4<Float>(Float(texture.width), Float(texture.height), 1, 0)
        let uniformLength = MemoryLayout<SIMD4<Float>>.size
        if mesh.vertexCount > 0 {
            encoder.setRenderPipelineState(resources.fillPipeline)
            encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: uniformLength, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.vertexCount)
        }
        if mesh.shapeCount > 0 {
            encoder.setRenderPipelineState(resources.shapePipeline)
            encoder.setVertexBuffer(shapeBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: uniformLength, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: mesh.shapeCount)
        }
        encoder.endEncoding()
        if texture.storageMode == .managed, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()  // self-test only: never on the live path
        guard commandBuffer.status == .completed else { return 0 }

        let bytesPerRow = texture.width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(
                base, bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        var lit = 0
        var index = 3  // BGRA: alpha is byte 3
        while index < pixels.count {
            if pixels[index] > 8 { lit += 1 }
            index += 4
        }
        return lit
    }
}

extension MTLBuffer {
    /// Copies the floats in (clipped to the buffer length).
    fileprivate func upload(_ floats: UnsafeBufferPointer<Float>) {
        let bytes = UnsafeRawBufferPointer(floats)
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        contents().copyMemory(from: base, byteCount: min(bytes.count, length))
    }
}

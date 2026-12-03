import Foundation
import Testing

@testable import CoveCore

// Tests for the Metal visualizer mesh: valid buffers for every style and size.
extension CoveSuite {
    /// The Metal renderer's CPU side: every style x size x value pattern x
    /// palette must yield finite, bounded, capacity-safe GPU buffers.
    struct MeshTests {
        private struct Rng {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
            mutating func unit() -> Float { Float(next() % 1_000_001) / 1_000_000 }
        }

        static let sizes: [CGSize] = [
            CGSize(width: 1, height: 1), CGSize(width: 40, height: 12), CGSize(width: 180, height: 46),
            CGSize(width: 263.5, height: 46), CGSize(width: 320, height: 46), CGSize(width: 640, height: 120),
            CGSize(width: 2_000, height: 300),
        ]

        static func patterns() -> [[Float]] {
            var rng = Rng(state: 42)
            let n = 40
            return [
                Array(repeating: 0, count: n),
                Array(repeating: 1, count: n),
                (0..<n).map { Float($0) / Float(n - 1) },
                (0..<n).map { $0 % 2 == 0 ? 1 : 0 },
                (0..<n).map { _ in rng.unit() },
                (0..<n).map { $0 % 5 == 0 ? Float.nan : ($0 % 7 == 0 ? Float.infinity : -0.5) },
                [0.7],
            ]
        }

        static var palettes: [VisualizerPalette] {
            VisualizerTheme.allCases.map(\.palette) + [
                VisualizerPalette(stops: []), VisualizerPalette(stops: [RGBAColor(1, 0, 0)]),
            ]
        }

        /// First problem found in the buffers, or nil. (Plain checks with one
        /// XCTAssert per build: the combination sweep covers millions of values.)
        static func problem(in builder: VisualizerMeshBuilder, size: CGSize) -> String? {
            let shapes = builder.shapes
            let vertices = builder.vertices
            guard shapes.count % VisualizerMeshBuilder.shapeStride == 0 else { return "ragged shape buffer" }
            guard vertices.count % VisualizerMeshBuilder.vertexStride == 0 else { return "ragged vertex buffer" }
            guard builder.vertexCount % 3 == 0 else { return "partial triangle" }
            guard builder.shapeCount <= builder.maximumShapes else { return "shape cap exceeded" }
            guard builder.vertexCount <= builder.maximumVertices else { return "vertex cap exceeded" }
            let slack: Float = 0.01
            let w = Float(size.width)
            let h = Float(size.height)
            for i in 0..<builder.shapeCount {
                let b = i * 16
                for c in 0..<16 where !shapes[b + c].isFinite { return "non-finite shape \(i) field \(c)" }
                if shapes[b] < -slack || shapes[b] > w + slack || shapes[b + 1] < -slack || shapes[b + 1] > h + slack {
                    return "shape \(i) centre outside view: \(shapes[b]), \(shapes[b + 1])"
                }
                let axisLength = shapes[b + 2] * shapes[b + 2] + shapes[b + 3] * shapes[b + 3]
                if abs(axisLength - 1) > 1e-3 { return "shape \(i) axis not unit" }
                if shapes[b + 4] < 0 || shapes[b + 5] <= 0 { return "shape \(i) bad extents" }
                if shapes[b + 6] > min(shapes[b + 4], shapes[b + 5]) + 1e-4 { return "shape \(i) corner too large" }
                if !(0...64).contains(shapes[b + 7]) { return "shape \(i) glow radius" }
                for c in 8...14 where !(0...1).contains(shapes[b + c]) { return "shape \(i) channel \(c) out of range" }
            }
            for i in 0..<builder.vertexCount {
                let b = i * 6
                for c in 0..<6 where !vertices[b + c].isFinite { return "non-finite vertex \(i)" }
                if vertices[b] < -slack || vertices[b] > w + slack || vertices[b + 1] < -slack
                    || vertices[b + 1] > h + slack
                {
                    return "vertex \(i) outside view"
                }
                for c in 2...5 where !(0...1).contains(vertices[b + c]) { return "vertex \(i) colour out of range" }
            }
            return nil
        }

        private func assertValid(
            _ builder: VisualizerMeshBuilder, size: CGSize, context: String,
            file: StaticString = #filePath, line: UInt = #line
        ) {
            let issue = Self.problem(in: builder, size: size)
            XCTAssertNil(issue, "\(context): \(issue ?? "")", file: file, line: line)
        }

        @Test func testEveryCombinationProducesValidBuffers() {
            var builder = VisualizerMeshBuilder()
            var combinations = 0
            for style in VisualizerStyle.allCases {
                for size in Self.sizes {
                    for (p, values) in Self.patterns().enumerated() {
                        for beat: Float in [0, 0.5, 1, .nan, 7] {
                            for (q, palette) in Self.palettes.enumerated() {
                                builder.build(
                                    style: style, values: values, peaks: values.map { $0 * 1.2 },
                                    size: size, beat: beat, palette: palette)
                                assertValid(
                                    builder, size: size, context: "\(style) \(size) p\(p) beat \(beat) palette \(q)")
                                XCTAssertEqual(builder.droppedPrimitives, 0, "default caps suffice: \(style) \(size)")
                                combinations += 1
                            }
                        }
                    }
                }
            }
            print("[combo] mesh combinations validated: \(combinations)")
            XCTAssertEqual(
                combinations, VisualizerStyle.allCases.count * Self.sizes.count * 7 * 5 * Self.palettes.count)
        }

        @Test func testEveryStyleDrawsSomethingAtTypicalSize() {
            var builder = VisualizerMeshBuilder()
            let values = (0..<40).map { Float($0 % 9) / 8 }
            for style in VisualizerStyle.allCases {
                builder.build(
                    style: style, values: values, peaks: values, size: CGSize(width: 300, height: 46),
                    beat: 0.6, palette: VisualizerTheme.aurora.palette)
                XCTAssertGreaterThan(builder.shapeCount, 0, "\(style) has shapes")
                if style == .wave {
                    XCTAssertGreaterThan(builder.vertexCount, 0, "wave has filled bodies")
                } else {
                    XCTAssertEqual(builder.vertexCount, 0, "\(style) uses shapes only")
                }
            }
        }

        @Test func testBarsUseOneInstancePerBarWithGlowAndSheen() {
            var builder = VisualizerMeshBuilder()
            let values = [Float](repeating: 0.5, count: 40)
            builder.build(
                style: .bars, values: values, peaks: values, size: CGSize(width: 320, height: 46),
                beat: 1, palette: VisualizerTheme.neon.palette)
            XCTAssertEqual(builder.shapeCount, 40, "glow + body + sheen fused into one instance per bar")
            let first = Array(builder.shapes[0..<16])
            XCTAssertEqual(first[3], -1, "axis points up (sheen at the top)")
            XCTAssertEqual(first[7], 5, accuracy: 1e-5, "glow grows on the beat")
            XCTAssertEqual(first[13], 0.36, accuracy: 1e-5, "sheen grows on the beat")
        }

        @Test func testCentreBarsGetBassColourAndEdgesTrebleColour() {
            var builder = VisualizerMeshBuilder()
            let palette = VisualizerPalette(stops: [RGBAColor(1, 0, 0), RGBAColor(0, 0, 1)])
            let values = [Float](repeating: 0.5, count: 40)
            builder.build(
                style: .bars, values: values, peaks: [], size: CGSize(width: 400, height: 40), beat: 0, palette: palette
            )
            let edge = Array(builder.shapes[0..<16])
            let centre = Array(builder.shapes[(20 * 16)..<(21 * 16)])
            XCTAssertGreaterThan(edge[10], 0.9, "edge is treble (blue)")
            XCTAssertGreaterThan(centre[8], 0.9, "centre is bass (red)")
        }

        @Test func testCapsAreRespectedAndCounted() {
            var builder = VisualizerMeshBuilder(maximumShapes: 10, maximumVertices: 13)
            XCTAssertEqual(builder.maximumVertices, 12, "rounded down to whole triangles")
            let values = [Float](repeating: 1, count: 40)
            for style in VisualizerStyle.allCases {
                builder.build(
                    style: style, values: values, peaks: values, size: CGSize(width: 320, height: 46),
                    beat: 1, palette: VisualizerTheme.prism.palette)
                assertValid(builder, size: CGSize(width: 320, height: 46), context: "capped \(style)")
                XCTAssertLessThanOrEqual(builder.shapeCount, 10)
                XCTAssertGreaterThan(builder.droppedPrimitives, 0, "\(style) overflow is reported")
            }
            var empty = VisualizerMeshBuilder(maximumShapes: -5, maximumVertices: -1)
            empty.build(
                style: .wave, values: values, peaks: values, size: CGSize(width: 100, height: 20),
                beat: 0, palette: VisualizerTheme.aurora.palette)
            XCTAssertEqual(empty.shapeCount, 0)
            XCTAssertEqual(empty.vertexCount, 0)
        }

        @Test func testBuffersStopGrowingAfterWarmUp() {
            var builder = VisualizerMeshBuilder()
            var rng = Rng(state: 7)
            let size = CGSize(width: 300, height: 46)
            func frame() {
                for style in VisualizerStyle.allCases {
                    let values = (0..<40).map { _ in rng.unit() }
                    builder.build(
                        style: style, values: values, peaks: values, size: size,
                        beat: rng.unit(), palette: VisualizerTheme.sunset.palette)
                }
            }
            for _ in 0..<20 { frame() }
            let shapeBase = builder.shapes.baseAddress
            let vertexBase = builder.vertices.baseAddress
            for _ in 0..<2_000 { frame() }
            XCTAssertEqual(builder.shapes.baseAddress, shapeBase, "no reallocation in steady state")
            XCTAssertEqual(builder.vertices.baseAddress, vertexBase, "no reallocation in steady state")
        }

        @Test func testDegenerateSizesYieldEmptyBuffers() {
            var builder = VisualizerMeshBuilder()
            for size in [
                CGSize.zero, CGSize(width: -10, height: 40), CGSize(width: CGFloat.nan, height: 40),
                CGSize(width: CGFloat.infinity, height: 40), CGSize(width: 0.5, height: 0.5),
            ] {
                for style in VisualizerStyle.allCases {
                    builder.build(
                        style: style, values: [0.5, 0.6], peaks: [], size: size, beat: 0,
                        palette: VisualizerTheme.aurora.palette)
                    XCTAssertEqual(builder.shapeCount, 0, "\(style) \(size)")
                    XCTAssertEqual(builder.vertexCount, 0, "\(style) \(size)")
                }
            }
            builder.build(
                style: .bars, values: [], peaks: [], size: CGSize(width: 100, height: 20), beat: 0,
                palette: VisualizerTheme.aurora.palette)
            XCTAssertEqual(builder.shapeCount, 0)
        }

        /// ThreadSanitizer and AddressSanitizer instrument every memory
        /// access (~3–5x slower on tight mesh loops); keep the 2 ms budget
        /// for uninstrumented runs and allow up to 8 ms under sanitizers.
        private static var runningUnderSanitizer: Bool {
            guard let handle = dlopen(nil, RTLD_NOW) else { return false }
            return dlsym(handle, "__tsan_init") != nil || dlsym(handle, "__asan_init") != nil
        }

        @Test func testMeshBuildCostFitsTheFrameBudget() {
            var builder = VisualizerMeshBuilder()
            var rng = Rng(state: 99)
            let size = CGSize(width: 300, height: 46)
            let budgetMs = Self.runningUnderSanitizer ? 8.0 : 2.0
            for style in VisualizerStyle.allCases {
                var durations: [Double] = []
                durations.reserveCapacity(600)
                for _ in 0..<600 {
                    let values = (0..<40).map { _ in rng.unit() }
                    let start = DispatchTime.now().uptimeNanoseconds
                    builder.build(
                        style: style, values: values, peaks: values, size: size, beat: rng.unit(),
                        palette: VisualizerTheme.aurora.palette)
                    durations.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                }
                durations.sort()
                let p50 = durations[durations.count / 2]
                let p99 = durations[durations.count * 99 / 100]
                print(
                    String(
                        format: "[mesh] %@: p50 %.3f ms, p99 %.3f ms, %d shapes, %d vertices",
                        style.rawValue, p50, p99, builder.shapeCount, builder.vertexCount))
                XCTAssertLessThan(p50, budgetMs, "\(style) mesh build is far below the 16.6 ms frame budget")
            }
        }
    }
}

extension CoveSuite.MeshTests {
    @Test func testCopiedBuilderDoesNotShareStorage() {
        var original = VisualizerMeshBuilder()
        let values = [Float](repeating: 0.5, count: 40)
        original.build(
            style: .bars, values: values, peaks: values, size: CGSize(width: 200, height: 40),
            beat: 0, palette: VisualizerTheme.aurora.palette)
        let snapshot = Array(original.shapes)
        var copy = original
        copy.build(
            style: .wave, values: values.map { $0 / 2 }, peaks: values, size: CGSize(width: 90, height: 20),
            beat: 1, palette: VisualizerTheme.ember.palette)
        XCTAssertEqual(Array(original.shapes), snapshot, "building into a copy must not touch the original")
        XCTAssertNotEqual(copy.shapes.baseAddress, original.shapes.baseAddress)
    }
}

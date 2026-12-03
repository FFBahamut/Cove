import Foundation
import Testing

@testable import CoveCore

// Tests for visualizer geometry: bars, peaks, LED segments and mirror caps.
extension CoveSuite {
    /// Exhaustive combinations: every style x size x value pattern x bar count
    /// must produce finite geometry inside the view, with the expected counts.
    struct VisualizerTests {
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
            CGSize(width: 0, height: 0), CGSize(width: 1, height: 1), CGSize(width: 0.5, height: 10),
            CGSize(width: 290, height: 46), CGSize(width: 312.5, height: 46.25), CGSize(width: 500, height: 200),
            CGSize(width: 40, height: 400), CGSize(width: 3, height: 3),
            CGSize(width: CGFloat.infinity, height: 46), CGSize(width: CGFloat.nan, height: 46),
            CGSize(width: -10, height: 46),
        ]
        static let counts = [1, 2, 7, 40, 64]

        static func patterns(count n: Int) -> [(String, [Float])] {
            var result: [(String, [Float])] = [
                ("zeros", Array(repeating: 0, count: n)),
                ("ones", Array(repeating: 1, count: n)),
                ("ramp", (0..<n).map { Float($0) / Float(max(n - 1, 1)) }),
                ("alternating", (0..<n).map { $0 % 2 == 0 ? 1 : 0 }),
                ("nonFinite", (0..<n).map { [Float.nan, .infinity, -.infinity, 0.5][$0 % 4] }),
                ("negative", Array(repeating: -3, count: n)),
                ("overRange", Array(repeating: 5, count: n)),
                ("tiny", Array(repeating: Float.leastNonzeroMagnitude, count: n)),
            ]
            for seed in 1...5 {
                var rng = Rng(state: UInt64(seed * 7919 + n))
                result.append(("random\(seed)", (0..<n).map { _ in rng.unit() }))
            }
            return result
        }

        private func assertInside(
            _ rect: CGRect, _ size: CGSize, _ context: String, file: StaticString = #filePath, line: UInt = #line
        ) {
            let eps: CGFloat = 1e-6
            XCTAssertTrue(
                rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite,
                "non-finite \(context)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(rect.width, 0, context, file: file, line: line)
            XCTAssertGreaterThanOrEqual(rect.height, 0, context, file: file, line: line)
            XCTAssertGreaterThanOrEqual(rect.minX, -eps, context, file: file, line: line)
            XCTAssertGreaterThanOrEqual(rect.minY, -eps, context, file: file, line: line)
            XCTAssertLessThanOrEqual(rect.maxX, size.width + eps, context, file: file, line: line)
            XCTAssertLessThanOrEqual(rect.maxY, size.height + eps, context, file: file, line: line)
        }

        private func assertInside(
            _ point: CGPoint, _ size: CGSize, _ context: String, file: StaticString = #filePath, line: UInt = #line
        ) {
            let eps: CGFloat = 1e-6
            XCTAssertTrue(point.x.isFinite && point.y.isFinite, "non-finite \(context)", file: file, line: line)
            XCTAssertTrue(
                point.x >= -eps && point.x <= size.width + eps && point.y >= -eps && point.y <= size.height + eps,
                "\(context) point \(point) outside \(size)", file: file, line: line)
        }

        @Test func testEveryCombinationProducesValidGeometry() {
            var layouts = 0
            for style in VisualizerStyle.allCases {
                for size in Self.sizes {
                    let valid = size.width.isFinite && size.height.isFinite && size.width >= 1 && size.height >= 1
                    for n in Self.counts {
                        for (name, values) in Self.patterns(count: n) {
                            for beat: Float in [0, 1, .nan] {
                                let peaks = values.map { min(max($0.isFinite ? $0 : 0, 0), 1) * 0.5 + 0.4 }
                                let layout = VisualizerGeometry.layout(
                                    style: style, values: values, peaks: peaks, size: size, beat: beat)
                                layouts += 1
                                let context = "\(style) \(size) n=\(n) \(name) beat=\(beat)"
                                guard valid else {
                                    XCTAssertTrue(layout.isEmpty, "degenerate size must give empty layout: \(context)")
                                    continue
                                }
                                XCTAssertFalse(layout.isEmpty, context)
                                XCTAssertEqual(layout.primary.count, layout.primaryLevels.count, context)
                                for rect in layout.primary + layout.secondary + layout.markers {
                                    assertInside(rect, size, context)
                                }
                                for point in layout.curve + layout.peakCurve { assertInside(point, size, context) }
                                for level in layout.primaryLevels { XCTAssertTrue((0...1).contains(level), context) }
                                XCTAssertTrue(
                                    layout.baseline.isFinite && layout.baseline >= 0 && layout.baseline <= size.height,
                                    context)
                                switch style {
                                case .bars, .mirror:
                                    XCTAssertEqual(layout.primary.count, n, context)
                                case .wave:
                                    XCTAssertEqual(layout.curve.count, n + 2, context)
                                    XCTAssertEqual(layout.peakCurve.count, n + 2, context)
                                    let segments = VisualizerGeometry.catmullRomSegments(
                                        through: layout.curve, clampingTo: CGRect(origin: .zero, size: size))
                                    XCTAssertEqual(segments.count, n + 1, context)
                                    for segment in segments {
                                        assertInside(segment.control1, size, context)
                                        assertInside(segment.control2, size, context)
                                    }
                                case .led:
                                    let rows = VisualizerGeometry.ledRows(forHeight: size.height)
                                    XCTAssertEqual(layout.primary.count + layout.secondary.count, n * rows, context)
                                }
                            }
                        }
                    }
                }
            }
            print("[combo] visualizer layouts validated: \(layouts)")
            XCTAssertGreaterThanOrEqual(
                layouts, 2_145 * VisualizerStyle.allCases.count, "every style x size x count x pattern x beat")
        }

        @Test func testBarsGrowWithValueAndShowPeakGhostsOnlyAbovePeak() {
            let size = CGSize(width: 290, height: 46)
            let quiet = VisualizerGeometry.layout(style: .bars, values: [0.1, 0.1], peaks: [0.1, 0.9], size: size)
            let loud = VisualizerGeometry.layout(style: .bars, values: [0.9, 0.9], peaks: [0.1, 0.9], size: size)
            XCTAssertLessThan(quiet.primary[0].height, loud.primary[0].height)
            XCTAssertEqual(quiet.markers.count, 1, "only the bar whose peak exceeds it gets a ghost")
            XCTAssertEqual(loud.markers.count, 0)
        }

        @Test func testLedLightsTheRightNumberOfSegments() {
            let size = CGSize(width: 290, height: 46)
            let rows = VisualizerGeometry.ledRows(forHeight: size.height)
            XCTAssertEqual(rows, 8)
            for (value, expected) in [(Float(0), 0), (0.5, 4), (1, 8), (0.06, 0), (0.07, 1)] {
                let layout = VisualizerGeometry.layout(style: .led, values: [value], peaks: [0], size: size)
                XCTAssertEqual(layout.primary.count, expected, "value \(value)")
            }
        }

        @Test func testMirrorPeakCapsSitAboveBars() {
            let size = CGSize(width: 290, height: 46)
            let layout = VisualizerGeometry.layout(style: .mirror, values: [0.2], peaks: [0.8], size: size)
            XCTAssertEqual(layout.markers.count, 1)
            XCTAssertLessThan(layout.markers[0].maxY, layout.primary[0].minY)
            XCTAssertEqual(layout.secondary.count, 1, "reflection")
            XCTAssertGreaterThan(layout.secondary[0].minY, layout.baseline)
        }

        @Test func testCompactBarsFillTheCapsuleAndStayInside() {
            // The capsule's waveform region: 228 wide capsule minus artwork and padding.
            let size = CGSize(width: 180, height: 20)
            let n = VisualizerGeometry.compactBarCount
            XCTAssertGreaterThanOrEqual(n, 16, "a real waveform, not a corner meter")
            let patterns: [[Float]] = [
                Array(repeating: 0, count: n), Array(repeating: 1, count: n),
                Array(repeating: .nan, count: n), Array(repeating: .infinity, count: n),
                Array(repeating: -3, count: n), (0..<n).map { Float($0) / Float(n - 1) },
            ]
            for sz in [size, CGSize(width: 40, height: 8), CGSize(width: 1, height: 1), CGSize(width: 600, height: 30)]
            {
                for levels in patterns {
                    let rects = VisualizerGeometry.compactBars(levels, size: sz)
                    XCTAssertEqual(rects.count, n)
                    for rect in rects {
                        assertInside(rect, sz, "compact \(sz)")
                        XCTAssertGreaterThan(rect.width, 0)
                        XCTAssertGreaterThan(rect.height, 0)
                    }
                }
            }
            let full = VisualizerGeometry.compactBars(Array(repeating: 1, count: n), size: size)
            XCTAssertLessThan(full.first!.minX, size.width * 0.05, "starts at the left edge")
            XCTAssertGreaterThan(full.last!.maxX, size.width * 0.95, "reaches the right edge")
            XCTAssertEqual(full[n / 2].height, size.height, accuracy: 0.6, "middle bars use the full height")
            for (a, b) in zip(full, full.dropFirst()) { XCTAssertLessThan(a.maxX, b.minX, "bars never overlap") }
        }

        @Test func testCompactBarsAreSymmetricGrowAndRestAsADottedLine() {
            let size = CGSize(width: 180, height: 20)
            let n = VisualizerGeometry.compactBarCount
            let silent = VisualizerGeometry.compactBars(Array(repeating: 0, count: n), size: size)
            let dot = silent[0].width
            for rect in silent {
                XCTAssertEqual(rect.height, dot, accuracy: 1e-9, "silence draws round dots")
                XCTAssertEqual(rect.midY, size.height / 2, accuracy: 1e-9)
            }
            let quiet = VisualizerGeometry.compactBars(Array(repeating: 0.2, count: n), size: size)
            let loud = VisualizerGeometry.compactBars(Array(repeating: 0.9, count: n), size: size)
            for (q, l) in zip(quiet, loud) { XCTAssertLessThan(q.height, l.height) }

            let bands = (0..<40).map { Float($0 % 7) / 7 }
            var levels = Array(repeating: Float(0), count: n)
            bands.withUnsafeBufferPointer { source in
                levels.withUnsafeMutableBufferPointer { SpectrumMath.fillSymmetric(bands: source, into: $0) }
            }
            let rects = VisualizerGeometry.compactBars(levels, size: size)
            for i in 0..<(n / 2) {
                XCTAssertEqual(rects[i].height, rects[n - 1 - i].height, accuracy: 1e-9, "mirror-symmetric")
                XCTAssertEqual(rects[i].midX, size.width - rects[n - 1 - i].midX, accuracy: 1e-9)
            }
            XCTAssertTrue(VisualizerGeometry.compactBars([], size: size).isEmpty)
            XCTAssertTrue(VisualizerGeometry.compactBars(levels, size: CGSize(width: 0, height: 20)).isEmpty)
            XCTAssertTrue(VisualizerGeometry.compactBars(levels, size: CGSize(width: CGFloat.nan, height: 20)).isEmpty)
        }

        @Test func testWaveIsSymmetricForSymmetricInput() {
            let values = SpectrumMath.symmetricLayout(of: (0..<20).map { Float($0) / 20 }, barCount: 40)
            let size = CGSize(width: 290, height: 46)
            let layout = VisualizerGeometry.layout(style: .wave, values: values, peaks: values, size: size)
            for i in 0..<layout.curve.count {
                let mirror = layout.curve[layout.curve.count - 1 - i]
                XCTAssertEqual(layout.curve[i].y, mirror.y, accuracy: 1e-9)
                XCTAssertEqual(layout.curve[i].x, size.width - mirror.x, accuracy: 1e-9)
            }
        }

        @Test func testCatmullRomPassesThroughPointsAndHandlesDegenerateInput() {
            let bounds = CGRect(x: 0, y: 0, width: 100, height: 20)
            XCTAssertTrue(VisualizerGeometry.catmullRomSegments(through: [], clampingTo: bounds).isEmpty)
            XCTAssertTrue(VisualizerGeometry.catmullRomSegments(through: [.zero], clampingTo: bounds).isEmpty)
            let points = [CGPoint(x: 0, y: 10), CGPoint(x: 30, y: 0), CGPoint(x: 60, y: 20), CGPoint(x: 100, y: 10)]
            let segments = VisualizerGeometry.catmullRomSegments(through: points, tension: .nan, clampingTo: bounds)
            XCTAssertEqual(segments.map(\.end), Array(points.dropFirst()))
            for s in segments {
                XCTAssertTrue(bounds.insetBy(dx: -1e-9, dy: -1e-9).contains(s.control1))
                XCTAssertTrue(bounds.insetBy(dx: -1e-9, dy: -1e-9).contains(s.control2))
            }
        }

        @Test func testThemesAndStylesCycleAndSampleSafely() {
            var style = VisualizerStyle.bars
            var seenStyles: Set<VisualizerStyle> = []
            for _ in VisualizerStyle.allCases {
                seenStyles.insert(style)
                style = style.next
            }
            XCTAssertEqual(seenStyles.count, VisualizerStyle.allCases.count)
            XCTAssertEqual(style, .bars, "cycle wraps")
            XCTAssertEqual(VisualizerStyle(persisted: "orbit"), .bars, "removed style falls back")
            XCTAssertEqual(VisualizerStyle.allCases.map(\.rawValue), ["bars", "mirror", "wave", "led"])
            XCTAssertEqual(VisualizerStyle(persisted: "garbage"), .bars)
            XCTAssertEqual(VisualizerStyle(persisted: nil), .bars)

            var theme = VisualizerTheme.aurora
            var seenThemes: Set<VisualizerTheme> = []
            for _ in VisualizerTheme.allCases {
                seenThemes.insert(theme)
                theme = theme.next
            }
            XCTAssertEqual(seenThemes.count, VisualizerTheme.allCases.count)
            XCTAssertEqual(VisualizerTheme(persisted: "neon"), .neon)
            XCTAssertEqual(VisualizerTheme(persisted: ""), .aurora)
            for theme in VisualizerTheme.allCases {
                XCTAssertGreaterThanOrEqual(theme.stops.count, 2)
                XCTAssertEqual(theme.color(at: 0), theme.stops.first)
                XCTAssertEqual(theme.color(at: 1), theme.stops.last)
                for position in [-1, 0, 0.123, 0.5, 0.999, 1, 2, .nan, .infinity, -.infinity] as [Double] {
                    let c = theme.color(at: position)
                    for component in [c.red, c.green, c.blue, c.alpha] {
                        XCTAssertTrue(component.isFinite && (0...1).contains(component), "\(theme) @ \(position)")
                    }
                }
                XCTAssertFalse(theme.displayName.isEmpty)
            }
            XCTAssertEqual(RGBAColor(hex: 0xFF8000).green, 128.0 / 255, accuracy: 1e-12)
            XCTAssertEqual(RGBAColor(2, -1, .nan).red, 1)
            XCTAssertEqual(RGBAColor(2, -1, .nan).blue, 0)
        }
    }
}

extension CoveSuite {
    struct RenderPacerTests {
        @Test func testCapsPerDemand() {
            var pacer = RenderPacer()
            XCTAssertEqual(pacer.update(demand: .none, audioActive: true, peakValue: 1, now: 0), 0)
            XCTAssertEqual(pacer.update(demand: .ambient, audioActive: true, peakValue: 1, now: 0), 30)
            XCTAssertEqual(pacer.update(demand: .full, audioActive: true, peakValue: 1, now: 0), 60)
            XCTAssertEqual(pacer.analysisInterval, 1.0 / 60, accuracy: 1e-12)
        }

        @Test func testSilentSettledPictureIdlesAfterDelayThenResumesInstantly() {
            var pacer = RenderPacer(idleDelay: 1.2)
            XCTAssertEqual(pacer.update(demand: .full, audioActive: false, peakValue: 0, now: 10), 60)
            XCTAssertEqual(
                pacer.update(demand: .full, audioActive: false, peakValue: 0, now: 11.1), 60, "still within idle delay")
            XCTAssertEqual(pacer.update(demand: .full, audioActive: false, peakValue: 0, now: 11.25), 0)
            XCTAssertTrue(pacer.isIdle)
            XCTAssertEqual(pacer.analysisInterval, 1.0 / RenderPacer.probeRate, accuracy: 1e-12)
            XCTAssertEqual(
                pacer.update(demand: .full, audioActive: true, peakValue: 0, now: 11.35), 60,
                "audio resumes immediately")
            XCTAssertFalse(pacer.isIdle)
        }

        @Test func testDecayTailKeepsRenderingUntilBarsSettle() {
            var pacer = RenderPacer(idleDelay: 1.2)
            for step in 0..<300 {
                let t = Double(step) / 60
                XCTAssertEqual(pacer.update(demand: .full, audioActive: false, peakValue: 0.2, now: t), 60)
            }
            XCTAssertEqual(pacer.update(demand: .full, audioActive: false, peakValue: .nan, now: 10), 60)
            XCTAssertEqual(
                pacer.update(demand: .full, audioActive: false, peakValue: .nan, now: 12), 0, "NaN counts as settled")
        }

        @Test func testDemandNoneResetsIdleTimer() {
            var pacer = RenderPacer(idleDelay: 1)
            pacer.update(demand: .ambient, audioActive: false, peakValue: 0, now: 0)
            pacer.update(demand: .none, audioActive: false, peakValue: 0, now: 0.9)
            XCTAssertFalse(pacer.isIdle)
            XCTAssertEqual(
                pacer.update(demand: .ambient, audioActive: false, peakValue: 0, now: 1.5), 30, "timer restarted")
        }
    }
}

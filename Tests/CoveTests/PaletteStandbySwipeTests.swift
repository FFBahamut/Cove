import Foundation
import Testing

@testable import CoveCore

// Tests for artwork palettes, capture standby and swipe recognition.
extension CoveSuite {
    /// Album-art palettes, palette cross-fades, capture standby, swipe-to-skip
    /// and power-aware frame caps.
    struct PaletteStandbySwipeTests {
        // MARK: Helpers

        /// Tightly packed premultiplied RGBA image from a per-pixel closure.
        private func image(width: Int, height: Int, _ pixel: (Int, Int) -> (Double, Double, Double, Double)) -> [UInt8]
        {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let (r, g, b, a) = pixel(x, y)
                    let o = (y * width + x) * 4
                    bytes[o] = UInt8((r * a * 255).rounded())
                    bytes[o + 1] = UInt8((g * a * 255).rounded())
                    bytes[o + 2] = UInt8((b * a * 255).rounded())
                    bytes[o + 3] = UInt8((a * 255).rounded())
                }
            }
            return bytes
        }

        private func hueDistance(_ a: Double, _ b: Double) -> Double {
            let d = abs(a - b)
            return min(d, 1 - d)
        }

        private func assertReadableOnBlack(
            _ palette: VisualizerPalette, file: StaticString = #filePath, line: UInt = #line
        ) {
            XCTAssertFalse(palette.stops.isEmpty, file: file, line: line)
            for stop in palette.stops {
                for c in [stop.red, stop.green, stop.blue, stop.alpha] {
                    XCTAssertTrue(c.isFinite && (0...1).contains(c), file: file, line: line)
                }
                XCTAssertGreaterThanOrEqual(stop.hsb.brightness, 0.6, "visible on black", file: file, line: line)
            }
        }

        // MARK: HSB

        @Test func testHSBRoundTrip() {
            for hue in stride(from: 0.0, to: 1.0, by: 0.05) {
                for saturation in [0.2, 0.6, 1.0] {
                    for brightness in [0.3, 0.8, 1.0] {
                        let color = RGBAColor(hue: hue, saturation: saturation, brightness: brightness)
                        let back = color.hsb
                        XCTAssertEqual(hueDistance(back.hue, hue), 0, accuracy: 1e-9)
                        XCTAssertEqual(back.saturation, saturation, accuracy: 1e-9)
                        XCTAssertEqual(back.brightness, brightness, accuracy: 1e-9)
                    }
                }
            }
            let wrapped = RGBAColor(hue: 1.25, saturation: 1, brightness: 1)
            XCTAssertEqual(wrapped, RGBAColor(hue: 0.25, saturation: 1, brightness: 1))
            let garbage = RGBAColor(hue: .nan, saturation: .infinity, brightness: -.infinity)
            XCTAssertTrue([garbage.red, garbage.green, garbage.blue].allSatisfy { $0.isFinite })
            XCTAssertEqual(RGBAColor(0.5, 0.5, 0.5).hsb.saturation, 0)
        }

        // MARK: Artwork palette

        @Test func testSolidRedCoverGivesRedDominantPalette() throws {
            let pixels = image(width: 24, height: 24) { _, _ in (0.85, 0.1, 0.12, 1) }
            let palette = try XCTUnwrap(ArtworkPalette.extract(rgba: pixels, width: 24, height: 24))
            XCTAssertEqual(palette.stops.count, 3)
            XCTAssertLessThan(hueDistance(palette.stops[0].hsb.hue, 0), 0.03, "dominant hue is red")
            assertReadableOnBlack(palette)
        }

        @Test func testTwoColourCoverKeepsBothHuesDominantFirst() throws {
            // 70 % blue, 30 % yellow.
            let pixels = image(width: 20, height: 20) { x, _ in x < 14 ? (0.1, 0.25, 0.9, 1) : (0.95, 0.85, 0.1, 1) }
            let palette = try XCTUnwrap(ArtworkPalette.extract(rgba: pixels, width: 20, height: 20))
            let hues = palette.stops.map(\.hsb.hue)
            let blue = RGBAColor(0.1, 0.25, 0.9).hsb.hue
            let yellow = RGBAColor(0.95, 0.85, 0.1).hsb.hue
            XCTAssertLessThan(hueDistance(hues[0], blue), 0.04, "dominant first")
            XCTAssertTrue(hues.contains { hueDistance($0, yellow) < 0.04 }, "secondary hue kept")
            assertReadableOnBlack(palette)
        }

        @Test func testDarkMutedCoverIsLiftedToVividColours() throws {
            let pixels = image(width: 16, height: 16) { _, _ in (0.25, 0.12, 0.3, 1) }  // dark plum
            let palette = try XCTUnwrap(ArtworkPalette.extract(rgba: pixels, width: 16, height: 16))
            XCTAssertGreaterThanOrEqual(palette.stops[0].hsb.saturation, 0.5 - 1e-9)
            XCTAssertGreaterThanOrEqual(palette.stops[0].hsb.brightness, 0.85 - 1e-9)
            assertReadableOnBlack(palette)
        }

        @Test func testGreyscaleCoverGivesSilverPalette() throws {
            let pixels = image(width: 24, height: 24) { x, y in
                let v = Double((x + y) % 24) / 23
                return (v, v, v, 1)
            }
            let palette = try XCTUnwrap(ArtworkPalette.extract(rgba: pixels, width: 24, height: 24))
            XCTAssertEqual(palette.stops.count, 3)
            for stop in palette.stops { XCTAssertLessThanOrEqual(stop.hsb.saturation, 0.3 + 1e-9, "silver, not a hue") }
            assertReadableOnBlack(palette)
        }

        @Test func testInvalidOrTransparentInputsReturnNil() {
            XCTAssertNil(ArtworkPalette.extract(rgba: [], width: 0, height: 0))
            XCTAssertNil(ArtworkPalette.extract(rgba: [1, 2, 3], width: 1, height: 1), "buffer too small")
            XCTAssertNil(
                ArtworkPalette.extract(rgba: [UInt8](repeating: 0, count: 64), width: 4, height: 4), "transparent")
            XCTAssertNil(ArtworkPalette.extract(rgba: [UInt8](repeating: 255, count: 64), width: -4, height: 4))
            [UInt8](repeating: 255, count: 16).withUnsafeBufferPointer { buffer in
                XCTAssertNil(
                    ArtworkPalette.extract(rgba: buffer, width: 2, height: 2, bytesPerRow: 4), "row stride too small")
                XCTAssertNil(
                    ArtworkPalette.extract(rgba: buffer, width: 1, height: Int.max, bytesPerRow: Int.max),
                    "overflow guarded")
            }
        }

        @Test func testPaddedRowsAndLargeImagesAreHandled() throws {
            // bytesPerRow larger than width x 4 (CGContext alignment).
            let width = 10
            let height = 6
            let stride = 64
            var bytes = [UInt8](repeating: 0, count: stride * height)
            for y in 0..<height {
                for x in 0..<width {
                    let o = y * stride + x * 4
                    bytes[o + 1] = 200
                    bytes[o + 3] = 255
                }
            }
            let palette = try bytes.withUnsafeBufferPointer {
                try XCTUnwrap(ArtworkPalette.extract(rgba: $0, width: width, height: height, bytesPerRow: stride))
            }
            XCTAssertLessThan(hueDistance(palette.stops[0].hsb.hue, 1.0 / 3), 0.03, "green")
            // 1000 x 1000 is strided, not scanned exhaustively.
            let big = image(width: 1_000, height: 1_000) { x, _ in x < 500 ? (1, 0.5, 0, 1) : (0, 0.6, 1, 1) }
            let start = DispatchTime.now().uptimeNanoseconds
            XCTAssertNotNil(ArtworkPalette.extract(rgba: big, width: 1_000, height: 1_000))
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            print(String(format: "[palette] 1000×1000 extraction: %.2f ms", ms))
            if TestEnvironment.runningUnderSanitizer {
                print("[skip] PaletteStandbySwipeTests extraction-time check skipped under \(TestEnvironment.sanitizerName)")
            } else {
                XCTAssertLessThan(ms, TestEnvironment.scaledBudget(50))
            }
        }

        @Test func testRandomCoversAlwaysYieldReadablePalettes() {
            var state: UInt64 = 0xC0FFEE
            func next() -> UInt8 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return UInt8(truncatingIfNeeded: state >> 56)
            }
            var produced = 0
            for _ in 0..<300 {
                var bytes = [UInt8](repeating: 0, count: 24 * 24 * 4)
                for i in stride(from: 0, to: bytes.count, by: 4) {
                    let a = next()
                    bytes[i + 3] = a
                    for c in 0..<3 { bytes[i + c] = UInt8(UInt16(next()) * UInt16(a) / 255) }  // valid premultiplied
                }
                if let palette = ArtworkPalette.extract(rgba: bytes, width: 24, height: 24) {
                    assertReadableOnBlack(palette)
                    produced += 1
                }
            }
            XCTAssertGreaterThan(produced, 250)
        }

        // MARK: Palette + blending

        @Test func testPaletteSamplingMirroringAndMixing() {
            let palette = VisualizerPalette(stops: [RGBAColor(1, 0, 0), RGBAColor(0, 0, 1)])
            XCTAssertEqual(palette.color(at: 0), RGBAColor(1, 0, 0))
            XCTAssertEqual(palette.color(at: 1), RGBAColor(0, 0, 1))
            XCTAssertEqual(palette.color(at: .nan), RGBAColor(1, 0, 0))
            XCTAssertEqual(palette.mirroredColor(atHorizontal: 0.5), RGBAColor(1, 0, 0), "bass in the centre")
            XCTAssertEqual(palette.mirroredColor(atHorizontal: 0), RGBAColor(0, 0, 1))
            XCTAssertEqual(palette.mirroredColor(atHorizontal: 1), RGBAColor(0, 0, 1))
            XCTAssertEqual(VisualizerPalette(stops: []).stops, [RGBAColor(1, 1, 1)])
            let other = VisualizerTheme.prism.palette  // 7 stops vs 2
            XCTAssertEqual(palette.mixed(with: other, fraction: 0), palette)
            XCTAssertEqual(palette.mixed(with: other, fraction: 1), other)
            XCTAssertEqual(palette.mixed(with: other, fraction: 0.5).stops.count, 7)
            XCTAssertEqual(palette.mixed(with: other, fraction: .nan), palette)
            for theme in VisualizerTheme.allCases {
                XCTAssertEqual(theme.palette.stops, theme.stops)
                XCTAssertEqual(theme.accent, theme.palette.accent)
            }
            XCTAssertEqual(
                VisualizerTheme.albumArt.stops, VisualizerTheme.aurora.stops, "Album Art falls back to Aurora")
            XCTAssertTrue(VisualizerTheme.albumArt.isDynamic)
            XCTAssertEqual(VisualizerTheme(persisted: "albumArt"), .albumArt)
        }

        @Test func testPaletteBlenderEasesAndSettles() {
            let a = VisualizerTheme.aurora.palette
            let b = VisualizerTheme.ember.palette
            var blender = PaletteBlender(palette: a, duration: 0.6)
            XCTAssertFalse(blender.isAnimating)
            blender.retarget(b)
            XCTAssertTrue(blender.isAnimating)
            XCTAssertEqual(blender.current, a, "starts from what is on screen")
            var previousDistance = Double.infinity
            var frames = 0
            while blender.isAnimating && frames < 1_000 {
                let current = blender.advance(deltaTime: 1.0 / 60)
                let distance = zip(current.resampled(count: 5), b.resampled(count: 5))
                    .map { abs($0.red - $1.red) + abs($0.green - $1.green) + abs($0.blue - $1.blue) }.reduce(0, +)
                XCTAssertLessThanOrEqual(distance, previousDistance + 1e-9, "monotonic approach")
                previousDistance = distance
                frames += 1
            }
            XCTAssertEqual(blender.current, b)
            XCTAssertTrue((36...37).contains(frames), "0.6 s at 60 fps (±1 frame of float rounding): \(frames)")
            // Retarget mid-flight starts from the on-screen colours (no jump).
            blender.retarget(a)
            _ = blender.advance(deltaTime: 0.3)
            let mid = blender.current
            blender.retarget(VisualizerTheme.neon.palette)
            XCTAssertEqual(blender.current, mid)
            _ = blender.advance(deltaTime: .nan)
            XCTAssertEqual(blender.current, mid, "NaN time does not advance")
            blender.snap()
            XCTAssertEqual(blender.current, VisualizerTheme.neon.palette)
            XCTAssertFalse(blender.isAnimating)
            var instant = PaletteBlender(palette: a, duration: 0)
            instant.retarget(b)
            XCTAssertEqual(instant.advance(deltaTime: 0), b)
        }

        // MARK: Capture standby

        @Test func testStandbyAfterGraceWhenNoOutputAndSilent() {
            var policy = CaptureStandbyPolicy(silenceGrace: 20, minimumAwake: 5)
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 0), .capture)
            XCTAssertEqual(policy.standbyDeadline, 20)
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 19.9), .capture)
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 20), .standby)
            XCTAssertNil(policy.standbyDeadline)
            // Stays in standby while nothing plays.
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 100), .standby)
            // Any app opening an output stream wakes it instantly.
            XCTAssertEqual(policy.update(outputRunning: true, audioActive: false, now: 101), .capture)
        }

        @Test func testNeverStandbyWhileOutputRunsAudioPlaysOrStateUnknown() {
            var policy = CaptureStandbyPolicy(silenceGrace: 1, minimumAwake: 0)
            for t in stride(from: 0.0, through: 60, by: 0.5) {
                XCTAssertEqual(policy.update(outputRunning: true, audioActive: false, now: t), .capture)
            }
            for t in stride(from: 61.0, through: 120, by: 0.5) {
                XCTAssertEqual(
                    policy.update(outputRunning: nil, audioActive: false, now: t), .capture, "unknown is conservative")
            }
            for t in stride(from: 121.0, through: 180, by: 0.5) {
                XCTAssertEqual(policy.update(outputRunning: false, audioActive: true, now: t), .capture, "audible")
            }
            XCTAssertEqual(
                policy.update(outputRunning: false, audioActive: false, now: 180.5), .capture, "grace restarts")
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 181.5), .standby)
            XCTAssertEqual(policy.update(outputRunning: nil, audioActive: false, now: 182), .capture, "unknown wakes")
        }

        @Test func testMinimumAwakePreventsFlapping() {
            var policy = CaptureStandbyPolicy(silenceGrace: 1, minimumAwake: 5)
            policy.update(outputRunning: false, audioActive: false, now: 0)
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 5), .standby)
            // An app pings the device briefly and closes it again.
            XCTAssertEqual(policy.update(outputRunning: true, audioActive: false, now: 6), .capture)
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 6.1), .capture)
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 7.5), .capture, "awake < 5 s")
            XCTAssertEqual(policy.standbyDeadline, 11)
            XCTAssertEqual(policy.update(outputRunning: false, audioActive: false, now: 11), .standby)
            policy.reset()
            XCTAssertEqual(policy.decision, .capture)
            XCTAssertNil(policy.standbyDeadline)
        }

        @Test func testStandbyRandomisedInvariants() {
            var state: UInt64 = 12345
            func roll() -> UInt64 {
                state = state &* 2_862_933_555_777_941_757 &+ 3_037_000_493
                return state >> 33
            }
            var policy = CaptureStandbyPolicy(silenceGrace: 3, minimumAwake: 1)
            var t = 0.0
            var lastNonSilent = 0.0
            var transitions = 0
            var previous = policy.decision
            for _ in 0..<50_000 {
                t += Double(roll() % 500) / 1_000
                let r = roll() % 10
                let output: Bool? = r < 6 ? false : (r < 9 ? true : nil)
                let audible = roll() % 20 == 0
                if output != false || audible { lastNonSilent = t }
                let decision = policy.update(outputRunning: output, audioActive: audible, now: t)
                if decision == .standby {
                    XCTAssertEqual(output, false, "standby only with no output stream")
                    XCTAssertFalse(audible)
                    XCTAssertGreaterThanOrEqual(t - lastNonSilent, 3 - 1e-9, "standby only after the full grace")
                }
                if decision != previous {
                    transitions += 1
                    previous = decision
                }
            }
            XCTAssertGreaterThan(transitions, 10, "the sweep exercised both states")
        }

        // MARK: Swipe

        @Test func testTrackpadSwipeFiresOncePerGesture() {
            var swipe = SwipeRecognizer()
            XCTAssertNil(swipe.handle(fingerDeltaX: -10, deltaY: 0, phase: .began, precise: true, now: 0))
            XCTAssertNil(swipe.handle(fingerDeltaX: -20, deltaY: 1, phase: .changed, precise: true, now: 0.02))
            XCTAssertEqual(swipe.handle(fingerDeltaX: -10, deltaY: 0, phase: .changed, precise: true, now: 0.04), .next)
            XCTAssertNil(
                swipe.handle(fingerDeltaX: -80, deltaY: 0, phase: .changed, precise: true, now: 0.06),
                "once per gesture")
            XCTAssertNil(
                swipe.handle(fingerDeltaX: -50, deltaY: 0, phase: .momentum, precise: true, now: 0.1),
                "momentum ignored")
            XCTAssertNil(swipe.handle(fingerDeltaX: 0, deltaY: 0, phase: .ended, precise: true, now: 0.12))
            // Next gesture the other way, after the cooldown.
            XCTAssertNil(swipe.handle(fingerDeltaX: 20, deltaY: 0, phase: .began, precise: true, now: 0.7))
            XCTAssertEqual(
                swipe.handle(fingerDeltaX: 20, deltaY: 0, phase: .changed, precise: true, now: 0.72), .previous)
        }

        @Test func testVerticalScrollAndShortFlicksNeverSkip() {
            var swipe = SwipeRecognizer()
            _ = swipe.handle(fingerDeltaX: 0, deltaY: 0, phase: .began, precise: true, now: 0)
            for i in 0..<100 {
                XCTAssertNil(
                    swipe.handle(fingerDeltaX: 3, deltaY: 8, phase: .changed, precise: true, now: Double(i) * 0.01),
                    "diagonal-vertical scroll")
            }
            XCTAssertNil(swipe.handle(fingerDeltaX: 0, deltaY: 0, phase: .ended, precise: true, now: 1.1))
            _ = swipe.handle(fingerDeltaX: -10, deltaY: 0, phase: .began, precise: true, now: 2)
            XCTAssertNil(
                swipe.handle(fingerDeltaX: -15, deltaY: 0, phase: .ended, precise: true, now: 2.05), "25 pt < threshold"
            )
        }

        @Test func testCooldownAndWheelGrouping() {
            var swipe = SwipeRecognizer()
            XCTAssertEqual(swipe.handle(fingerDeltaX: -40, deltaY: 0, phase: .began, precise: true, now: 0), .next)
            _ = swipe.handle(fingerDeltaX: 0, deltaY: 0, phase: .ended, precise: true, now: 0.05)
            XCTAssertNil(swipe.handle(fingerDeltaX: -40, deltaY: 0, phase: .began, precise: true, now: 0.2), "cooldown")
            _ = swipe.handle(fingerDeltaX: 0, deltaY: 0, phase: .ended, precise: true, now: 0.25)
            // Classic wheel: line deltas grouped until a 0.35 s gap.
            XCTAssertNil(swipe.handle(fingerDeltaX: 1, deltaY: 0, phase: .legacy, precise: false, now: 1.0))
            XCTAssertNil(swipe.handle(fingerDeltaX: 1, deltaY: 0, phase: .legacy, precise: false, now: 1.1))
            XCTAssertEqual(
                swipe.handle(fingerDeltaX: 1, deltaY: 0, phase: .legacy, precise: false, now: 1.2), .previous)
            XCTAssertNil(
                swipe.handle(fingerDeltaX: 1, deltaY: 0, phase: .legacy, precise: false, now: 1.3), "same burst")
            XCTAssertNil(
                swipe.handle(fingerDeltaX: -2, deltaY: 0, phase: .legacy, precise: false, now: 2.0), "new burst")
            XCTAssertEqual(swipe.handle(fingerDeltaX: -2, deltaY: 0, phase: .legacy, precise: false, now: 2.1), .next)
            XCTAssertNil(swipe.handle(fingerDeltaX: .nan, deltaY: .infinity, phase: .legacy, precise: false, now: 5))
        }

        @Test func testDragSwipeDirection() {
            XCTAssertEqual(SwipeRecognizer.direction(forDragWidth: -60, height: 5), .next)
            XCTAssertEqual(SwipeRecognizer.direction(forDragWidth: 60, height: -5), .previous)
            XCTAssertNil(SwipeRecognizer.direction(forDragWidth: 30, height: 0), "too short")
            XCTAssertNil(SwipeRecognizer.direction(forDragWidth: 60, height: 50), "too vertical")
            XCTAssertNil(SwipeRecognizer.direction(forDragWidth: .nan, height: 0))
        }

        @Test func testSwipeRandomisedNeverFiresTwicePerGesture() {
            var state: UInt64 = 777
            func roll() -> Double {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                return Double(state >> 11) / Double(1 << 53)
            }
            var swipe = SwipeRecognizer()
            var t = 0.0
            var lastFire = -Double.infinity
            for _ in 0..<2_000 {
                var firedInGesture = 0
                t += 0.05 + roll()
                _ = swipe.handle(fingerDeltaX: 0, deltaY: 0, phase: .began, precise: true, now: t)
                for _ in 0..<Int(roll() * 30) {
                    t += 0.008
                    if swipe.handle(
                        fingerDeltaX: (roll() - 0.5) * 30, deltaY: (roll() - 0.5) * 30,
                        phase: .changed, precise: true, now: t) != nil
                    {
                        firedInGesture += 1
                        XCTAssertGreaterThanOrEqual(t - lastFire, 0.45 - 1e-9, "cooldown honoured")
                        lastFire = t
                    }
                }
                if swipe.handle(fingerDeltaX: 0, deltaY: 0, phase: .ended, precise: true, now: t) != nil {
                    firedInGesture += 1
                    lastFire = t
                }
                XCTAssertLessThanOrEqual(firedInGesture, 1)
            }
        }

        // MARK: Power-aware pacing

        @Test func testPowerProfilesLowerCapsAndStillIdle() {
            XCTAssertEqual(PowerProfile(onBattery: false, lowPowerMode: false), .normal)
            XCTAssertEqual(PowerProfile(onBattery: true, lowPowerMode: false), .battery)
            XCTAssertEqual(PowerProfile(onBattery: true, lowPowerMode: true), .lowPower)
            XCTAssertEqual(PowerProfile(onBattery: false, lowPowerMode: true), .lowPower)
            let expected: [PowerProfile: (Double, Double)] = [
                .normal: (60, 30), .battery: (40, 20), .lowPower: (30, 15),
            ]
            for power in PowerProfile.allCases {
                XCTAssertEqual(RenderPacer.cap(for: .full, power: power), expected[power]!.0)
                XCTAssertEqual(RenderPacer.cap(for: .ambient, power: power), expected[power]!.1)
                XCTAssertEqual(RenderPacer.cap(for: .none, power: power), 0)
                var pacer = RenderPacer()
                pacer.power = power
                XCTAssertEqual(
                    pacer.update(demand: .full, audioActive: true, peakValue: 0.5, now: 0), expected[power]!.0)
                XCTAssertEqual(pacer.analysisInterval, 1 / expected[power]!.0, accuracy: 1e-12)
                XCTAssertEqual(
                    pacer.update(demand: .full, audioActive: false, peakValue: 0, now: 1), expected[power]!.0)
                XCTAssertEqual(
                    pacer.update(demand: .full, audioActive: false, peakValue: 0, now: 2.3), 0, "idles in silence")
                XCTAssertEqual(pacer.analysisInterval, 1 / RenderPacer.probeRate, accuracy: 1e-12)
            }
            XCTAssertEqual(RenderPacer.cap(for: .full), 60, "legacy API unchanged")
        }
    }
}

import Foundation
import Testing

@testable import CoveCore

// Tests for lyrics in the capsule: readability, album colours and capsule width.
extension CoveSuite {
    /// 2.3: album-coloured lyrics, the capsule stretching for long lines,
    /// what the open island shows, and a capsule visualizer that moves.
    struct LyricsCapsuleTests {
        // MARK: Lyric colours

        static let darkCover = VisualizerPalette(stops: [
            RGBAColor(0.25, 0.02, 0.05), RGBAColor(0.05, 0.03, 0.2),
            RGBAColor(0.02, 0.02, 0.02),
        ])
        static let twoTone = VisualizerPalette(stops: [
            RGBAColor(1, 0.1, 0.4), RGBAColor(0.5, 0.5, 0.5),
            RGBAColor(0.15, 0.6, 1),
        ])

        @Test func testSungLyricsAreAlwaysReadable() {
            for palette in [
                Self.darkCover, Self.twoTone, VisualizerPalette(stops: []),
                VisualizerPalette(stops: [RGBAColor(0, 0, 0)]),
            ] + VisualizerTheme.allCases.map(\.palette) {
                let tint = LyricTint(palette: palette)
                XCTAssertGreaterThanOrEqual(LyricTint.luminance(tint.sung), LyricTint.minimumLuminance)
                XCTAssertGreaterThanOrEqual(LyricTint.luminance(tint.sungEnd), LyricTint.minimumLuminance)
                XCTAssertEqual(tint.sung.alpha, 1)
                XCTAssertLessThan(tint.unsung.alpha, 0.5)
                XCTAssertLessThan(tint.upcoming.alpha, 0.5)
                XCTAssertGreaterThan(tint.upcoming.alpha, tint.unsung.alpha)
            }
        }

        @Test func testLyricsTakeTheCoversColours() {
            let tint = LyricTint(palette: Self.twoTone)
            // Pink and blue, not grey: the reddest and bluest ends lead.
            XCTAssertGreaterThan(tint.sung.red, tint.sung.blue)
            XCTAssertGreaterThan(tint.sungEnd.blue, tint.sungEnd.red)
            XCTAssertEqual(tint.glow, RGBAColor(1, 0.1, 0.4))
            // A light colour is kept as it is.
            let pale = LyricTint(palette: VisualizerPalette(stops: [RGBAColor(0.8, 1, 0.85)]))
            XCTAssertEqual(pale.sung, RGBAColor(0.8, 1, 0.85))
        }

        @Test func testDarkCoverIsLiftedButKeepsItsHue() {
            let tint = LyricTint(palette: Self.darkCover)
            XCTAssertGreaterThan(tint.sung.red, tint.sung.green)
            XCTAssertGreaterThan(tint.sung.red, tint.sung.blue)
        }

        @Test func testLyricsOverTheVisualizerStandApartFromIt() {
            for palette in [Self.darkCover, Self.twoTone] + VisualizerTheme.allCases.map(\.palette) {
                let base = LyricTint(palette: palette)
                let over = base.overVisualizer
                // Lighter than the album colours the bars are drawn in...
                XCTAssertGreaterThan(LyricTint.luminance(over.sung), 0.85)
                XCTAssertGreaterThanOrEqual(LyricTint.luminance(over.sung), LyricTint.luminance(base.sung))
                XCTAssertGreaterThanOrEqual(LyricTint.luminance(over.sungEnd), LyricTint.luminance(base.sungEnd))
                // ...and the dim lines are readable.
                XCTAssertGreaterThanOrEqual(over.unsung.alpha, 0.6)
                XCTAssertGreaterThanOrEqual(over.upcoming.alpha, 0.6)
                XCTAssertEqual(over.sung.alpha, 1)
                XCTAssertEqual(over.glow, base.glow)
            }
            // Still the album's hue, not plain white.
            let pink = LyricTint(palette: Self.twoTone).overVisualizer
            XCTAssertGreaterThan(pink.sung.red - pink.sung.blue, 0.03)
            XCTAssertNotEqual(pink.sung, RGBAColor(1, 1, 1))
        }

        // MARK: Capsule length

        @Test func testShortLinesKeepTheUsualLength() {
            XCTAssertEqual(CapsuleLyricsFit.length(forTextWidth: 40, showsArtwork: true), CapsuleLyricsFit.baseLength)
            XCTAssertEqual(CapsuleLyricsFit.length(forTextWidth: 0, showsArtwork: false), CapsuleLyricsFit.baseLength)
            XCTAssertEqual(
                CapsuleLyricsFit.length(forTextWidth: .nan, showsArtwork: false), CapsuleLyricsFit.baseLength)
            XCTAssertEqual(CapsuleLyricsFit.length(forTextWidth: -50, showsArtwork: true), CapsuleLyricsFit.baseLength)
        }

        @Test func testLongLinesStretchTheCapsuleToFit() {
            let width: CGFloat = 400
            let withArt = CapsuleLyricsFit.length(forTextWidth: width, showsArtwork: true)
            let without = CapsuleLyricsFit.length(forTextWidth: width, showsArtwork: false)
            XCTAssertEqual(withArt, width + CapsuleLyricsFit.chrome(showsArtwork: true))
            XCTAssertEqual(without, width + CapsuleLyricsFit.chrome(showsArtwork: false))
            XCTAssertGreaterThan(withArt, without, "the artwork takes room too")
            XCTAssertTrue(CapsuleLyricsFit.fits(textWidth: width, showsArtwork: true))
            // Monotonic, and never past the limit.
            var previous: CGFloat = 0
            for w in stride(from: CGFloat(0), through: 2_000, by: 25) {
                let length = CapsuleLyricsFit.length(forTextWidth: w, showsArtwork: true)
                XCTAssertGreaterThanOrEqual(length, previous)
                XCTAssertLessThanOrEqual(length, CapsuleLyricsFit.maximumLength)
                previous = length
            }
            XCTAssertEqual(
                CapsuleLyricsFit.length(forTextWidth: .infinity, showsArtwork: true), CapsuleLyricsFit.baseLength)
            XCTAssertFalse(CapsuleLyricsFit.fits(textWidth: 900, showsArtwork: false))
        }

        @Test func testActivityLengthFollowsTheLineOnlyForLyrics() {
            XCTAssertEqual(CapsuleContent.lyrics.activityLength(lineWidth: nil), CapsuleLyricsFit.baseLength)
            XCTAssertEqual(
                CapsuleContent.lyrics.activityLength(lineWidth: 450), 450 + CapsuleLyricsFit.chrome(showsArtwork: false)
            )
            XCTAssertEqual(
                CapsuleContent.albumLyrics.activityLength(lineWidth: 450),
                450 + CapsuleLyricsFit.chrome(showsArtwork: true))
            XCTAssertEqual(CapsuleContent.visualizer.activityLength(lineWidth: 450), NotchMetrics.floatingActivityWidth)
            XCTAssertEqual(
                CapsuleContent.albumVisualizer.activityLength(lineWidth: 450), NotchMetrics.floatingActivityWidth)
        }

        @Test func testTheLongestCapsuleFitsThePanelEverywhere() {
            for (_, screen) in IslandPlacementTests.screens {
                for placement in IslandPlacement.presets {
                    let (metrics, layout) = IslandPlacementTests.metrics(screen, placement)
                    let longest = metrics.with(activityLength: 10_000)
                    XCTAssertEqual(longest.activityLength, NotchMetrics.floatingMaxActivityLength)
                    // Same panel whatever the line: no relayout while lyrics play.
                    XCTAssertEqual(longest.panelFrame(in: layout), metrics.panelFrame(in: layout))
                    let pill = longest.pillSize(for: .ambientPulse)
                    XCTAssertLessThanOrEqual(pill.width, longest.panelSize.width)
                    XCTAssertLessThanOrEqual(pill.height, longest.panelSize.height)
                }
            }
        }

        @Test func testUprightCapsuleDoesNotWidenThePanel() {
            let (side, _) = IslandPlacementTests.metrics(IslandPlacementTests.laptop, .leftSide)
            XCTAssertTrue(side.isVerticalCapsule)
            XCTAssertLessThan(side.maxExtent.width, NotchMetrics.floatingMaxActivityLength)
        }

        // MARK: Open island content

        @Test func testPanelContentChoicesAndFallback() {
            XCTAssertEqual(PanelContent(persisted: nil), .lyricsVisualizer)
            XCTAssertEqual(PanelContent(persisted: "nonsense"), .lyricsVisualizer)
            for content in PanelContent.allCases {
                XCTAssertEqual(PanelContent(persisted: content.rawValue), content)
                XCTAssertEqual(content.resolved(hasLyrics: false), .visualizer)
                XCTAssertEqual(content.resolved(hasLyrics: true), content)
                XCTAssertFalse(content.displayName.isEmpty)
                XCTAssertFalse(content.symbolName.isEmpty)
            }
            XCTAssertEqual(PanelContent.allCases.map(\.displayName), ["Lyrics + Visualizer", "Lyrics", "Visualizer"])
            XCTAssertTrue(PanelContent.lyrics.showsLyrics)
            XCTAssertTrue(PanelContent.lyricsVisualizer.showsLyrics)
            XCTAssertFalse(PanelContent.visualizer.showsLyrics)
        }

        // MARK: Capsule visualizer dynamics

        private func run(_ dynamics: inout LevelDynamics, level: Float, seconds: Float, beat: Float = 0) {
            let frames = Int(seconds * 60)
            let input = [Float](repeating: level, count: dynamics.count)
            for _ in 0..<max(frames, 1) { dynamics.process(input, beat: beat, deltaTime: 1.0 / 60) }
        }

        @Test func testLoudFlatSoundRestsLowInsteadOfFillingTheStrip() {
            for level: Float in [0.5, 0.7, 0.9, 1] {
                var dynamics = LevelDynamics(count: 24, tuning: .capsule)
                run(&dynamics, level: level, seconds: 6)
                let first = dynamics.output[0]
                for value in dynamics.output {
                    XCTAssertLessThanOrEqual(value, LevelDynamics.Tuning.capsule.restingLevel + 0.01, "level \(level)")
                    XCTAssertEqual(value, first, accuracy: 0.001)
                }
            }
        }

        @Test func testLoudShapedSoundShowsItsShape() {
            // Mastered loud: every band between 0.75 and 0.95. The shape must
            // come through, not a flat band.
            var dynamics = LevelDynamics(count: 24, tuning: .capsule)
            let input: [Float] = (0..<24).map { 0.75 + 0.2 * Float(sin(Double.pi * (Double($0) + 0.5) / 24)) }
            for _ in 0..<(6 * 60) { dynamics.process(input, beat: 0, deltaTime: 1.0 / 60) }
            let tallest = dynamics.output.max() ?? 0
            let shortest = dynamics.output.min() ?? 0
            XCTAssertLessThan(shortest, 0.05, "the quiet ends drop to a line")
            XCTAssertGreaterThan(tallest - shortest, 0.25)
            XCTAssertGreaterThan(dynamics.output[11], dynamics.output[3])
            XCTAssertLessThan(dynamics.output.reduce(0, +) / 24, 0.3)
        }

        @Test func testDenseLoudMusicNeverStaysFull() {
            // Hits across the whole spectrum every 150 ms, with a kick each
            // time: in 2.3.0 the strip averaged ~0.88 full.
            var dynamics = LevelDynamics(count: 24, tuning: .capsule)
            var means: [Float] = []
            var tallest: Float = 0
            for frame in 0..<(8 * 60) {
                let time = Double(frame) / 60
                let hit = time.truncatingRemainder(dividingBy: 0.15) < 0.07
                dynamics.process([Float](repeating: hit ? 1 : 0.55, count: 24), beat: hit ? 1 : 0, deltaTime: 1.0 / 60)
                if time > 5 {
                    means.append(dynamics.output.reduce(0, +) / 24)
                    tallest = max(tallest, dynamics.output.max() ?? 0)
                }
            }
            let mean = means.reduce(0, +) / Float(means.count)
            XCTAssertLessThan(mean, 0.45, "the strip keeps room above it")
            XCTAssertGreaterThan(tallest, 0.4, "the hits still show")
            XCTAssertGreaterThan((means.max() ?? 0) - (means.min() ?? 0), 0.15, "and it moves")
        }

        @Test func testAHitAfterQuietStillReachesTheTop() {
            var dynamics = LevelDynamics(count: 24, tuning: .capsule)
            run(&dynamics, level: 0.3, seconds: 4)
            var hit = [Float](repeating: 0.3, count: 24)
            for i in 9...14 { hit[i] = 1 }
            dynamics.process(hit, beat: 1, deltaTime: 1.0 / 60)
            XCTAssertEqual(dynamics.output[12], 1, accuracy: 0.001)
            XCTAssertLessThan(dynamics.output[0], 0.35)
        }

        @Test func testHitsJumpUpAtOnceAndFallBackQuickly() {
            var dynamics = LevelDynamics(count: 24, tuning: .capsule)
            run(&dynamics, level: 0.4, seconds: 4)
            let resting = dynamics.output[12]
            run(&dynamics, level: 0.95, seconds: 1.0 / 60)
            let hit = dynamics.output[12]
            XCTAssertGreaterThan(hit, resting + 0.5, "one frame is enough")
            XCTAssertEqual(hit, 1, accuracy: 0.001)
            run(&dynamics, level: 0.4, seconds: 0.35)
            XCTAssertLessThan(dynamics.output[12], resting + 0.1, "back down within about a third of a second")
        }

        @Test func testKickLiftsTheMiddleMost() {
            var dynamics = LevelDynamics(count: 24, tuning: .capsule)
            run(&dynamics, level: 0.5, seconds: 4)
            let before = dynamics.output
            run(&dynamics, level: 0.5, seconds: 1.0 / 60, beat: 1)
            let middleLift = dynamics.output[11] - before[11]
            let edgeLift = dynamics.output[0] - before[0]
            XCTAssertGreaterThan(middleLift, 0.1)
            XCTAssertGreaterThan(edgeLift, 0)
            XCTAssertGreaterThan(middleLift, edgeLift * 2)
        }

        @Test func testSilenceAndGarbageStayQuietAndBounded() {
            var dynamics = LevelDynamics(count: 24, tuning: .capsule)
            run(&dynamics, level: 0, seconds: 2, beat: 1)
            XCTAssertTrue(dynamics.output.allSatisfy { $0 == 0 }, "a beat with no sound draws nothing")
            let garbage: [Float] = [.nan, .infinity, -.infinity, -3, 7] + [Float](repeating: 0.5, count: 19)
            for _ in 0..<120 { dynamics.process(garbage, beat: .nan, deltaTime: .nan) }
            for value in dynamics.output {
                XCTAssertTrue(value.isFinite && value >= 0 && value <= 1)
            }
            // Short input reads as silence past its end; longer is cut.
            dynamics.process([Float](repeating: 1, count: 3), beat: 0, deltaTime: 1.0 / 60)
            dynamics.process([Float](repeating: 1, count: 40), beat: 0, deltaTime: 1.0 / 60)
            XCTAssertEqual(dynamics.count, 24)
            dynamics.decay(factor: 0)
            XCTAssertTrue(dynamics.output.allSatisfy { $0 == 0 })
            var empty = LevelDynamics(count: 0, tuning: .capsule)
            empty.process([1, 1], beat: 1, deltaTime: 1.0 / 60)
            XCTAssertEqual(empty.count, 0)
        }

        @Test func testDynamicsWidenTheRangeBetweenQuietAndLoudBars() {
            // Same mix, louder in the middle: the difference between bars
            // grows (that's what makes the shape readable).
            var dynamics = LevelDynamics(count: 24, tuning: .capsule)
            let input: [Float] = (0..<24).map { 0.55 + 0.4 * Float(sin(Double.pi * (Double($0) + 0.5) / 24)) }
            for _ in 0..<240 { dynamics.process(input, beat: 0, deltaTime: 1.0 / 60) }
            let rawSpread = (input.max() ?? 0) - (input.min() ?? 0)
            let shapedSpread = (dynamics.output.max() ?? 0) - (dynamics.output.min() ?? 0)
            XCTAssertGreaterThan(
                shapedSpread / max(dynamics.output.max() ?? 1, 1e-6),
                rawSpread / max(input.max() ?? 1, 1e-6))
        }
    }
}

extension CoveSuite {
    struct PanelLyricsSizeTests {
        @Test func testOpenIslandLyricsAreLargerThanBefore() {
            // 2.3.2 used 13 pt over the visualizer and 16 pt alone.
            XCTAssertGreaterThanOrEqual(PanelLyricsSize.overVisualizer, 13 * 1.25)
            XCTAssertGreaterThanOrEqual(PanelLyricsSize.alone, 16 * 1.25)
            XCTAssertGreaterThan(PanelLyricsSize.alone, PanelLyricsSize.overVisualizer)
            XCTAssertEqual(PanelLyricsSize.fontSize(alone: true), PanelLyricsSize.alone)
            XCTAssertEqual(PanelLyricsSize.fontSize(alone: false), PanelLyricsSize.overVisualizer)
            // Even shrunk as far as it goes, a line stays bigger than the old size.
            XCTAssertGreaterThan(PanelLyricsSize.overVisualizer * PanelLyricsSize.minimumScale, 13)
            XCTAssertGreaterThanOrEqual(PanelLyricsSize.alone * PanelLyricsSize.minimumScale, 16)
        }

        @Test func testLongestLyricsStillFitTheSmallestArea() {
            for alone in [false, true] {
                let size = PanelLyricsSize.fontSize(alone: alone)
                XCTAssertTrue(PanelLyricsSize.fits(fontSize: size), "alone=\(alone)")
                // A one-row line and the next line fit at full size.
                XCTAssertLessThanOrEqual(
                    PanelLyricsSize.height(fontSize: size, lines: 1),
                    PanelLyricsSize.smallestArea)
            }
            // Over the visualizer even a two-row line fits without shrinking.
            XCTAssertLessThanOrEqual(
                PanelLyricsSize.height(fontSize: PanelLyricsSize.overVisualizer, lines: 2),
                PanelLyricsSize.smallestArea)
            // The check bites: much larger text would not fit.
            XCTAssertFalse(PanelLyricsSize.fits(fontSize: 26))
            XCTAssertGreaterThan(
                PanelLyricsSize.height(fontSize: 20, lines: 2),
                PanelLyricsSize.height(fontSize: 20, lines: 1))
        }
    }
}

import Foundation
import Testing

@testable import CoveCore

// Tests for lyric options: translation pairing, persisted choices, text sizes, colours.
extension CoveSuite {
    /// 2.3.4: Settings › Lyrics (layout, light-up, size, position, colour,
    /// translations, timing), per-song nudges, the word-by-word sweep and the
    /// scrolling sheet.
    struct LyricOptionsTests {
        // MARK: Translations

        @Test func testLinesSharingAStampBecomeALineAndItsTranslation() {
            let lrc = "[00:10.00]Hello\n[00:10.00]Bonjour\n[00:15.00]World\n[00:15.00]Monde\n[00:20.00]Alone"
            let lyrics = Lyrics(lines: LRCParser.parse(lrc), timing: .synced, source: "t")
            XCTAssertEqual(lyrics.lines.map(\.text), ["Hello", "World", "Alone"])
            XCTAssertEqual(lyrics.lines.map(\.sub), ["Bonjour", "Monde", ""])
            // Before, the translation (the last line with the stamp) won and
            // the original words never showed.
            let moment = lyrics.moment(at: 11, duration: 60)
            XCTAssertEqual(moment.text, "Hello")
            XCTAssertEqual(moment.sub, "Bonjour")
            XCTAssertEqual(moment.nextText, "World")
            XCTAssertEqual(lyrics.moment(at: 21, duration: 60).sub, "")
        }

        @Test func testPairingEdgeCases() {
            func paired(_ lines: [LyricLine]) -> [LyricLine] {
                Lyrics(lines: lines, timing: .synced, source: "t").lines
            }
            // A break sharing a stamp with words is dropped.
            XCTAssertEqual(
                paired([LyricLine(time: 5, text: ""), LyricLine(time: 5, text: "words")]),
                [LyricLine(time: 5, text: "words")])
            // Two breaks stay one break.
            XCTAssertEqual(
                paired([LyricLine(time: 5, text: ""), LyricLine(time: 5, text: "")]),
                [LyricLine(time: 5, text: "")])
            // A duplicated line isn't its own translation.
            XCTAssertEqual(
                paired([LyricLine(time: 5, text: "same"), LyricLine(time: 5, text: "same")]),
                [LyricLine(time: 5, text: "same")])
            // Three at once: the rest join as the sub-line, in file order.
            XCTAssertEqual(
                paired([LyricLine(time: 5, text: "a"), LyricLine(time: 5, text: "b"), LyricLine(time: 5, text: "c")]),
                [LyricLine(time: 5, text: "a", sub: "b / c")])
            // Lines a few milliseconds apart are not pairs.
            XCTAssertEqual(paired([LyricLine(time: 5, text: "a"), LyricLine(time: 5.01, text: "b")]).count, 2)
            XCTAssertTrue(paired([]).isEmpty)
        }

        // MARK: Choices

        @Test func testChoicesPersistAndFallBack() {
            for layout in LyricLayout.allCases { XCTAssertEqual(LyricLayout(persisted: layout.rawValue), layout) }
            for alignment in LyricAlignment.allCases {
                XCTAssertEqual(LyricAlignment(persisted: alignment.rawValue), alignment)
            }
            for size in LyricTextSize.allCases { XCTAssertEqual(LyricTextSize(persisted: size.rawValue), size) }
            for sweep in LyricSweep.allCases { XCTAssertEqual(LyricSweep(persisted: sweep.rawValue), sweep) }
            XCTAssertEqual(LyricLayout(persisted: nil), .lineAndNext, "unchanged look by default")
            XCTAssertEqual(LyricAlignment(persisted: "middle"), .automatic)
            XCTAssertEqual(LyricTextSize(persisted: ""), .standard)
            XCTAssertEqual(LyricSweep(persisted: "Kinetic"), .smooth)
            // Every choice has a name of its own.
            XCTAssertEqual(Set(LyricLayout.allCases.map(\.displayName)).count, LyricLayout.allCases.count)
            XCTAssertEqual(Set(LyricSweep.allCases.map(\.displayName)).count, LyricSweep.allCases.count)
            XCTAssertEqual(LyricAlignment.automatic.resolved(layoutDefault: .centre), .centre)
            XCTAssertEqual(LyricAlignment.automatic.resolved(layoutDefault: .automatic), .left)
            XCTAssertEqual(LyricAlignment.left.resolved(layoutDefault: .centre), .left)
            XCTAssertEqual(LyricAlignment.centre.resolved(layoutDefault: .left), .centre)
        }

        @Test func testEveryTextSizeFitsTheSmallestLyricArea() {
            for size in LyricTextSize.allCases {
                for alone in [false, true] {
                    let font = PanelLyricsSize.fontSize(alone: alone, size: size)
                    XCTAssertTrue(
                        PanelLyricsSize.fits(fontSize: font, shrinkLimit: PanelLyricsSize.shrinkLimit(for: size)),
                        "\(size) alone=\(alone)")
                    XCTAssertLessThanOrEqual(
                        PanelLyricsSize.height(fontSize: font, lines: 1), PanelLyricsSize.smallestArea)
                }
            }
            XCTAssertLessThan(
                PanelLyricsSize.fontSize(alone: true, size: .smaller), PanelLyricsSize.fontSize(alone: true))
            XCTAssertGreaterThan(
                PanelLyricsSize.fontSize(alone: true, size: .larger), PanelLyricsSize.fontSize(alone: true))
            XCTAssertEqual(PanelLyricsSize.fontSize(alone: false, size: .standard), PanelLyricsSize.overVisualizer)
            // Larger without giving more back would not fit.
            XCTAssertFalse(PanelLyricsSize.fits(fontSize: PanelLyricsSize.fontSize(alone: true, size: .larger)))
            // Smaller is still readable.
            XCTAssertGreaterThanOrEqual(
                PanelLyricsSize.fontSize(alone: false, size: .smaller) * PanelLyricsSize.minimumScale, 11)
        }

        @Test func testPlainColoursAreWhiteAndReadable() {
            let plain = LyricTint.plain
            XCTAssertGreaterThanOrEqual(LyricTint.luminance(plain.sung), LyricTint.minimumLuminance)
            XCTAssertGreaterThanOrEqual(LyricTint.luminance(plain.sungEnd), LyricTint.minimumLuminance)
            XCTAssertLessThan(plain.unsung.alpha, 1)
            XCTAssertGreaterThan(plain.overVisualizer.unsung.alpha, plain.unsung.alpha)
        }

        // MARK: Timing

        @Test func testGlobalTimingSnapsAndLabels() {
            XCTAssertEqual(LyricsTiming.clamped(0.26), 0.3, accuracy: 1e-9)
            XCTAssertEqual(LyricsTiming.clamped(-9), -2, accuracy: 1e-9)
            XCTAssertEqual(LyricsTiming.clamped(.nan), 0)
            XCTAssertEqual(LyricsTiming.clamped(.infinity), 0)
            XCTAssertEqual(LyricsTiming.label(0), "On time")
            XCTAssertEqual(LyricsTiming.label(0.04), "On time")
            XCTAssertEqual(LyricsTiming.label(0.3), "0.3 s earlier")
            XCTAssertEqual(LyricsTiming.label(-1), "1.0 s later")
        }

        @Test func testPerSongNudges() {
            var nudges = LyricsNudges()
            let key = LyricsNudges.key(title: "Song (Remastered 2011)", artist: "Band feat. Guest")
            XCTAssertEqual(key, LyricsNudges.key(title: "song", artist: "band"), "decoration and case don't matter")
            XCTAssertNil(LyricsNudges.key(title: "  ", artist: "Band"))
            guard let key else { return }
            XCTAssertEqual(nudges.value(for: key), 0)
            XCTAssertEqual(nudges.value(for: nil), 0)
            XCTAssertEqual(nudges.nudge(key, by: LyricsNudges.step), 0.25, accuracy: 1e-9)
            XCTAssertEqual(nudges.nudge(key, by: LyricsNudges.step), 0.5, accuracy: 1e-9)
            XCTAssertEqual(nudges.nudge(key, by: -1), -0.5, accuracy: 1e-9)
            // Back to zero forgets the song.
            nudges.nudge(key, by: 0.5)
            XCTAssertTrue(nudges.values.isEmpty)
            XCTAssertTrue(nudges.order.isEmpty)
            // Clamped, and non-finite steps ignored.
            XCTAssertEqual(nudges.nudge(key, by: 100), LyricsNudges.limit, accuracy: 1e-9)
            XCTAssertEqual(nudges.nudge(key, by: .nan), LyricsNudges.limit, accuracy: 1e-9)
            nudges.reset(key)
            XCTAssertEqual(nudges.value(for: key), 0)
            XCTAssertEqual(nudges.nudge("", by: 1), 0, "no key, no nudge")
        }

        @Test func testNudgesForgetTheOldestAndSurviveBadSavedData() {
            var nudges = LyricsNudges()
            for index in 0..<(LyricsNudges.capacity + 30) {
                nudges.nudge("song\(index)", by: 0.25)
            }
            XCTAssertEqual(nudges.values.count, LyricsNudges.capacity)
            XCTAssertEqual(nudges.order.count, LyricsNudges.capacity)
            XCTAssertEqual(nudges.value(for: "song0"), 0, "oldest forgotten")
            XCTAssertEqual(nudges.value(for: "song\(LyricsNudges.capacity + 29)"), 0.25, accuracy: 1e-9)
            // Restoring: garbage dropped, values clamped, order repaired.
            let restored = LyricsNudges(
                values: ["a": 0.5, "b": .nan, "": 1, "c": 99, "d": 0.01],
                order: ["c", "zzz", "c", "a"])
            XCTAssertEqual(restored.values.count, 2)
            XCTAssertEqual(restored.value(for: "c"), LyricsNudges.limit, accuracy: 1e-9)
            XCTAssertEqual(restored.order, ["c", "a"])
            let unordered = LyricsNudges(values: ["x": 1, "y": -1], order: [])
            XCTAssertEqual(unordered.order.sorted(), ["x", "y"])
        }

        // MARK: Word by word

        @Test func testWordsSplitAtSpacesAndCJKPerCharacter() {
            XCTAssertEqual(WordWave.tokens(in: "Hello  big world").map(\.text), ["Hello", "big", "world"])
            XCTAssertEqual(WordWave.tokens(in: "Hello  big world").map(\.spaceAfter), [true, true, false])
            XCTAssertEqual(WordWave.tokens(in: "夜に駆ける").map(\.text), ["夜", "に", "駆", "け", "る"])
            XCTAssertTrue(WordWave.tokens(in: "夜に駆ける").allSatisfy { !$0.spaceAfter })
            XCTAssertEqual(WordWave.tokens(in: "你好 世界").map(\.text), ["你好", "世界"], "spaced CJK splits at spaces")
            XCTAssertEqual(WordWave.tokens(in: "Single").map(\.text), ["Single"])
            XCTAssertTrue(WordWave.tokens(in: "   ").isEmpty)
            XCTAssertTrue(WordWave.tokens(in: "").isEmpty)
        }

        @Test func testWordsFillInTurnAndAllFinishWithTheLine() {
            let tokens = WordWave.tokens(in: "I never thought that you would be the one")
            XCTAssertEqual(WordWave.progress(of: tokens, lineProgress: 0), Array(repeating: 0, count: tokens.count))
            XCTAssertEqual(WordWave.progress(of: tokens, lineProgress: 1), Array(repeating: 1, count: tokens.count))
            // Done just before the line ends (the sweep takes 92 % of it,
            // and the last word's window runs 8 % over).
            XCTAssertTrue(WordWave.progress(of: tokens, lineProgress: 0.995).allSatisfy { $0 == 1 })
            XCTAssertFalse(WordWave.progress(of: tokens, lineProgress: 0.9).allSatisfy { $0 == 1 })
            var previous = Array(repeating: 0.0, count: tokens.count)
            for step in 0...200 {
                let shares = WordWave.progress(of: tokens, lineProgress: Double(step) / 200)
                for index in shares.indices {
                    XCTAssertGreaterThanOrEqual(shares[index], previous[index], "never goes back")
                    XCTAssertTrue((0...1).contains(shares[index]))
                    if index > 0 { XCTAssertGreaterThanOrEqual(shares[index - 1], shares[index], "in reading order") }
                }
                previous = shares
            }
            // Overlap: while one word is mid-way, the next has started.
            let mid = WordWave.progress(of: tokens, lineProgress: 0.5)
            XCTAssertGreaterThan(mid.filter { $0 > 0 && $0 < 1 }.count, 1)
            XCTAssertTrue(WordWave.progress(of: [], lineProgress: 0.5).isEmpty)
            XCTAssertEqual(WordWave.progress(of: tokens, lineProgress: .nan), Array(repeating: 0, count: tokens.count))
            XCTAssertEqual(WordWave.progress(of: tokens, lineProgress: 7), Array(repeating: 1, count: tokens.count))
        }

        @Test func testCrestRisesAndSettles() {
            XCTAssertEqual(WordWave.crest(0), 0, accuracy: 1e-12)
            XCTAssertEqual(WordWave.crest(1), 0, accuracy: 1e-9)
            XCTAssertEqual(WordWave.crest(0.5), 1, accuracy: 1e-12)
            XCTAssertEqual(WordWave.crest(.nan), 0)
            XCTAssertEqual(WordWave.crest(-3), 0, accuracy: 1e-12)
            XCTAssertLessThanOrEqual(WordWave.lift(fontSize: 20), 3.5, "a small rise, not a bounce")
            XCTAssertEqual(WordWave.lift(fontSize: -4), 0)
        }

        @Test func testWordsWrapAndShrinkToFit() {
            let widths: [Double] = [40, 30, 50, 20]
            let gaps: [Double] = [5, 5, 5, 0]
            XCTAssertEqual(WordWave.rows(widths: widths, gaps: gaps, maxWidth: 200), 1)
            XCTAssertEqual(WordWave.rows(widths: widths, gaps: gaps, maxWidth: 80), 2)
            XCTAssertEqual(WordWave.rows(widths: widths, gaps: gaps, maxWidth: 50), 4)
            XCTAssertEqual(WordWave.rows(widths: [], gaps: [], maxWidth: 80), 0)
            XCTAssertEqual(
                WordWave.fitScale(widths: widths, gaps: gaps, maxWidth: 200, maxRows: 1, minimumScale: 0.6), 1)
            // 155 wide in 130: shrinks to about 130 / 155.
            if let scale = WordWave.fitScale(widths: widths, gaps: gaps, maxWidth: 130, maxRows: 1, minimumScale: 0.6) {
                XCTAssertLessThan(scale, 1)
                XCTAssertGreaterThanOrEqual(scale, 0.6)
                XCTAssertEqual(
                    WordWave.rows(widths: widths.map { $0 * scale }, gaps: gaps.map { $0 * scale }, maxWidth: 130), 1)
                XCTAssertEqual(scale, 130.0 / 155.0, accuracy: 0.01)
            } else {
                Issue.record("should fit at a smaller scale")
            }
            XCTAssertNil(WordWave.fitScale(widths: widths, gaps: gaps, maxWidth: 40, maxRows: 1, minimumScale: 0.8))
            XCTAssertNil(
                WordWave.fitScale(widths: [300], gaps: [0], maxWidth: 100, maxRows: 4, minimumScale: 0.5),
                "a word wider than a row never fits")
            XCTAssertNil(WordWave.fitScale(widths: widths, gaps: gaps, maxWidth: .nan, maxRows: 1, minimumScale: 0.6))
            XCTAssertNil(WordWave.fitScale(widths: [], gaps: [], maxWidth: 100, maxRows: 1, minimumScale: 0.6))
        }

        // MARK: Scrolling sheet

        static let song = Lyrics(
            lines: [
                LyricLine(time: 8, text: "one", sub: "uno"), LyricLine(time: 11, text: "two"),
                LyricLine(time: 14, text: ""), LyricLine(time: 15, text: ""),  // long break (to 30), one row
                LyricLine(time: 30, text: "three"), LyricLine(time: 33, text: ""),  // short break (to 34), no row
                LyricLine(time: 34, text: "four"), LyricLine(time: 37, text: ""),  // outro
            ], timing: .synced, source: "t")

        static func sheet(subs: Bool = true) -> LyricSheet {
            LyricSheet(lyrics: song, rowHeight: 26, subHeight: 16, pauseHeight: 19, gap: 4, showsSubs: subs)
        }

        @Test func testSheetRowsCoverWordsAndLongBreaksOnly() {
            let sheet = Self.sheet()
            XCTAssertEqual(sheet.rows.map(\.line), [-1, 0, 1, 2, 4, 6, 7])
            XCTAssertEqual(sheet.rows.map(\.kind), [.pause, .words, .words, .pause, .words, .words, .pause])
            XCTAssertEqual(sheet.rows[1].height, 26 + 16, "room for the translation")
            XCTAssertTrue(sheet.rows[1].hasSub)
            XCTAssertEqual(Self.sheet(subs: false).rows[1].height, 26)
            // Stacked top to bottom without overlap.
            for index in sheet.rows.indices.dropFirst() {
                XCTAssertEqual(
                    sheet.rows[index].top, sheet.rows[index - 1].top + sheet.rows[index - 1].height + 4, accuracy: 1e-9)
            }
            // No intro row when the words start at once.
            let quick = LyricSheet(
                lyrics: Lyrics(lines: [LyricLine(time: 0.1, text: "go")], timing: .synced, source: "t"),
                rowHeight: 26, subHeight: 16, pauseHeight: 19, gap: 4, showsSubs: true)
            XCTAssertEqual(quick.rows.map(\.kind), [.words])
            let empty = LyricSheet(
                lyrics: Lyrics(lines: [], timing: .synced, source: "t"),
                rowHeight: 26, subHeight: 16, pauseHeight: 19, gap: 4, showsSubs: true)
            XCTAssertTrue(empty.rows.isEmpty)
            XCTAssertNil(empty.focus(for: .silent))
            XCTAssertEqual(empty.window(around: 3), 0..<0)
        }

        @Test func testSheetFollowsTheSongIntoEveryRow() {
            let sheet = Self.sheet()
            func focusLine(_ seconds: Double) -> Int? {
                sheet.focus(for: Self.song.moment(at: seconds, duration: 60)).map { sheet.rows[$0].line }
            }
            XCTAssertEqual(focusLine(2), -1, "intro dots")
            XCTAssertEqual(focusLine(9), 0)
            XCTAssertEqual(focusLine(12), 1)
            XCTAssertEqual(focusLine(14.5), 2, "long break: its dots")
            XCTAssertEqual(focusLine(20), 2, "second break of the run: same dots")
            XCTAssertEqual(focusLine(31), 4)
            XCTAssertEqual(focusLine(33.5), 4, "short break keeps the line")
            XCTAssertEqual(focusLine(35), 6)
            XCTAssertEqual(focusLine(50), 7, "outro dots")
            // The focus only ever moves down while the song plays.
            var last = -1
            var time = 0.0
            while time < 60 {
                if let focus = sheet.focus(for: Self.song.moment(at: time, duration: 60)) {
                    XCTAssertGreaterThanOrEqual(focus, last)
                    last = focus
                }
                time += 0.25
            }
        }

        @Test func testSheetPlacesTheSungLineAndFadesTheRest() {
            let sheet = Self.sheet()
            for focus in sheet.rows.indices {
                let shift = sheet.shift(focus: focus, viewport: 74)
                XCTAssertEqual(sheet.rows[focus].centre + shift, 74 * LyricSheet.focusPoint, accuracy: 1e-9)
                let window = sheet.window(around: focus)
                XCTAssertTrue(window.contains(focus))
                XCTAssertLessThanOrEqual(window.count, 2 * LyricSheet.reach + 1)
                XCTAssertGreaterThanOrEqual(window.lowerBound, 0)
                XCTAssertLessThanOrEqual(window.upperBound, sheet.rows.count)
            }
            XCTAssertEqual(sheet.shift(focus: 99, viewport: 74), 0)
            XCTAssertEqual(LyricSheet.style(distance: 0).opacity, 1)
            XCTAssertEqual(LyricSheet.style(distance: 0).scale, 1, "the sung line never grows past its row")
            var previous = LyricSheet.style(distance: 0)
            for distance in 1...6 {
                let style = LyricSheet.style(distance: distance)
                XCTAssertLessThanOrEqual(style.opacity, previous.opacity)
                XCTAssertLessThanOrEqual(style.scale, previous.scale)
                XCTAssertEqual(style.opacity, LyricSheet.style(distance: -distance).opacity, "symmetric")
                XCTAssertGreaterThan(style.opacity, 0)
                previous = style
            }
            // The ripple: further rows start later, up to a limit.
            XCTAssertEqual(LyricSheet.delay(distance: 0), 0)
            XCTAssertLessThan(LyricSheet.delay(distance: 1), LyricSheet.delay(distance: 2))
            XCTAssertEqual(LyricSheet.delay(distance: -3), LyricSheet.delay(distance: 3))
            XCTAssertEqual(LyricSheet.delay(distance: 40), LyricSheet.delay(distance: 4))
            XCTAssertLessThanOrEqual(LyricSheet.delay(distance: 40), 0.25)
            // Next line glides; a seek or fresh lyrics snap.
            XCTAssertFalse(LyricSheet.isJump(from: 3, to: 4))
            XCTAssertFalse(LyricSheet.isJump(from: 4, to: 3))
            XCTAssertTrue(LyricSheet.isJump(from: 3, to: 12))
            XCTAssertTrue(LyricSheet.isJump(from: nil, to: 0))
        }

        @Test func testSheetHeightsFitTheLyricArea() {
            for size in LyricTextSize.allCases {
                let font = PanelLyricsSize.fontSize(alone: true, size: size)
                let row = PanelLyricsSize.sheetRowHeight(fontSize: font)
                // The sung row plus a good part of its neighbours shows.
                XCTAssertLessThan(row * 2, PanelLyricsSize.smallestArea, "\(size)")
                XCTAssertGreaterThanOrEqual(row, font * 1.2)
                XCTAssertLessThan(PanelLyricsSize.sheetSubHeight(fontSize: font), row)
                XCTAssertLessThan(PanelLyricsSize.sheetPauseHeight(fontSize: font), row)
            }
        }
    }
}

extension CoveSuite {
    /// 2.3.5: hover controls that stay while the pointer reaches them, and
    /// lyrics and visualizer both visible in the open island.
    struct HoverAndBlendTests {
        @Test func testControlsAppearOnlyFromTheArtwork() {
            var hover = HoverReveal()
            XCTAssertFalse(hover.update(onArtwork: false, onControls: true, now: 0), "a hidden bar can't be hovered")
            XCTAssertTrue(hover.update(onArtwork: true, onControls: false, now: 1))
            XCTAssertNil(hover.deadline)
        }

        @Test func testControlsStayWhileThePointerIsOnThem() {
            var hover = HoverReveal()
            hover.update(onArtwork: true, onControls: false, now: 0)
            // Straight onto the volume / progress bar, and dragging along it.
            for step in 1...50 {
                XCTAssertTrue(hover.update(onArtwork: false, onControls: true, now: Double(step) * 0.1))
                XCTAssertNil(hover.deadline)
            }
        }

        @Test func testCrossingTheGapGetsAGrace() {
            var hover = HoverReveal()
            hover.update(onArtwork: true, onControls: false, now: 10)
            // Off the cover, over the lyrics for a moment, then onto the bar.
            XCTAssertTrue(hover.update(onArtwork: false, onControls: false, now: 10.1))
            XCTAssertEqual(hover.deadline ?? 0, 10.1 + HoverReveal.grace, accuracy: 1e-9)
            XCTAssertTrue(hover.update(onArtwork: false, onControls: false, now: 10.3))
            XCTAssertEqual(hover.deadline ?? 0, 10.1 + HoverReveal.grace, accuracy: 1e-9, "the grace doesn't restart")
            XCTAssertTrue(hover.update(onArtwork: false, onControls: true, now: 10.4))
            XCTAssertNil(hover.deadline)
            // Leaving everything for longer than the grace hides them.
            XCTAssertTrue(hover.update(onArtwork: false, onControls: false, now: 11))
            XCTAssertFalse(hover.update(onArtwork: false, onControls: false, now: 11 + HoverReveal.grace + 0.01))
            XCTAssertNil(hover.deadline)
            // And once hidden, the bar alone doesn't bring them back.
            XCTAssertFalse(hover.update(onArtwork: false, onControls: true, now: 12))
        }

        @Test func testResetAndBadClocks() {
            var hover = HoverReveal()
            hover.update(onArtwork: true, onControls: false, now: 0)
            hover.reset()
            XCTAssertFalse(hover.isShown)
            XCTAssertNil(hover.deadline)
            hover.update(onArtwork: true, onControls: false, now: 0)
            XCTAssertFalse(hover.update(onArtwork: false, onControls: false, now: .nan))
            XCTAssertEqual(hover, HoverReveal())
        }

        @Test func testLyricsNoLongerHideTheVisualizer() {
            // 2.3.4: 40 % bars under a 55 % black band, so 18 % showed.
            let before = 0.4 * (1 - 0.55)
            XCTAssertGreaterThanOrEqual(PanelBlend.visibleBehindLyrics, before * 3)
            XCTAssertGreaterThanOrEqual(PanelBlend.visibleBehindLyrics, 0.55)
            // Still a step down from the visualizer alone, so the words lead.
            XCTAssertLessThan(PanelBlend.visualizerUnderLyrics, 1)
            XCTAssertLessThanOrEqual(PanelBlend.veil, 0.25)
            // The words carry their own contrast instead.
            XCTAssertGreaterThanOrEqual(PanelBlend.outlineOpacity, 0.8)
            XCTAssertGreaterThan(PanelBlend.haloRadiusPerPoint * Double(PanelLyricsSize.overVisualizer), 3)
            XCTAssertGreaterThanOrEqual(
                LyricTint.luminance(LyricTint.plain.overVisualizer.sung), LyricTint.minimumLuminance)
        }
    }
}

import Foundation
import Testing

@testable import CoveCore

#if canImport(CoreGraphics)
    import CoreGraphics
#endif
// Tests for lyrics (LRC parsing, timing), audio-source priority, island modes and mod sessions.
extension CoveSuite {
    struct LyricsTests {
        @Test func testLRCParsesStampsFormatsAndMetadata() {
            let text = """
                [ar:Someone]
                [ti:Song]
                [00:01.50]First line
                [00:03]Second line
                [00:05.123]Third
                [01:02:50]Colon hundredths
                [00:07.20][00:09.40]Chorus twice
                [00:11.00]
                not a lyric line
                [xx:yy]junk
                """
            let lines = LRCParser.parse(text)
            XCTAssertEqual(
                lines.map(\.text),
                ["First line", "Second line", "Third", "Chorus twice", "Chorus twice", "", "Colon hundredths"])
            guard lines.count == 7 else { return }
            XCTAssertEqual(lines[0].time, 1.5, accuracy: 1e-9)
            XCTAssertEqual(lines[1].time, 3, accuracy: 1e-9)
            XCTAssertEqual(lines[2].time, 5.123, accuracy: 1e-9)
            XCTAssertEqual(lines[3].time, 7.2, accuracy: 1e-9)
            XCTAssertEqual(lines[4].time, 9.4, accuracy: 1e-9)
            XCTAssertTrue(lines[5].isBreak)
            XCTAssertEqual(lines[6].time, 62.5, accuracy: 1e-9)
        }

        @Test func testLRCOffsetWordStampsAndCRLF() {
            let text = "[offset:+500]\r\n[00:10.00]<00:10.00>Hello <00:10.50>world\r\n[00:00.20]early"
            let lines = LRCParser.parse(text)
            XCTAssertEqual(lines.count, 2)
            guard lines.count == 2 else { return }
            XCTAssertEqual(lines[0].text, "early")
            XCTAssertEqual(lines[0].time, 0, accuracy: 1e-9, "never negative")
            XCTAssertEqual(lines[1].text, "Hello world")
            XCTAssertEqual(lines[1].time, 9.5, accuracy: 1e-9)
            XCTAssertEqual(LRCParser.parse("[offset:-250]\n[00:01.00]x").first?.time ?? 0, 1.25, accuracy: 1e-9)
            XCTAssertTrue(LRCParser.parse("").isEmpty)
            XCTAssertTrue(LRCParser.parse("[00:61.00]bad seconds\n[00:1.0]short\n[00:01.0000]long fraction").isEmpty)
            XCTAssertEqual(LRCParser.parse("\u{FEFF}[00:01.00]bom").first?.text, "bom")
        }

        @Test func testTimelineFollowsPosition() {
            let lyrics = Lyrics(
                lines: [
                    LyricLine(time: 10, text: "b"), LyricLine(time: 5, text: "a"),
                    LyricLine(time: 15, text: ""), LyricLine(time: 20, text: "c"),
                ],
                timing: .synced, source: "test")
            XCTAssertEqual(lyrics.lines.map(\.text), ["a", "b", "", "c"], "sorted by time")
            XCTAssertNil(lyrics.index(at: 0))
            XCTAssertEqual(lyrics.text(at: 0), "")
            XCTAssertEqual(lyrics.index(at: 4.8), 0, "shown a quarter second early")
            XCTAssertEqual(lyrics.index(at: 9.99), 1)
            XCTAssertEqual(lyrics.text(at: 16), "", "instrumental break")
            XCTAssertEqual(lyrics.index(at: 1_000), 3)
            XCTAssertNil(lyrics.index(at: .nan))
            XCTAssertEqual(lyrics.nextText(after: nil), "a")
            XCTAssertEqual(lyrics.nextText(after: 1), "c", "skips breaks")
            XCTAssertEqual(lyrics.nextText(after: 3), "")
            XCTAssertFalse(lyrics.isEmpty)
            XCTAssertTrue(Lyrics(lines: [LyricLine(time: 1, text: "")], timing: .synced, source: "t").isEmpty)
        }

        /// "Freaks" (late night drive home) as LRCLIB has it: the words end
        /// at 2:02.93 in a 3:07 track. The screenshot was at 2:06, where the
        /// old view showed a lone note; it's the outro interlude.
        @Test func testMomentsAcrossARealSong() throws {
            let lrc = """
                [00:37.71] Don't kill me, just help me run away
                [00:43.75] From everyone, I need a place to stay
                [00:49.18] Where I can cover up my face
                [00:54.53] Don't cry, I am just a freak
                [01:02.56] I am just a freak
                [01:07.65] I am just a freak
                [01:13.29] I am just a freak
                [01:17.03]\u{20}
                [01:25.22] My head is filled with parasites
                [01:31.86] Black holes cover up my eyes
                [01:37.07] I dream of you almost every night
                [01:42.55] Hopefully, I won't wake up this time
                [01:50.46] I won't wake up this time
                [01:55.60] I won't wake up this time
                [02:01.27] I won't wake up this time
                [02:02.93]\u{20}
                """
            let lyrics = Lyrics(lines: LRCParser.parse(lrc), timing: .synced, source: "LRCLIB")
            XCTAssertEqual(lyrics.lines.count, 16)
            let duration = 187.0

            let intro = lyrics.moment(at: 18, duration: duration)
            XCTAssertNil(intro.index)
            XCTAssertEqual(intro.text, "")
            XCTAssertEqual(intro.nextText, "Don't kill me, just help me run away")
            XCTAssertEqual(try XCTUnwrap(intro.interlude), (18 + Lyrics.lead) / 37.71, accuracy: 1e-9)

            let first = lyrics.moment(at: 40.73 - Lyrics.lead, duration: duration)
            XCTAssertEqual(first.index, 0)
            XCTAssertEqual(first.text, "Don't kill me, just help me run away")
            XCTAssertNil(first.interlude)
            XCTAssertEqual(first.progress, (40.73 - 37.71) / (43.75 - 37.71), accuracy: 1e-9)
            XCTAssertEqual(first.nextText, "From everyone, I need a place to stay")

            // Line 7 to the 8 s break before verse two: an interlude.
            let breakMoment = lyrics.moment(at: 80, duration: duration)
            XCTAssertEqual(breakMoment.text, "")
            XCTAssertEqual(breakMoment.nextText, "My head is filled with parasites")
            XCTAssertEqual(try XCTUnwrap(breakMoment.interlude), (80.25 - 77.03) / (85.22 - 77.03), accuracy: 1e-9)

            // The screenshot: 2:06 of 3:07, the outro.
            let outro = lyrics.moment(at: 126, duration: duration)
            XCTAssertEqual(outro.text, "")
            XCTAssertEqual(outro.nextText, "")
            XCTAssertEqual(try XCTUnwrap(outro.interlude), (126.25 - 122.93) / (187 - 122.93), accuracy: 1e-9)
            XCTAssertEqual(lyrics.moment(at: 500, duration: duration).interlude, 1)
            // Unknown length: the outro is just full.
            XCTAssertEqual(lyrics.moment(at: 126, duration: nil).interlude, 1)

            // The last sung line is swept to the break, not past it.
            let last = lyrics.moment(at: 122, duration: duration)
            XCTAssertEqual(last.text, "I won't wake up this time")
            XCTAssertEqual(last.progress, (122.25 - 121.27) / (122.93 - 121.27), accuracy: 1e-9)
        }

        @Test func testShortBreaksKeepTheLineAndLongLinesCap() {
            let lyrics = Lyrics(
                lines: [
                    LyricLine(time: 5, text: "a"), LyricLine(time: 8, text: ""),
                    LyricLine(time: 9.5, text: "b"), LyricLine(time: 40, text: "c"),
                ],
                timing: .synced, source: "t")
            let short = lyrics.moment(at: 8.5, duration: 60)
            XCTAssertEqual(short.text, "a", "a 1.5 s break keeps the line up")
            XCTAssertEqual(short.progress, 1)
            XCTAssertNil(short.interlude)
            XCTAssertEqual(short.nextText, "b")
            XCTAssertEqual(short.lineID, lyrics.moment(at: 7, duration: 60).lineID)

            // b runs 30 s to the next stamp; the sweep finishes in 10.
            XCTAssertEqual(lyrics.moment(at: 9.25 + 5, duration: 60).progress, 0.5, accuracy: 1e-9)
            XCTAssertEqual(lyrics.moment(at: 30, duration: 60).progress, 1)
            XCTAssertEqual(lyrics.moment(at: 30, duration: 60).text, "b")
            // The last line sweeps to the end of the track, also capped.
            XCTAssertEqual(lyrics.moment(at: 44.75, duration: 50).progress, 0.5, accuracy: 1e-9)

            XCTAssertEqual(lyrics.moment(at: .nan, duration: 60), .silent)
            XCTAssertEqual(Lyrics(lines: [], timing: .synced, source: "t").moment(at: 3, duration: 60), .silent)
            // Interludes and lines never share an id.
            XCTAssertNotEqual(lyrics.moment(at: 1, duration: 60).lineID, lyrics.moment(at: 6, duration: 60).lineID)
        }

        @Test func testMomentInvariantsOnRandomData() {
            var rng = SplitMix(seed: 99)
            for _ in 0..<300 {
                let count = Int(rng.next() % 12) + 1
                let lines = (0..<count).map { _ in
                    LyricLine(
                        time: Double(rng.next() % 2_000) / 10, text: rng.next() % 3 == 0 ? "" : "w\(rng.next() % 9)")
                }
                let lyrics = Lyrics(lines: lines, timing: .synced, source: "t")
                let duration: Double? = rng.next() % 4 == 0 ? nil : 210
                for step in 0..<60 {
                    let position = Double(step) * 4 - 5
                    let moment = lyrics.moment(at: position, duration: duration)
                    XCTAssertTrue((0...1).contains(moment.progress))
                    if let interlude = moment.interlude {
                        XCTAssertTrue((0...1).contains(interlude))
                        XCTAssertEqual(moment.text, "")
                    } else if !moment.text.isEmpty {
                        let index = try? XCTUnwrap(moment.index)
                        XCTAssertEqual(index.map { lyrics.lines[$0].text }, moment.text)
                    }
                    if !moment.nextText.isEmpty, let index = moment.index {
                        XCTAssertTrue(lyrics.lines[(index + 1)...].contains { $0.text == moment.nextText })
                    }
                }
            }
        }

        @Test func testLyricPulseIsGentleAndOffMeansOff() {
            for drive in stride(from: Float(0), through: 1, by: 0.1) {
                for strength in BeatPulse.strengths {
                    let scale = LyricPulse.scale(drive: drive, strength: strength, motion: 1)
                    XCTAssertTrue((1...1.05).contains(scale))
                    XCTAssertTrue((0...2.5).contains(LyricPulse.lift(drive: drive, strength: strength, motion: 1)))
                    XCTAssertTrue((0...0.85).contains(LyricPulse.glow(drive: drive, strength: strength, motion: 1)))
                }
            }
            XCTAssertEqual(LyricPulse.scale(drive: 1, strength: 0, motion: 1), 1)
            XCTAssertEqual(LyricPulse.lift(drive: 1, strength: 1, motion: 0), 0, "gentle mode at zero motion")
            XCTAssertEqual(LyricPulse.glow(drive: 1, strength: 0, motion: 1), 0)
            XCTAssertEqual(LyricPulse.scale(drive: .nan, strength: .infinity, motion: 1), 1)
            XCTAssertGreaterThan(
                LyricPulse.scale(drive: 1, strength: 1.6, motion: 1),
                LyricPulse.scale(drive: 0.3, strength: 1.6, motion: 1))
            for slot in 0..<3 {
                let empty = LyricPulse.dot(slot, progress: 0, breath: 0)
                let full = LyricPulse.dot(slot, progress: 1, breath: 0)
                XCTAssertEqual(empty.opacity, 0.25, accuracy: 1e-9)
                XCTAssertEqual(full.opacity, 1, accuracy: 1e-9)
                XCTAssertGreaterThan(full.scale, empty.scale)
            }
            XCTAssertEqual(LyricPulse.dot(0, progress: 0.34, breath: 0).opacity, 1, accuracy: 1e-9, "dots fill in turn")
            XCTAssertEqual(LyricPulse.dot(2, progress: 0.34, breath: 0).opacity, 0.25, accuracy: 1e-9)
            XCTAssertTrue(LyricPulse.sweep(progress: 0) == (0, 0), "nothing lit")
            XCTAssertTrue(LyricPulse.sweep(progress: 1) == (1, 1), "all lit")
            XCTAssertTrue(LyricPulse.sweep(progress: .nan) == (0, 0))
            var last = (lit: 0.0, unlit: 0.0)
            for step in 0...100 {
                let stops = LyricPulse.sweep(progress: Double(step) / 100)
                XCTAssertTrue(0 <= stops.lit && stops.lit <= stops.unlit && stops.unlit <= 1)
                XCTAssertTrue(stops.lit >= last.lit && stops.unlit >= last.unlit, "only moves forward")
                last = stops
            }
        }

        @Test func testTimelineMatchesLinearScanOnRandomData() {
            var rng = SplitMix(seed: 41)
            for _ in 0..<200 {
                let count = Int(rng.next() % 40)
                let lines = (0..<count).map { i in LyricLine(time: Double(rng.next() % 3000) / 10, text: "l\(i)") }
                let lyrics = Lyrics(lines: lines, timing: .synced, source: "t")
                for _ in 0..<20 {
                    let position = Double(rng.next() % 3200) / 10 - 5
                    let expected = lyrics.lines.lastIndex { $0.time <= position + Lyrics.lead }
                    XCTAssertEqual(lyrics.index(at: position), expected)
                }
            }
        }

        @Test func testEstimatedLyricsSpreadOverTheTrack() throws {
            let plain = "\n\nOne\nTwo is longer than one\n\n\n\nThree\n\n"
            let lyrics = try XCTUnwrap(Lyrics.estimated(plain: plain, duration: 200, source: "Music"))
            XCTAssertEqual(lyrics.timing, .estimated)
            XCTAssertEqual(lyrics.lines.map(\.text), ["One", "Two is longer than one", "", "Three"])
            XCTAssertEqual(lyrics.lines[0].time, 15, accuracy: 1e-9, "after the intro")
            let times = lyrics.lines.map(\.time)
            XCTAssertEqual(times, times.sorted())
            XCTAssertLessThan(times.last ?? 0, 200 - 12)
            XCTAssertGreaterThan(times[2] - times[1], times[1] - times[0], "longer lines last longer")
            XCTAssertNil(Lyrics.estimated(plain: "words", duration: 5, source: "x"))
            XCTAssertNil(Lyrics.estimated(plain: "  \n \n", duration: 200, source: "x"))
            XCTAssertNil(Lyrics.estimated(plain: "words", duration: .infinity, source: "x"))
        }

        /// Spread-out plain lyrics only guess where the voice is, so they
        /// never show the interlude dots (the guessed intro is up to 15 s,
        /// and the dots showed while the song was being sung).
        @Test func testEstimatedLyricsNeverShowDots() throws {
            let plain = "First line here\nSecond line\n\nThird after a gap\nLast line"
            let lyrics = try XCTUnwrap(Lyrics.estimated(plain: plain, duration: 200, source: "Music"))
            XCTAssertGreaterThan(lyrics.lines[0].time, Lyrics.interludeMinimum, "a guessed intro long enough for dots")
            var position = 0.0
            while position <= 210 {
                let moment = lyrics.moment(at: position, duration: 200)
                XCTAssertNil(moment.interlude, "at \(position) s")
                XCTAssertFalse(moment.text.isEmpty, "always a line, at \(position) s")
                position += 0.5
            }
            let start = lyrics.moment(at: 0, duration: 200)
            XCTAssertEqual(start.text, "First line here")
            XCTAssertEqual(start.progress, 0, "waiting, not lit")
            XCTAssertEqual(start.nextText, "Second line")
            // Synced lyrics still show dots for a real intro.
            let synced = Lyrics(lines: [LyricLine(time: 12, text: "Hello")], timing: .synced, source: "LRCLIB")
            XCTAssertNotNil(synced.moment(at: 0, duration: 200).interlude)
        }

        @Test func testQueryCleaningAndURLs() throws {
            XCTAssertEqual(LyricsQuery.cleanTitle("Here Comes the Sun (Remastered 2009)"), "Here Comes the Sun")
            XCTAssertEqual(LyricsQuery.cleanTitle("Song - 2011 Remaster"), "Song")
            XCTAssertEqual(LyricsQuery.cleanTitle("Song [Live] (Official Video)"), "Song")
            XCTAssertEqual(LyricsQuery.cleanTitle("(I Can't Get No) Satisfaction"), "(I Can't Get No) Satisfaction")
            XCTAssertEqual(LyricsQuery.cleanTitle("Rock - Paper"), "Rock - Paper")
            XCTAssertEqual(LyricsQuery.mainArtist("Daft Punk feat. Pharrell Williams"), "Daft Punk")
            XCTAssertEqual(LyricsQuery.mainArtist("Simon & Garfunkel"), "Simon")
            XCTAssertEqual(LyricsQuery.mainArtist("Solo"), "Solo")

            let url = try XCTUnwrap(
                LyricsQuery.getURL(
                    title: "I Want to Live", artist: "Borislav Slavov",
                    album: "Baldur's Gate 3 (OST)", duration: 233.4))
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.scheme, "https")
            XCTAssertEqual(parts.host, "lrclib.net")
            XCTAssertEqual(parts.path, "/api/get")
            let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(items["track_name"], "I Want to Live")
            XCTAssertEqual(items["artist_name"], "Borislav Slavov")
            XCTAssertEqual(items["album_name"], "Baldur's Gate 3 (OST)")
            XCTAssertEqual(items["duration"], "233")
            let noLength = try XCTUnwrap(LyricsQuery.getURL(title: "a", artist: "b", album: "", duration: 7200))
            XCTAssertFalse(noLength.absoluteString.contains("duration"), "outside 1...3600 is left out")
            XCTAssertFalse(noLength.absoluteString.contains("album_name"))
            XCTAssertNil(LyricsQuery.getURL(title: "", artist: "b", album: "", duration: nil))
            XCTAssertNil(LyricsQuery.getURL(title: "a", artist: " ", album: "", duration: nil))
            XCTAssertEqual(LyricsQuery.searchURL(title: "Song (Live)", artist: "")?.path, "/api/search")
            XCTAssertEqual(
                LyricsQuery.key(title: "Song (Remastered)", artist: "A feat. B", duration: 180.4),
                LyricsQuery.key(title: "song", artist: "a", duration: 180))
        }

        @Test func testRecordsDecodeToOutcomes() throws {
            let json =
                #"{"id":1,"trackName":"T","artistName":"A","albumName":"X","duration":200,"instrumental":false,"plainLyrics":"one\ntwo","syncedLyrics":"[00:01.00]one\n[00:02.00]two"}"#
            let record = try XCTUnwrap(LyricsQuery.decodeRecord(Data(json.utf8)))
            guard case .lyrics(let synced) = LyricsQuery.outcome(for: record, duration: 200) else {
                Issue.record("expected synced lyrics")
                return
            }
            XCTAssertEqual(synced.timing, .synced)
            XCTAssertEqual(synced.lines.count, 2)

            let plainOnly = LyricsQuery.Record(duration: 200, plainLyrics: "one\ntwo", syncedLyrics: nil)
            guard case .lyrics(let estimated) = LyricsQuery.outcome(for: plainOnly, duration: nil) else {
                Issue.record("expected estimated lyrics")
                return
            }
            XCTAssertEqual(estimated.timing, .estimated)
            XCTAssertEqual(
                LyricsQuery.outcome(for: LyricsQuery.Record(instrumental: true), duration: 100), .instrumental)
            XCTAssertEqual(
                LyricsQuery.outcome(for: LyricsQuery.Record(syncedLyrics: "[00:01.00]"), duration: nil), .notFound)
            XCTAssertNil(LyricsQuery.decodeRecord(Data("Failed to deserialize query string".utf8)))
        }

        @Test func testSearchPicksSyncedThenClosestLength() throws {
            let json = #"""
                [{"trackName":"a","duration":300,"syncedLyrics":"[00:01.00]x"},
                 {"trackName":"b","duration":181,"plainLyrics":"x"},
                 {"trackName":"c","duration":183,"syncedLyrics":"[00:01.00]x"},
                 {"trackName":"d","duration":179.5,"syncedLyrics":"[00:01.00]x"}]
                """#
            XCTAssertEqual(LyricsQuery.bestMatch(in: Data(json.utf8), duration: 180)?.trackName, "d")
            XCTAssertEqual(LyricsQuery.bestMatch(in: Data(json.utf8), duration: 300)?.trackName, "a")
            XCTAssertNil(LyricsQuery.bestMatch(in: Data(json.utf8), duration: 1000))
            XCTAssertEqual(LyricsQuery.bestMatch(in: Data(json.utf8), duration: nil)?.trackName, "a")
            XCTAssertNil(LyricsQuery.bestMatch(in: Data("[]".utf8), duration: 10))
            XCTAssertNil(LyricsQuery.bestMatch(in: Data("{}".utf8), duration: 10))
        }

        @Test func testRetryDelayAndCache() {
            XCTAssertEqual(LyricsQuery.retryDelay(retryAfter: "10", jitter: 0), 10, accuracy: 1e-9)
            XCTAssertEqual(LyricsQuery.retryDelay(retryAfter: "10", jitter: 1), 13, accuracy: 1e-9)
            XCTAssertEqual(LyricsQuery.retryDelay(retryAfter: nil, jitter: 0), 60, accuracy: 1e-9)
            XCTAssertEqual(LyricsQuery.retryDelay(retryAfter: "0", jitter: 0), 1, accuracy: 1e-9)
            XCTAssertEqual(LyricsQuery.retryDelay(retryAfter: "junk", jitter: 5), 78, accuracy: 1e-9)

            var cache = LyricsCache(capacity: 2)
            cache.store(.notFound, for: "a")
            cache.store(.instrumental, for: "b")
            XCTAssertEqual(cache.value(for: "a"), .notFound, "touching a makes b the oldest")
            cache.store(.notFound, for: "c")
            XCTAssertEqual(cache.count, 2)
            XCTAssertNil(cache.value(for: "b"))
            XCTAssertEqual(cache.value(for: "a"), .notFound)
            XCTAssertEqual(cache.value(for: "c"), .notFound)
            XCTAssertEqual(LyricsCache(capacity: 0).capacity, 1)
        }
    }

    struct AudioSourceTests {
        private func source(_ id: UInt32, _ bundle: String, playing: Bool = true, pid: Int32? = nil) -> AudioSource {
            AudioSource(objectID: id, pid: pid ?? Int32(id) * 10, rawBundleID: bundle, isRunningOutput: playing)
        }

        @Test func testHelpersFoldIntoTheirApps() {
            XCTAssertEqual(
                AudioSourceCatalog.canonicalBundleID("com.google.Chrome.helper.Renderer"), "com.google.Chrome")
            XCTAssertEqual(AudioSourceCatalog.canonicalBundleID("com.hnc.Discord.helper"), "com.hnc.Discord")
            XCTAssertEqual(AudioSourceCatalog.canonicalBundleID("com.microsoft.teams2.helper"), "com.microsoft.teams2")
            XCTAssertEqual(AudioSourceCatalog.canonicalBundleID("com.apple.WebKit.GPU"), "com.apple.Safari")
            XCTAssertEqual(AudioSourceCatalog.canonicalBundleID("org.mozilla.plugincontainer"), "org.mozilla.firefox")
            XCTAssertEqual(AudioSourceCatalog.canonicalBundleID("us.zoom.CptHost"), "us.zoom.xos")
            XCTAssertEqual(
                AudioSourceCatalog.canonicalBundleID("com.helperapp.thing"), "com.helperapp.thing",
                "not a helper suffix")
            XCTAssertEqual(AudioSourceCatalog.canonicalBundleID("com.spotify.client"), "com.spotify.client")
        }

        @Test func testKinds() {
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.spotify.client.helper"), .music)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.apple.Music"), .music)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.colliderli.iina"), .video)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.apple.WebKit.WebContent"), .browser)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.apple.FaceTime"), .call)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "us.zoom.xos"), .call)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.tinyspeck.slackmacgap.helper"), .call)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.apple.notificationcenterui"), .system)
            XCTAssertEqual(AudioSourceCatalog.kind(of: ""), .system)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.valvesoftware.steam"), .other)
            XCTAssertEqual(AudioSourceCatalog.kind(of: "com.example.SuperMusicBox"), .music, "name heuristic")
            let order: [AudioSourceKind] = [.system, .call, .other, .browser, .video, .music]
            XCTAssertEqual(order, order.sorted())
            XCTAssertEqual(AudioSourceKind.allCases, order)
        }

        @Test func testMusicBeatsACall() {
            let sources = [
                source(1, "us.zoom.xos"), source(2, "com.spotify.client"), source(3, "com.apple.Music", playing: false),
            ]
            for mode in AudioReactMode.allCases {
                let decision = AudioSourcePolicy.decide(sources, mode: mode)
                XCTAssertEqual(decision.dominant?.bundleID, "com.spotify.client", "\(mode)")
                XCTAssertTrue(decision.excluded.contains(1), "the call is left out of the tap (\(mode))")
                XCTAssertFalse(decision.excluded.contains(2))
                XCTAssertFalse(decision.excluded.contains(3), "idle music apps stay in")
                XCTAssertTrue(decision.isRelevantAudioPlaying)
            }
        }

        @Test func testACallAloneCountsOnlyForAnyAudio() {
            let sources = [source(1, "com.hnc.Discord.helper"), source(2, "com.spotify.client", playing: false)]
            let any = AudioSourcePolicy.decide(sources, mode: .anyAudio)
            XCTAssertEqual(any.dominant?.kind, .call)
            XCTAssertTrue(any.isRelevantAudioPlaying)
            XCTAssertEqual(any.excluded, [])
            let music = AudioSourcePolicy.decide(sources, mode: .musicOnly)
            XCTAssertNil(music.dominant)
            XCTAssertFalse(music.isRelevantAudioPlaying)
            XCTAssertEqual(music.excluded, [1])
        }

        @Test func testMusicOnlyLeavesOutSystemAndOtherApps() {
            let sources = [
                source(5, "com.apple.notificationcenterui"), source(3, "com.valvesoftware.steam"),
                source(4, "com.google.Chrome.helper"), source(9, "com.apple.FaceTime", playing: false),
            ]
            let decision = AudioSourcePolicy.decide(sources, mode: .musicOnly)
            XCTAssertEqual(decision.excluded, [3, 5, 9], "sorted object IDs")
            XCTAssertEqual(decision.dominant?.bundleID, "com.google.Chrome")
            let any = AudioSourcePolicy.decide(sources, mode: .anyAudio)
            XCTAssertEqual(any.excluded, [9], "an idle call app still yields to the browser")
            XCTAssertEqual(any.dominant?.kind, .browser)
        }

        @Test func testPriorityOrderAndStableTies() {
            let sources = [
                source(1, "com.google.Chrome"), source(2, "com.colliderli.iina"), source(3, "com.apple.Safari"),
            ]
            XCTAssertEqual(
                AudioSourcePolicy.decide(sources, mode: .anyAudio).dominant?.objectID, 2, "video above browsers")
            let browsers = [source(1, "com.google.Chrome", pid: 50), source(3, "com.apple.WebKit.GPU", pid: 20)]
            XCTAssertEqual(
                AudioSourcePolicy.decide(browsers, mode: .anyAudio).dominant?.bundleID, "com.apple.Safari", "lowest pid"
            )
            XCTAssertEqual(
                AudioSourcePolicy.decide(browsers, mode: .anyAudio, previousLeader: "com.google.Chrome").dominant?
                    .bundleID,
                "com.google.Chrome", "the leader keeps it on a tie")
            XCTAssertEqual(AudioSourcePolicy.decide([], mode: .anyAudio), .none)
            let silent = AudioSourcePolicy.decide([source(1, "com.apple.Music", playing: false)], mode: .anyAudio)
            XCTAssertNil(silent.dominant)
            XCTAssertFalse(silent.isRelevantAudioPlaying)
        }

        /// The screenshot case: WhatsApp's call holds its output open while
        /// Core Audio reports Spotify as idle (voice processing). Spotify
        /// says it's playing, so it leads and the call leaves the tap.
        @Test func testPlayerStateBeatsTheCoreAudioFlag() {
            let sources = [source(1, "net.whatsapp.WhatsApp"), source(2, "com.spotify.client", playing: false)]
            XCTAssertEqual(
                AudioSourcePolicy.decide(sources, mode: .anyAudio).dominant?.bundleID, "net.whatsapp.WhatsApp",
                "without a hint only the flags count")
            let hint = NowPlayingHint(bundleID: "com.spotify.client", isPlaying: true)
            for mode in AudioReactMode.allCases {
                let decision = AudioSourcePolicy.decide(
                    sources, mode: mode, previousLeader: "net.whatsapp.WhatsApp", nowPlaying: hint)
                XCTAssertEqual(
                    decision.dominant?.bundleID, "com.spotify.client", "\(mode): sticky leader can't hold a lower tier")
                XCTAssertEqual(decision.dominant?.objectID, 2)
                XCTAssertTrue(decision.excluded.contains(1), "\(mode): the call is left out")
                XCTAssertFalse(decision.excluded.contains(2))
            }
        }

        /// Spotify paused but still holding its audio unit open: the call
        /// takes over at once instead of after Spotify lets go.
        @Test func testPausedPlayerYieldsAtOnce() {
            let sources = [source(1, "us.zoom.xos"), source(2, "com.spotify.client.helper")]
            let paused = NowPlayingHint(bundleID: "com.spotify.client", isPlaying: false)
            let decision = AudioSourcePolicy.decide(
                sources, mode: .anyAudio, previousLeader: "com.spotify.client", nowPlaying: paused)
            XCTAssertEqual(decision.dominant?.bundleID, "us.zoom.xos")
            XCTAssertEqual(decision.excluded, [], "the call is all that plays, so it's heard")
            let musicOnly = AudioSourcePolicy.decide(sources, mode: .musicOnly, nowPlaying: paused)
            XCTAssertNil(musicOnly.dominant)
            XCTAssertEqual(musicOnly.excluded, [1])
        }

        /// A playing player with no Core Audio process yet still leads, and
        /// the made-up stand-in is never excluded or reported as object 0.
        @Test func testHintWithoutAProcessStillLeads() {
            let sources = [source(4, "com.apple.FaceTime")]
            let hint = NowPlayingHint(bundleID: "com.apple.Music", isPlaying: true)
            let decision = AudioSourcePolicy.decide(sources, mode: .anyAudio, nowPlaying: hint)
            XCTAssertEqual(decision.dominant?.bundleID, "com.apple.Music")
            XCTAssertEqual(decision.excluded, [4])
            XCTAssertFalse(decision.excluded.contains(0))
            // A hint for a kind the mode leaves out doesn't lead.
            let game = NowPlayingHint(bundleID: "com.valvesoftware.steam", isPlaying: true)
            XCTAssertNil(AudioSourcePolicy.decide([], mode: .musicOnly, nowPlaying: game).dominant)
            // A paused hint with nothing else playing: silence.
            XCTAssertEqual(
                AudioSourcePolicy.decide(
                    [], mode: .anyAudio,
                    nowPlaying: NowPlayingHint(bundleID: "com.spotify.client", isPlaying: false)), .none)
        }

        @Test func testNowPlayingMatchesTheSource() {
            let chrome = source(1, "com.google.Chrome.helper")
            XCTAssertTrue(AudioSourcePolicy.nowPlaying(fromBundleID: "com.google.Chrome", matches: chrome))
            XCTAssertFalse(AudioSourcePolicy.nowPlaying(fromBundleID: "com.spotify.client", matches: chrome))
            XCTAssertFalse(AudioSourcePolicy.nowPlaying(fromBundleID: nil, matches: chrome))
            XCTAssertTrue(AudioSourcePolicy.nowPlaying(fromBundleID: nil, matches: nil))
            XCTAssertEqual(AudioReactMode(persisted: "musicOnly"), .musicOnly)
            XCTAssertEqual(AudioReactMode(persisted: "bogus"), .anyAudio)
        }

        @Test func testArbiterFollowsTheAudibleApp() {
            let spotify = NowPlayingInfo(
                title: "Song", sourceName: "Spotify", sourceBundleID: "com.spotify.client",
                kind: .app, playback: .playing)
            let tab = NowPlayingInfo(
                title: "Video", sourceName: "YouTube, Chrome", sourceBundleID: "com.google.Chrome",
                kind: .browser, playback: .unknown)
            let paused = NowPlayingInfo(
                title: "Old", sourceName: "Music", sourceBundleID: "com.apple.Music",
                kind: .app, playback: .paused)
            // Without a hint, a known playing player wins.
            XCTAssertEqual(
                NowPlayingArbiter.choose([spotify, tab], previous: nil, audioActive: true)?.sourceName, "Spotify")
            // The sound comes from Chrome's helper: the tab wins and counts as playing.
            let fromChrome = AudioSourceCatalog.canonicalBundleID("com.google.Chrome.helper")
            let chosen = NowPlayingArbiter.choose(
                [spotify, tab], previous: spotify, audioActive: true,
                preferredBundleID: fromChrome)
            XCTAssertEqual(chosen?.sourceName, "YouTube, Chrome")
            XCTAssertEqual(chosen?.playback, .playing)
            // A hint with no matching entry changes nothing.
            XCTAssertEqual(
                NowPlayingArbiter.choose(
                    [spotify, paused], previous: nil, audioActive: true,
                    preferredBundleID: "us.zoom.xos")?.sourceName, "Spotify")
            // A paused player that happens to match doesn't beat a playing one.
            XCTAssertEqual(
                NowPlayingArbiter.choose(
                    [spotify, paused], previous: nil, audioActive: true,
                    preferredBundleID: "com.apple.Music")?.sourceName, "Spotify")
            // Silence: a tab isn't promoted to playing by the hint.
            XCTAssertEqual(
                NowPlayingArbiter.choose(
                    [tab], previous: nil, audioActive: false,
                    preferredBundleID: "com.google.Chrome")?.playback, .paused)
            XCTAssertNil(NowPlayingArbiter.choose([], previous: nil, audioActive: true, preferredBundleID: "x"))
        }

        @Test func testPolicyFuzzInvariants() {
            let bundles = [
                "com.spotify.client", "us.zoom.xos", "com.google.Chrome.helper", "com.apple.WebKit.GPU",
                "com.valvesoftware.steam", "com.apple.notificationcenterui", "com.colliderli.iina",
                "com.apple.FaceTime", "",
            ]
            var rng = SplitMix(seed: 7)
            for _ in 0..<2_000 {
                let count = Int(rng.next() % 7)
                let sources = (0..<count).map { i in
                    source(
                        UInt32(i + 1), bundles[Int(rng.next() % UInt64(bundles.count))], playing: rng.next() % 2 == 0,
                        pid: Int32(rng.next() % 500))
                }
                for mode in AudioReactMode.allCases {
                    let decision = AudioSourcePolicy.decide(sources, mode: mode)
                    XCTAssertEqual(decision.excluded, decision.excluded.sorted())
                    if let leader = decision.dominant {
                        XCTAssertTrue(leader.isRunningOutput)
                        XCTAssertFalse(decision.excluded.contains(leader.objectID))
                        XCTAssertTrue(mode.allows(leader.kind))
                        let best = sources.filter { $0.isRunningOutput && !decision.excluded.contains($0.objectID) }
                            .map(\.kind).max()
                        XCTAssertEqual(leader.kind, best)
                    }
                    XCTAssertEqual(decision.isRelevantAudioPlaying, decision.dominant != nil)
                    let playingKinds = sources.filter(\.isRunningOutput).map(\.kind)
                    if playingKinds.contains(where: { $0 > .call && mode.allows($0) }) {
                        XCTAssertNotEqual(decision.dominant?.kind, .call, "a call never leads over media")
                    }

                    // With a player hint: the hint wins over the flag for its app.
                    let hint = NowPlayingHint(
                        bundleID: ["com.spotify.client", "com.apple.Music", "com.colliderli.iina"][Int(rng.next() % 3)],
                        isPlaying: rng.next() % 2 == 0)
                    let hinted = AudioSourcePolicy.decide(
                        sources, mode: mode, previousLeader: decision.dominant?.bundleID, nowPlaying: hint)
                    XCTAssertEqual(hinted.excluded, hinted.excluded.sorted())
                    XCTAssertFalse(hinted.excluded.contains(0))
                    XCTAssertEqual(hinted.isRelevantAudioPlaying, hinted.dominant != nil)
                    if hint.isPlaying && mode.allows(AudioSourceCatalog.kind(of: hint.bundleID)) {
                        XCTAssertNotNil(hinted.dominant)
                        XCTAssertGreaterThanOrEqual(
                            hinted.dominant?.kind ?? .system, AudioSourceCatalog.kind(of: hint.bundleID))
                        XCTAssertNotEqual(hinted.dominant?.kind, .call, "a playing player always outranks a call")
                    }
                    if !hint.isPlaying {
                        XCTAssertNotEqual(hinted.dominant?.bundleID, hint.bundleID, "a paused player never leads")
                    }
                    if let leader = hinted.dominant {
                        XCTAssertTrue(leader.isRunningOutput)
                        XCTAssertTrue(mode.allows(leader.kind))
                        XCTAssertTrue(leader.objectID == 0 || !hinted.excluded.contains(leader.objectID))
                    }
                }
            }
        }
    }

    struct IslandModeTests {
        @Test func testCapsuleContentFallsBackWithoutRoomOrLyrics() {
            XCTAssertEqual(CapsuleContent.lyrics.resolved(floating: true, vertical: false, hasLyrics: true), .lyrics)
            XCTAssertEqual(
                CapsuleContent.lyrics.resolved(floating: true, vertical: false, hasLyrics: false), .visualizer)
            XCTAssertEqual(
                CapsuleContent.albumLyrics.resolved(floating: true, vertical: true, hasLyrics: true), .albumVisualizer)
            XCTAssertEqual(
                CapsuleContent.albumLyrics.resolved(floating: false, vertical: false, hasLyrics: true), .albumVisualizer
            )
            XCTAssertEqual(
                CapsuleContent.visualizer.resolved(floating: false, vertical: true, hasLyrics: false), .visualizer)
            for content in CapsuleContent.allCases {
                XCTAssertEqual(CapsuleContent(persisted: content.rawValue), content)
                XCTAssertFalse(content.displayName.isEmpty)
                let resolved = content.resolved(floating: true, vertical: false, hasLyrics: false)
                XCTAssertFalse(resolved.showsLyrics)
                XCTAssertEqual(resolved.showsArtwork, content.showsArtwork, "artwork choice survives the fallback")
            }
            XCTAssertEqual(CapsuleContent(persisted: nil), .albumVisualizer)
            XCTAssertGreaterThan(CapsuleContent.lyrics.activityLength, CapsuleContent.visualizer.activityLength)
            XCTAssertEqual(CapsuleContent.visualizer.activityLength, NotchMetrics.floatingActivityWidth)
            XCTAssertEqual(PanelLayout(persisted: "classic"), .classic)
            XCTAssertEqual(PanelLayout(persisted: nil), .immersive)
        }

        @Test func testIdleHideWaitsThenShowsAgainAtOnce() {
            var timer = IdleHideTimer(delay: 10)
            XCTAssertFalse(timer.update(idle: true, now: 100))
            XCTAssertEqual(timer.deadline, 110)
            XCTAssertFalse(timer.update(idle: true, now: 109.9))
            XCTAssertTrue(timer.update(idle: true, now: 110))
            XCTAssertNil(timer.deadline, "nothing pending once hidden")
            XCTAssertFalse(timer.update(idle: false, now: 111), "audio or hover shows it at once")
            XCTAssertNil(timer.deadline)
            XCTAssertFalse(timer.update(idle: true, now: 200))
            XCTAssertEqual(timer.deadline, 210, "the wait starts over")
            timer.setDelay(nil, idle: true, now: 300)
            XCTAssertFalse(timer.isHidden)
            XCTAssertNil(timer.deadline)
            XCTAssertFalse(timer.update(idle: true, now: 10_000), "never hides with Never")
            timer.setDelay(5, idle: true, now: 20_000)
            XCTAssertTrue(timer.update(idle: true, now: 20_005))
        }

        @Test func testIdleHideSanitizesAndLabels() {
            XCTAssertNil(IdleHideTimer(delay: 0).delay)
            XCTAssertNil(IdleHideTimer(delay: -3).delay)
            XCTAssertNil(IdleHideTimer(delay: .nan).delay)
            XCTAssertEqual(IdleHideTimer(delay: 99_999).delay, 3600)
            XCTAssertEqual(IdleHideTimer(persisted: 30).persistedValue, 30)
            XCTAssertEqual(IdleHideTimer(persisted: 0).persistedValue, 0)
            XCTAssertEqual(IdleHideTimer.label(for: nil), "Never")
            XCTAssertEqual(IdleHideTimer.label(for: 1), "1 second")
            XCTAssertEqual(IdleHideTimer.label(for: 5), "5 seconds")
            XCTAssertEqual(IdleHideTimer.label(for: 60), "1 minute")
            XCTAssertEqual(IdleHideTimer.label(for: 300), "5 minutes")
            XCTAssertNil(IdleHideTimer.choices[0])
            var timer = IdleHideTimer(delay: 5)
            XCTAssertFalse(timer.update(idle: true, now: .infinity))
        }

        @Test func testBeatPulseStaysSmallAndCalm() {
            XCTAssertEqual(BeatPulse.scale(drive: 0, strength: 1, motion: 1), 1)
            XCTAssertEqual(BeatPulse.scale(drive: 1, strength: 0, motion: 1), 1, "Off")
            XCTAssertEqual(BeatPulse.scale(drive: 1, strength: 1, motion: 0), 1, "Reduce Motion")
            var largest: CGFloat = 1
            for drive in stride(from: Float(-1), through: 3, by: 0.25) {
                for strength in BeatPulse.strengths + [5, .nan, .infinity] {
                    let scale = BeatPulse.scale(drive: drive, strength: strength, motion: 1)
                    XCTAssertTrue(scale.isFinite && scale >= 1 && scale <= 1.07)
                    largest = max(largest, scale)
                    let glow = BeatPulse.glow(drive: drive, strength: strength, motion: 1)
                    XCTAssertTrue(glow.isFinite && glow >= 0 && glow <= 0.8)
                }
            }
            XCTAssertGreaterThan(largest, 1.04)
            XCTAssertLessThan(
                BeatPulse.scale(drive: 1, strength: 1, motion: 0.35), BeatPulse.scale(drive: 1, strength: 1, motion: 1),
                "calmer at night")
            XCTAssertEqual(BeatPulse.drive(beat: 1, level: 1), 1, accuracy: 1e-6)
            XCTAssertEqual(BeatPulse.drive(beat: 0, level: 0), 0)
            XCTAssertEqual(BeatPulse.drive(beat: .nan, level: .infinity), 0)
            XCTAssertEqual(BeatPulse.drive(beat: 0, level: 1), 0.25, accuracy: 1e-6)
            XCTAssertEqual(BeatPulse.label(for: 0), "Off")
            XCTAssertEqual(BeatPulse.label(for: 0.5), "Subtle")
            XCTAssertEqual(BeatPulse.label(for: 1), "Normal")
            XCTAssertEqual(BeatPulse.label(for: 1.6), "Strong")
        }
    }

    struct ModHostSessionTests {
        private static let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        private static func layout() -> NotchLayout {
            NotchLayout(
                screenFrame: screen, notchRect: CGRect(x: 656, y: 950, width: 200, height: 32), hasHardwareNotch: true)
        }

        @Test func testWithoutADropTargetDragsNeverOpenTheIsland() {
            var session = NotchSession()
            session.setIslandStyle(.floating, now: 0)
            session.setLayout(Self.layout(), now: 0)
            session.setAcceptsDrops(false, now: 0)
            let top = CGPoint(x: 756, y: 975)
            var t = 1.0
            for _ in 0..<20 {
                session.dragMoved(to: top, isDragSession: true, now: t)
                t += 0.05
                session.tick(now: t)
            }
            XCTAssertNotEqual(session.state, .activeShelf)
            XCTAssertFalse(session.isDragInFlight)
            session.toggleShelfPinned(now: t)
            XCTAssertFalse(session.isShelfPinned)
            session.setShelfHasItems(true, now: t)
            session.tick(now: t + 5)
            XCTAssertEqual(session.state, .dormant, "staged items without a tray don't keep it open")
            session.setDropInside(true, now: t + 6)
            XCTAssertNotEqual(session.state, .activeShelf)
        }

        @Test func testTurningDropsOffClearsATrayInProgress() {
            var session = NotchSession()
            session.setLayout(Self.layout(), now: 0)
            session.toggleShelfPinned(now: 1)
            XCTAssertEqual(session.state, .activeShelf)
            session.setAcceptsDrops(false, now: 2)
            XCTAssertNotEqual(session.state, .activeShelf)
            XCTAssertFalse(session.isShelfPinned)
            session.setAcceptsDrops(true, now: 3)
            session.toggleShelfPinned(now: 4)
            XCTAssertEqual(session.state, .activeShelf, "works again once a tray is back")
        }

        @Test func testWiderLyricsCapsuleMovesTheHotZoneButNotThePanel() {
            var session = NotchSession()
            session.setIslandStyle(.floating, now: 0)
            session.setLayout(Self.layout(), now: 0)
            let panel = session.panelFrame
            let narrow = session.metrics.ambientPillSize
            session.setActivityLength(CapsuleContent.lyrics.activityLength, now: 1)
            XCTAssertEqual(session.metrics.ambientPillSize.width, 320)
            XCTAssertGreaterThan(session.metrics.ambientPillSize.width, narrow.width)
            XCTAssertEqual(session.panelFrame, panel, "the panel is sized for the open island")
            session.setPlacement(.presets[0], now: 2)
            XCTAssertEqual(session.metrics.activityLength, 320, "survives a move")
            session.setIslandStyle(.attached, now: 3)
            session.setIslandStyle(.floating, now: 4)
            XCTAssertEqual(session.metrics.activityLength, 320, "survives a style change")
            session.setLayout(Self.layout(), now: 5)
            XCTAssertEqual(session.metrics.activityLength, 320, "survives a display change")
            session.setActivityLength(.nan, now: 6)
            XCTAssertEqual(session.metrics.activityLength, NotchMetrics.floatingActivityWidth)
            let beforeLongLine = session.panelFrame
            session.setActivityLength(10_000, now: 7)
            XCTAssertEqual(session.metrics.activityLength, NotchMetrics.floatingMaxActivityLength)
            XCTAssertEqual(session.panelFrame, beforeLongLine, "a long lyric line never moves or resizes the panel")
            XCTAssertEqual(
                NotchMetrics(notchSize: CGSize(width: 200, height: 32), hasHardwareNotch: true, style: .floating)
                    .with(activityLength: 320).with(placement: .presets[2]).activityLength, 320)
        }

        @Test func testLyricsCapsuleZonesStayNestedEverywhere() {
            for placement in IslandPlacement.presets {
                var session = NotchSession()
                session.setIslandStyle(.floating, now: 0)
                session.setPlacement(placement, now: 0)
                session.setLayout(Self.layout(), now: 0)
                session.setActivityLength(320, now: 0)
                guard let layout = session.layout else { continue }
                let collapsed = NotchInteraction.hotZone(for: .ambientPulse, metrics: session.metrics, layout: layout)
                let expanded = NotchInteraction.hotZone(for: .hoverTelemetry, metrics: session.metrics, layout: layout)
                XCTAssertTrue(
                    collapsed.minX >= expanded.minX - 0.5 && collapsed.maxX <= expanded.maxX + 0.5
                        && collapsed.minY >= expanded.minY - 0.5 && collapsed.maxY <= expanded.maxY + 0.5,
                    "\(placement.orientationName)")
                let content = session.metrics.contentRect(for: .ambientPulse, in: layout)
                XCTAssertTrue(
                    content.minX >= session.panelFrame.minX && content.maxX <= session.panelFrame.maxX,
                    "inside the panel at \(placement.orientationName)")
            }
        }
    }
}

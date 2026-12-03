import Foundation
import Testing

@testable import CoveCore

// Tests for parsing Spotify, Music and browser-tab replies into track info.
extension CoveSuite {
    struct NowPlayingTests {
        private let sep = String(PlayerScriptParser.fieldSeparator)

        private func reply(_ fields: [String]) -> String { fields.joined(separator: sep) }

        // MARK: Spotify / Music replies

        @Test func testSpotifyReplyWithMillisecondsAndArtwork() throws {
            let text = reply([
                "playing", "Blinding Lights", "The Weeknd", "After Hours", "200040", "12.5",
                "https://i.scdn.co/image/abc",
            ])
            let info = try XCTUnwrap(
                PlayerScriptParser.parse(
                    reply: text, sourceName: "Spotify", bundleID: "com.spotify.client",
                    durationUnit: .milliseconds, now: 100))
            XCTAssertEqual(info.title, "Blinding Lights")
            XCTAssertEqual(info.artist, "The Weeknd")
            XCTAssertEqual(info.album, "After Hours")
            XCTAssertEqual(info.duration ?? 0, 200.04, accuracy: 1e-9)
            XCTAssertEqual(info.elapsed ?? 0, 12.5, accuracy: 1e-9)
            XCTAssertEqual(info.artworkURL, "https://i.scdn.co/image/abc")
            XCTAssertEqual(info.kind, .app)
            XCTAssertTrue(info.isPlaying)
        }

        @Test func testMusicReplyInSecondsWithCommaDecimalsAndPausedState() throws {
            let text = reply(["paused", "Clair de Lune", "Debussy", "missing value", "301,25", "61,5"])
            let info = try XCTUnwrap(
                PlayerScriptParser.parse(
                    reply: text, sourceName: "Music", bundleID: "com.apple.Music",
                    durationUnit: .seconds, now: 0))
            XCTAssertEqual(info.playback, .paused)
            XCTAssertEqual(info.album, "", "missing value is dropped")
            XCTAssertEqual(info.duration ?? 0, 301.25, accuracy: 1e-9)
            XCTAssertEqual(info.elapsed ?? 0, 61.5, accuracy: 1e-9)
            XCTAssertNil(info.artworkURL)
        }

        @Test func testRejectsStoppedEmptyAndMalformedReplies() {
            for bad in [
                "", "stopped", reply(["playing", ""]), reply(["playing"]), "error -1743", reply(["unknown", "x"]),
            ] {
                XCTAssertNil(
                    PlayerScriptParser.parse(
                        reply: bad, sourceName: "S", bundleID: "b", durationUnit: .seconds, now: 0), bad)
            }
            let insecure = reply(["playing", "T", "A", "", "1", "0", "http://insecure/art.jpg"])
            XCTAssertNil(
                PlayerScriptParser.parse(
                    reply: insecure, sourceName: "S", bundleID: "b", durationUnit: .seconds, now: 0)?.artworkURL)
            let garbageNumbers = reply(["playing", "T", "A", "", "abc", "-5"])
            let info = PlayerScriptParser.parse(
                reply: garbageNumbers, sourceName: "S", bundleID: "b", durationUnit: .seconds, now: 0)
            XCTAssertNil(info?.duration)
            XCTAssertNil(info?.elapsed)
            XCTAssertEqual(PlayerScriptParser.parseNumber(" 42 "), 42)
            XCTAssertNil(PlayerScriptParser.parseNumber("nan"))
            XCTAssertNil(PlayerScriptParser.parseNumber("inf"))
        }

        // MARK: Browsers

        @Test func testSiteDetectionTable() {
            let table: [(String, BrowserMediaParser.Site?)] = [
                ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", .youTube),
                ("https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=10", .youTube),
                ("https://www.youtube.com/shorts/abcDEF12345", .youTube),
                ("https://youtu.be/dQw4w9WgXcQ", .youTube),
                ("https://www.youtube.com/", nil),
                ("https://www.youtube.com/results?search_query=x", nil),
                ("https://music.youtube.com/watch?v=abcDEF12345", .youTubeMusic),
                ("https://music.youtube.com/", nil),
                ("https://open.spotify.com/album/1", .spotify),
                ("https://soundcloud.com/artist/track", .soundCloud),
                ("https://soundcloud.com/", nil),
                ("https://music.apple.com/us/album/x/1", .appleMusic),
                ("https://www.twitch.tv/somechannel", .twitch),
                ("https://www.twitch.tv/directory", nil),
                ("https://vimeo.com/123456", .vimeo),
                ("https://vimeo.com/about", nil),
                ("https://artist.bandcamp.com/track/song", .bandcamp),
                ("https://www.deezer.com/en/track/1", .deezer),
                ("https://listen.tidal.com/track/1", .tidal),
                ("https://example.com/watch?v=x", nil),
                ("file:///Users/me/youtube.com/watch", nil),
                ("not a url", nil),
                ("", nil),
            ]
            for (url, expected) in table {
                XCTAssertEqual(BrowserMediaParser.site(for: url), expected, url)
            }
        }

        @Test func testYouTubeTitleParsingAndThumbnail() throws {
            let info = try XCTUnwrap(
                BrowserMediaParser.parse(
                    url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=x",
                    title: "(3) Rick Astley - Never Gonna Give You Up (Official Music Video) - YouTube",
                    browserName: "Chrome", browserBundleID: "com.google.Chrome", now: 5))
            XCTAssertEqual(info.artist, "Rick Astley")
            XCTAssertEqual(info.title, "Never Gonna Give You Up")
            XCTAssertEqual(info.sourceName, "YouTube · Chrome")
            XCTAssertEqual(info.artworkURL, "https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg")
            XCTAssertEqual(info.kind, .browser)
            XCTAssertEqual(info.playback, .unknown)

            let plain = try XCTUnwrap(
                BrowserMediaParser.parse(
                    url: "https://youtu.be/dQw4w9WgXcQ", title: "Lofi beats to study to [4K] - YouTube",
                    browserName: "Safari", browserBundleID: "com.apple.Safari", now: 0))
            XCTAssertEqual(plain.title, "Lofi beats to study to")
            XCTAssertEqual(plain.artist, "YouTube")
            XCTAssertNil(
                BrowserMediaParser.parse(
                    url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", title: "YouTube",
                    browserName: "Safari", browserBundleID: "b", now: 0), "page still loading")
        }

        @Test func testOtherSitesTitleParsing() throws {
            func parse(_ url: String, _ title: String) -> NowPlayingInfo? {
                BrowserMediaParser.parse(
                    url: url, title: title, browserName: "Arc", browserBundleID: "company.thebrowser.Browser", now: 0)
            }
            let spotify = try XCTUnwrap(parse("https://open.spotify.com/track/1", "Blinding Lights • The Weeknd"))
            XCTAssertEqual(spotify.title, "Blinding Lights")
            XCTAssertEqual(spotify.artist, "The Weeknd")
            XCTAssertNil(parse("https://open.spotify.com/", "Spotify – Web Player"))

            let ytm = try XCTUnwrap(
                parse("https://music.youtube.com/watch?v=abcDEF12345", "Levitating • Dua Lipa - YouTube Music"))
            XCTAssertEqual(ytm.title, "Levitating")
            XCTAssertEqual(ytm.artist, "Dua Lipa")
            XCTAssertNil(parse("https://music.youtube.com/watch?v=abcDEF12345", "YouTube Music"))

            let sc = try XCTUnwrap(
                parse(
                    "https://soundcloud.com/a/b",
                    "▶ Stream Night Drive by Synth Lord | Listen online for free on SoundCloud"))
            XCTAssertEqual(sc.title, "Night Drive")
            XCTAssertEqual(sc.artist, "Synth Lord")

            let twitch = try XCTUnwrap(parse("https://www.twitch.tv/lofigirl", "lofigirl - Twitch"))
            XCTAssertEqual(twitch.title, "lofigirl")
            let vimeo = try XCTUnwrap(parse("https://vimeo.com/76979871", "The New Vimeo Player on Vimeo"))
            XCTAssertEqual(vimeo.title, "The New Vimeo Player")
            let bandcamp = try XCTUnwrap(parse("https://x.bandcamp.com/track/y", "Song Name | Band Name"))
            XCTAssertEqual(bandcamp.artist, "Band Name")
        }

        @Test func testTitleCleanup() {
            XCTAssertEqual(BrowserMediaParser.cleanTitle("(12) Song - YouTube"), "Song - YouTube")
            XCTAssertEqual(BrowserMediaParser.cleanTitle("(99+) Song"), "Song")
            XCTAssertEqual(BrowserMediaParser.cleanTitle("(Live) Song"), "(Live) Song", "non-numeric parentheses kept")
            XCTAssertEqual(BrowserMediaParser.cleanTitle("▶ Song"), "Song")
            XCTAssertEqual(BrowserMediaParser.stripDecorations("Song (Official Video) [HD]"), "Song")
            XCTAssertEqual(BrowserMediaParser.stripDecorations("Song (Remix)"), "Song (Remix)")
            XCTAssertEqual(
                BrowserMediaParser.stripDecorations("(Official Video)"), "(Official Video)", "never empties a title")
        }

        @Test func testYouTubeVideoIDExtraction() {
            XCTAssertEqual(
                BrowserMediaParser.youTubeVideoID(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"), "dQw4w9WgXcQ")
            XCTAssertEqual(BrowserMediaParser.youTubeVideoID(from: "https://youtu.be/dQw4w9WgXcQ?t=3"), "dQw4w9WgXcQ")
            XCTAssertEqual(
                BrowserMediaParser.youTubeVideoID(from: "https://www.youtube.com/shorts/abcDEF12345"), "abcDEF12345")
            XCTAssertNil(BrowserMediaParser.youTubeVideoID(from: "https://www.youtube.com/watch?v=<script>"))
            XCTAssertNil(BrowserMediaParser.youTubeVideoID(from: "https://www.youtube.com/watch"))
            XCTAssertNil(BrowserMediaParser.youTubeVideoID(from: "https://evil.com/watch?v=dQw4w9WgXcQ"))
        }

        @Test func testTabListParsingRanksFrontTabFirstAndToleratesGarbage() {
            let item = String(BrowserMediaParser.itemSeparator)
            let section = String(BrowserMediaParser.sectionSeparator)
            let urls = [
                "https://mail.example.com", "https://www.youtube.com/watch?v=aaaaaaaaaaa",
                "https://open.spotify.com/track/1", "https://soundcloud.com/a/b",
            ].joined(separator: item)
            let titles = [
                "Inbox", "A - Song One - YouTube", "Track • Artist",
                "Stream X by Y | Listen online for free on SoundCloud",
            ].joined(separator: item)
            let text = urls + section + titles + section + "https://open.spotify.com/track/1"
            let list = BrowserMediaParser.parseTabList(
                reply: text, browserName: "Chrome", browserBundleID: "com.google.Chrome", now: 0)
            XCTAssertEqual(list.map(\.title), ["Track", "Song One", "X"])
            XCTAssertEqual(
                BrowserMediaParser.parseTabList(reply: text, browserName: "C", browserBundleID: "c", now: 0, limit: 1)
                    .count, 1)
            XCTAssertTrue(
                BrowserMediaParser.parseTabList(reply: "", browserName: "C", browserBundleID: "c", now: 0).isEmpty)
            XCTAssertTrue(
                BrowserMediaParser.parseTabList(reply: "garbage", browserName: "C", browserBundleID: "c", now: 0)
                    .isEmpty)
            let mismatched = urls + section + "only one title"
            XCTAssertTrue(
                BrowserMediaParser.parseTabList(reply: mismatched, browserName: "C", browserBundleID: "c", now: 0)
                    .isEmpty)
        }

        // MARK: Timing

        @Test func testElapsedExtrapolatesOnlyWhilePlayingAndClampsToDuration() {
            var info = NowPlayingInfo(
                title: "T", sourceName: "S", kind: .app, playback: .playing, duration: 100, elapsed: 10, sampledAt: 50)
            XCTAssertEqual(info.elapsed(at: 60) ?? 0, 20, accuracy: 1e-9)
            XCTAssertEqual(info.elapsed(at: 500) ?? 0, 100, accuracy: 1e-9)
            XCTAssertEqual(info.progress(at: 60) ?? 0, 0.2, accuracy: 1e-9)
            XCTAssertEqual(info.elapsed(at: 40) ?? 0, 10, accuracy: 1e-9, "clock before sample → no rewind")
            info.playback = .paused
            XCTAssertEqual(info.elapsed(at: 60) ?? 0, 10, accuracy: 1e-9)
            let unknown = NowPlayingInfo(
                title: "T", sourceName: "S", kind: .browser, playback: .unknown, duration: .nan, elapsed: -3)
            XCTAssertNil(unknown.duration)
            XCTAssertNil(unknown.elapsed)
            XCTAssertNil(unknown.progress(at: 1))
            XCTAssertEqual(NowPlayingInfo.formatTime(0), "0:00")
            XCTAssertEqual(NowPlayingInfo.formatTime(65.9), "1:05")
            XCTAssertEqual(NowPlayingInfo.formatTime(3_725), "1:02:05")
            XCTAssertEqual(NowPlayingInfo.formatTime(.nan), "0:00")
            XCTAssertEqual(NowPlayingInfo.formatTime(-5), "0:00")
        }

        // MARK: Arbiter

        private func app(_ name: String, _ playback: PlaybackState, kind: NowPlayingSourceKind = .app) -> NowPlayingInfo
        {
            NowPlayingInfo(
                title: "\(name) song", sourceName: name, sourceBundleID: "id.\(name)", kind: kind, playback: playback)
        }

        @Test func testArbiterPriorityMatrix() {
            let spotifyPlaying = app("Spotify", .playing)
            let musicPaused = app("Music", .paused)
            let musicPlaying = app("Music", .playing)
            let system = app("System", .playing, kind: .system)
            let tab = app("YouTube", .unknown, kind: .browser)

            XCTAssertNil(NowPlayingArbiter.choose([], previous: nil, audioActive: true))
            XCTAssertEqual(
                NowPlayingArbiter.choose([tab, spotifyPlaying], previous: nil, audioActive: true)?.sourceName,
                "Spotify",
                "a player that knows it is playing beats a guessed browser tab")
            XCTAssertEqual(
                NowPlayingArbiter.choose([musicPaused, tab], previous: nil, audioActive: true)?.sourceName, "YouTube",
                "audio is audible and the player is paused → the tab is the source")
            XCTAssertEqual(
                NowPlayingArbiter.choose([musicPaused, tab], previous: nil, audioActive: true)?.playback, .playing)
            XCTAssertEqual(
                NowPlayingArbiter.choose([musicPaused, tab], previous: nil, audioActive: false)?.sourceName, "Music")
            XCTAssertEqual(NowPlayingArbiter.choose([tab], previous: nil, audioActive: false)?.playback, .paused)
            XCTAssertEqual(
                NowPlayingArbiter.choose([spotifyPlaying, system], previous: nil, audioActive: true)?.sourceName,
                "System",
                "the system session ranks first")
            XCTAssertEqual(
                NowPlayingArbiter.choose([spotifyPlaying, musicPlaying], previous: musicPlaying, audioActive: true)?
                    .sourceName, "Music",
                "sticks with the previous source when both play")
            XCTAssertEqual(
                NowPlayingArbiter.choose([spotifyPlaying, musicPlaying], previous: nil, audioActive: true)?.sourceName,
                "Spotify",
                "otherwise provider order")
        }

        @Test func testArbiterExhaustiveCombinationsAlwaysPickAnExistingCandidate() {
            let pool = [
                app("Spotify", .playing), app("Spotify", .paused), app("Music", .playing), app("Music", .paused),
                app("System", .playing, kind: .system), app("System", .paused, kind: .system),
                app("YouTube", .unknown, kind: .browser), app("SoundCloud", .unknown, kind: .browser),
            ]
            var combos = 0
            for mask in 1..<(1 << pool.count) {
                let candidates = pool.indices.filter { mask & (1 << $0) != 0 }.map { pool[$0] }
                for previous in [nil] + candidates.map(Optional.some) {
                    for audio in [false, true] {
                        combos += 1
                        guard let chosen = NowPlayingArbiter.choose(candidates, previous: previous, audioActive: audio)
                        else {
                            XCTFail("non-empty candidates must yield a choice")
                            continue
                        }
                        XCTAssertTrue(
                            candidates.contains { $0.sourceKey == chosen.sourceKey && $0.title == chosen.title })
                        if candidates.contains(where: { $0.kind != .browser && $0.playback == .playing }) {
                            XCTAssertTrue(
                                chosen.kind != .browser && chosen.isPlaying, "a known-playing source always wins")
                        }
                        if chosen.kind == .browser { XCTAssertNotEqual(chosen.playback, .unknown) }
                    }
                }
            }
            print("[combo] arbiter combinations: \(combos)")
        }
    }
}

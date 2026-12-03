import Foundation
import Testing

@testable import CoveCore

// Tests for the smoothed playback clock that lyrics follow.
extension CoveSuite {
    /// 2.3.6: lyrics follow a smoothed clock instead of jumping to every
    /// Now Playing report.
    struct PlaybackClockTests {
        static func report(
            _ elapsed: Double, at time: Double, playing: Bool = true, title: String = "blackout",
            duration: Double? = 180
        ) -> NowPlayingInfo {
            NowPlayingInfo(
                title: title, artist: "duskydemise", sourceName: "Spotify", sourceBundleID: "com.spotify.client",
                kind: .system, playback: playing ? .playing : .paused, duration: duration,
                elapsed: elapsed, sampledAt: time)
        }

        @Test func testStartsFromTheFirstReportAndRuns() {
            var clock = PlaybackClock()
            XCTAssertNil(clock.position(at: 5))
            XCTAssertFalse(clock.isRunning)
            clock.update(with: Self.report(40, at: 100), now: 100.2)
            XCTAssertTrue(clock.isRunning)
            XCTAssertEqual(clock.position(at: 100.2) ?? 0, 40.2, accuracy: 1e-9, "report extrapolated to arrival")
            XCTAssertEqual(clock.position(at: 103.2) ?? 0, 43.2, accuracy: 1e-9)
            XCTAssertEqual(clock.position(at: 10_000) ?? 0, 180, accuracy: 1e-9, "never past the end")
        }

        @Test func testALateReportNeverSendsTheLyricsBack() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(40, at: 100), now: 100)
            // 0.4 s behind what the clock shows.
            clock.update(with: Self.report(41.1, at: 101.5), now: 101.5)
            var last = clock.position(at: 101.5) ?? 0
            XCTAssertEqual(last, 41.5, accuracy: 1e-9, "no jump back on arrival")
            var time = 101.5
            while time < 104 {
                time += 0.01
                let now = clock.position(at: time) ?? 0
                XCTAssertGreaterThan(now, last, "keeps moving forward")
                XCTAssertGreaterThanOrEqual(now - last, 0.01 * 0.59, "no slower than 60 %")
                last = now
            }
            // Caught up with the report.
            XCTAssertEqual(clock.position(at: 104) ?? 0, 41.1 + 2.5, accuracy: 1e-6)
        }

        @Test func testAnEarlyReportIsCaughtUpGently() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(40, at: 100), now: 100)
            clock.update(with: Self.report(42.3, at: 102), now: 102)  // 0.3 ahead
            var last = clock.position(at: 102) ?? 0
            XCTAssertEqual(last, 42, accuracy: 1e-9)
            var time = 102.0
            while time < 103.5 {
                time += 0.01
                let now = clock.position(at: time) ?? 0
                XCTAssertLessThanOrEqual(now - last, 0.01 * 1.41, "no faster than 140 %")
                last = now
            }
            XCTAssertEqual(clock.position(at: 104) ?? 0, 44.3, accuracy: 1e-6)
        }

        @Test func testSeeksAndSkipsAreTakenAtOnce() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(40, at: 100), now: 100)
            clock.update(with: Self.report(95, at: 101), now: 101)
            XCTAssertEqual(clock.position(at: 101) ?? 0, 95, accuracy: 1e-9)
            clock.update(with: Self.report(10, at: 102), now: 102)
            XCTAssertEqual(clock.position(at: 102) ?? 0, 10, accuracy: 1e-9, "backwards too")
            clock.update(with: Self.report(3, at: 103, title: "next song"), now: 103)
            XCTAssertEqual(clock.position(at: 103) ?? 0, 3, accuracy: 1e-9, "new track: exactly")
        }

        @Test func testARepeatedOldPositionIsIgnored() {
            // Some apps keep reporting where they were at the last event.
            var clock = PlaybackClock()
            clock.update(with: Self.report(40, at: 100), now: 100)
            for step in 1...6 {
                let time = 100 + Double(step) * 1.5
                clock.update(with: Self.report(40, at: time), now: time)
                XCTAssertEqual(clock.position(at: time) ?? 0, 40 + Double(step) * 1.5, accuracy: 1e-9)
            }
        }

        @Test func testPauseFreezesAndResumeSnaps() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(40, at: 100), now: 100)
            clock.update(with: Self.report(41.7, at: 102, playing: false), now: 102)
            XCTAssertEqual(clock.position(at: 102) ?? 0, 41.7, accuracy: 1e-9)
            XCTAssertEqual(clock.position(at: 150) ?? 0, 41.7, accuracy: 1e-9)
            clock.update(with: Self.report(41.7, at: 160), now: 160)
            XCTAssertEqual(clock.position(at: 161) ?? 0, 42.7, accuracy: 1e-9)
            clock.update(with: nil, now: 162)
            XCTAssertNil(clock.position(at: 162))
            clock.update(with: Self.report(1, at: 163), now: .nan)
            XCTAssertFalse(clock.isRunning)
        }

        static func noPosition(at time: Double, playing: Bool = true, title: String = "blackout") -> NowPlayingInfo {
            NowPlayingInfo(
                title: title, artist: "duskydemise", sourceName: "Spotify", sourceBundleID: "com.spotify.client",
                kind: .system, playback: playing ? .playing : .paused, duration: 180,
                elapsed: nil, sampledAt: time)
        }

        /// A report without a position used to throw the clock away, so the
        /// lyrics went back to the intro dots while the song was being sung.
        @Test func testAReportWithoutAPositionDoesNotSendTheLyricsBack() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(40, at: 100), now: 100)
            clock.update(with: Self.noPosition(at: 102), now: 102)
            XCTAssertEqual(clock.position(at: 102) ?? 0, 42, accuracy: 1e-9, "keeps running")
            XCTAssertEqual(clock.position(at: 104) ?? 0, 44, accuracy: 1e-9)
            // Paused without a position: frozen where it was.
            clock.update(with: Self.noPosition(at: 105, playing: false), now: 105)
            XCTAssertEqual(clock.position(at: 120) ?? 0, 45, accuracy: 1e-9)
            // The next real report takes over.
            clock.update(with: Self.report(45, at: 130), now: 130)
            XCTAssertEqual(clock.position(at: 131) ?? 0, 46, accuracy: 1e-9)
        }

        @Test func testANewTrackWithoutAPositionCountsFromItsStart() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(178, at: 100), now: 100)
            clock.update(with: Self.noPosition(at: 102, title: "next song"), now: 102)
            XCTAssertEqual(clock.position(at: 102) ?? -1, 0, accuracy: 1e-9, "just started")
            XCTAssertEqual(clock.position(at: 107) ?? -1, 5, accuracy: 1e-9)
            // The first real report after the guess is taken at once.
            clock.update(with: Self.report(5.3, at: 107, title: "next song"), now: 107)
            XCTAssertEqual(clock.position(at: 117) ?? 0, 15.3, accuracy: 1e-6)
            clock.update(with: Self.report(60, at: 118, title: "next song"), now: 118)
            XCTAssertEqual(clock.position(at: 118) ?? 0, 60, accuracy: 1e-9)
        }

        /// After a guessed start at 0, the first real position is taken at
        /// once (easing a second's difference in took over two seconds).
        @Test func testTheFirstRealPositionAfterAGuessIsTakenAtOnce() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(178, at: 100), now: 100)
            clock.update(with: Self.noPosition(at: 102, title: "next song"), now: 102)
            clock.update(with: Self.report(1.8, at: 103, title: "next song"), now: 103)
            XCTAssertEqual(clock.position(at: 103) ?? 0, 1.8, accuracy: 1e-9, "no easing")
            // After that, small differences are eased again.
            clock.update(with: Self.report(2.3, at: 103.2, title: "next song"), now: 103.2)
            XCTAssertEqual(clock.position(at: 103.2) ?? 0, 2.0, accuracy: 1e-9, "eased, not jumped")
            XCTAssertEqual(clock.position(at: 105) ?? 0, 4.1, accuracy: 1e-6, "caught up")
        }

        @Test func testAFirstReportWithoutAPositionKnowsNothing() {
            var clock = PlaybackClock()
            clock.update(with: Self.noPosition(at: 100), now: 100)
            XCTAssertNil(clock.position(at: 100), "may be mid-song: no guess")
            // Nothing was playing before the new track: no guess either.
            clock.update(with: Self.report(10, at: 110, playing: false), now: 110)
            clock.update(with: Self.noPosition(at: 111, title: "other"), now: 111)
            XCTAssertNil(clock.position(at: 111))
        }

        /// The reader's state is re-stamped on every poll; that alone isn't
        /// news (it re-ran the lyrics, palette and backdrop every poll).
        @Test func testARestampedReportIsNotNews() {
            let first = Self.report(40, at: 100)
            XCTAssertTrue(Self.report(42, at: 102).sameApartFromClock(first, now: 103))
            XCTAssertTrue(Self.report(42.03, at: 102).sameApartFromClock(first, now: 103), "within 0.05 s")
            XCTAssertFalse(Self.report(42.2, at: 102).sameApartFromClock(first, now: 103), "a real correction")
            XCTAssertFalse(Self.report(42, at: 102, playing: false).sameApartFromClock(first, now: 103))
            XCTAssertFalse(Self.report(42, at: 102, title: "other").sameApartFromClock(first, now: 103))
            XCTAssertFalse(Self.report(42, at: 102, duration: 200).sameApartFromClock(first, now: 103))
            XCTAssertFalse(Self.noPosition(at: 102).sameApartFromClock(first, now: 103))
            XCTAssertTrue(Self.noPosition(at: 102).sameApartFromClock(Self.noPosition(at: 90), now: 103))
            XCTAssertFalse(first.sameApartFromClock(nil, now: 103))
        }

        @Test func testCovesOwnSeekWaitsForThePlayer() {
            var clock = PlaybackClock()
            clock.update(with: Self.report(40, at: 100), now: 100)
            clock.seek(to: 120, now: 101)
            XCTAssertEqual(clock.position(at: 101) ?? 0, 120, accuracy: 1e-9)
            // A poll answered before the player moved: ignored.
            clock.update(with: Self.report(41.2, at: 101.3), now: 101.3)
            XCTAssertEqual(clock.position(at: 101.3) ?? 0, 120.3, accuracy: 1e-9)
            // The player confirms (a little off): followed gently.
            clock.update(with: Self.report(120.9, at: 101.8), now: 101.8)
            XCTAssertEqual(clock.position(at: 101.8) ?? 0, 120.8, accuracy: 1e-9)
            XCTAssertEqual(clock.position(at: 104) ?? 0, 123.1, accuracy: 1e-6)
            // A late stale reply inside the hold is still ignored...
            clock.update(with: Self.report(41.9, at: 102.5), now: 102.5)
            XCTAssertEqual(clock.position(at: 102.5) ?? 0, 121.6, accuracy: 1e-6)
            // ...and once the hold is over, a real seek elsewhere is taken.
            clock.update(with: Self.report(30, at: 105), now: 105)
            XCTAssertEqual(clock.position(at: 105) ?? 0, 30, accuracy: 1e-9)
            // A seek the player never confirms gives way after the hold.
            clock.seek(to: 90, now: 106)
            clock.update(with: Self.report(31.5, at: 107), now: 107)
            XCTAssertEqual(clock.position(at: 107) ?? 0, 91, accuracy: 1e-9)
            clock.update(with: Self.report(33.5, at: 109), now: 109)
            XCTAssertEqual(clock.position(at: 109) ?? 0, 33.5, accuracy: 1e-9)
            var idle = PlaybackClock()
            idle.seek(to: 10, now: 1)
            XCTAssertNil(idle.position(at: 1), "nothing to seek")
        }

        /// The bug report: reports every 1.5 s, each read 0-400 ms before it
        /// arrives and stamped late, sometimes repeating. Following them
        /// directly sent lines back and forth; the clock must keep every
        /// line change forward and stay close to the truth.
        @Test func testJitteryReportsNeverRepeatALine() {
            var lines: [LyricLine] = []
            var stamp = 1.0
            while stamp < 175 {
                lines.append(LyricLine(time: stamp, text: "line \(lines.count)"))
                stamp += 1.6
            }
            let lyrics = Lyrics(lines: lines, timing: .synced, source: "t")
            var clock = PlaybackClock()
            var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
            func random() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double(seed >> 11) / Double(1 << 53)
            }
            let start = 1_000.0
            var nextReport = start
            var lastIndex = -1
            var lastPosition = -1.0
            var worst = 0.0
            var time = start
            var naiveBackSteps = 0
            var naiveLast = -1
            var naive: NowPlayingInfo?
            while time < start + 170 {
                if time >= nextReport {
                    let truth = time - start
                    // Read up to 0.4 s before arrival but stamped on arrival
                    // (the old bug), or a stale repeat.
                    let lag = random() * 0.4
                    let report = Self.report(max(truth - lag, 0), at: time)
                    clock.update(with: report, now: time)
                    naive = report
                    nextReport += 1.5
                }
                let position = clock.position(at: time) ?? 0
                XCTAssertGreaterThanOrEqual(position, lastPosition, "never backwards")
                lastPosition = position
                worst = max(worst, abs(position - (time - start)))
                if let index = lyrics.index(at: position) {
                    XCTAssertGreaterThanOrEqual(index, lastIndex, "a line never comes back")
                    lastIndex = index
                }
                if let naiveIndex = naive.flatMap({ lyrics.index(at: $0.elapsed(at: time) ?? 0) }) {
                    if naiveIndex < naiveLast { naiveBackSteps += 1 }
                    naiveLast = naiveIndex
                }
                time += 1.0 / 30
            }
            XCTAssertLessThan(worst, 0.5, "stays within half a second")
            XCTAssertGreaterThan(naiveBackSteps, 0, "the old way did repeat lines")
            print("[sync] worst error \(String(format: "%.2f", worst)) s; old way stepped back \(naiveBackSteps) times")
        }
    }
}

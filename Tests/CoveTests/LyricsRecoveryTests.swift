import Foundation
import Testing

@testable import CoveCore

// Tests that lyrics recover: length disagreements, failed searches, cache eviction.
extension CoveSuite {
    /// 2.3.7: lyrics that went missing mid-song come back.
    struct LyricsRecoveryTests {
        static let lust = LyricsQuery.key(title: "Lust", artist: "Marino", duration: 115.294)

        @Test func testSameSongToleratesLengthDisagreements() {
            XCTAssertEqual(Self.lust, "lust|marino|115")
            XCTAssertTrue(
                LyricsQuery.sameSong(Self.lust, LyricsQuery.key(title: "Lust", artist: "Marino", duration: nil)))
            XCTAssertTrue(
                LyricsQuery.sameSong(Self.lust, LyricsQuery.key(title: "LUST", artist: "Marino", duration: 117)))
            XCTAssertTrue(
                LyricsQuery.sameSong(
                    Self.lust, LyricsQuery.key(title: "Lust (Remastered)", artist: "Marino & X", duration: 115)))
            XCTAssertFalse(
                LyricsQuery.sameSong(Self.lust, LyricsQuery.key(title: "Lust", artist: "Marino", duration: 136)),
                "another recording")
            XCTAssertFalse(
                LyricsQuery.sameSong(Self.lust, LyricsQuery.key(title: "Lust", artist: "Someone", duration: 115)))
            XCTAssertFalse(
                LyricsQuery.sameSong(Self.lust, LyricsQuery.key(title: "Love", artist: "Marino", duration: 115)))
            XCTAssertTrue(LyricsQuery.sameSong("a|b|c|d|120", "a|b|c|d|0"), "a | in the title")
            XCTAssertFalse(LyricsQuery.sameSong("a|b|c|120", "a|b|d|120"))
            XCTAssertFalse(LyricsQuery.sameSong("junk", "junk2"))
        }

        @Test func testWhenToCarryOnWithTheCurrentLookup() {
            let unknown = LyricsQuery.key(title: "Lust", artist: "Marino", duration: nil)
            let close = LyricsQuery.key(title: "Lust", artist: "Marino", duration: 114)
            let other = LyricsQuery.key(title: "Next", artist: "Marino", duration: 200)
            // Lyrics showing: a length wobble changes nothing.
            XCTAssertTrue(LyricsQuery.keepsLookup(current: Self.lust, incoming: unknown, showing: true, asking: false))
            XCTAssertTrue(LyricsQuery.keepsLookup(current: Self.lust, incoming: close, showing: true, asking: false))
            // A lookup out: kept, unless it lacks the length and the new one has it.
            XCTAssertTrue(LyricsQuery.keepsLookup(current: Self.lust, incoming: unknown, showing: false, asking: true))
            XCTAssertFalse(LyricsQuery.keepsLookup(current: unknown, incoming: Self.lust, showing: false, asking: true))
            XCTAssertTrue(LyricsQuery.keepsLookup(current: unknown, incoming: Self.lust, showing: true, asking: false))
            // Nothing shown, nothing out: start over (a "none" may be stale).
            XCTAssertFalse(LyricsQuery.keepsLookup(current: Self.lust, incoming: close, showing: false, asking: false))
            XCTAssertTrue(
                LyricsQuery.keepsLookup(current: Self.lust, incoming: Self.lust, showing: false, asking: false))
            // Another track always starts over.
            XCTAssertFalse(LyricsQuery.keepsLookup(current: Self.lust, incoming: other, showing: true, asking: true))
        }

        @Test func testAFailedSearchIsNotRememberedAsNoLyrics() {
            let found = LyricsQuery.Outcome.lyrics(
                Lyrics(
                    lines: [LyricLine(time: 1, text: "Her name is Lust")],
                    timing: .estimated, source: "LRCLIB"))
            // 404 from the exact lookup, then the search didn't get through.
            XCTAssertNil(LyricsQuery.settle(fallback: .notFound, reachedServer: true, searchFailed: true))
            // Both answered, nothing there: that's final.
            XCTAssertEqual(LyricsQuery.settle(fallback: .notFound, reachedServer: true, searchFailed: false), .notFound)
            // Couldn't reach LRCLIB at all.
            XCTAssertNil(LyricsQuery.settle(fallback: .notFound, reachedServer: false, searchFailed: false))
            // Something real always counts.
            XCTAssertEqual(
                LyricsQuery.settle(fallback: .instrumental, reachedServer: true, searchFailed: true), .instrumental)
            XCTAssertEqual(LyricsQuery.settle(fallback: found, reachedServer: false, searchFailed: true), found)
        }

        @Test func testCacheForgetsAnEntry() {
            var cache = LyricsCache(capacity: 2)
            cache.store(.notFound, for: "a")
            cache.store(.instrumental, for: "b")
            cache.remove("a")
            XCTAssertNil(cache.value(for: "a"))
            XCTAssertEqual(cache.count, 1)
            cache.store(.notFound, for: "c")
            cache.store(.notFound, for: "d")
            XCTAssertEqual(cache.count, 2, "a removed key doesn't hold a slot")
            XCTAssertNil(cache.value(for: "b"))
            cache.remove("zzz")
            XCTAssertEqual(cache.count, 2)
        }
    }
}

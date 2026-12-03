import Foundation
import Testing

@testable import CoveCore

// Tests for the Now Playing reader's message framing and decoding.
extension CoveSuite {
    struct NowPlayingBridgeTests {
        private func payload(_ dictionary: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        }

        private func frame(_ data: Data) -> Data {
            let size = UInt32(data.count)
            return Data([UInt8(size >> 24), UInt8((size >> 16) & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)])
                + data
        }

        // MARK: Frames

        @Test func testFramesSplitAcrossAndWithinReads() throws {
            let first = try payload(["type": "ready"])
            let second = try payload(["type": "none"])
            let stream = frame(first) + frame(second)
            var frames = NowPlayingBridgeFrames()
            var out: [Data] = []
            // One byte at a time: nothing is lost or repeated.
            for byte in stream { out += frames.append(Data([byte])) }
            XCTAssertEqual(out, [first, second])
            // All at once.
            var whole = NowPlayingBridgeFrames()
            XCTAssertEqual(whole.append(stream), [first, second])
            XCTAssertFalse(whole.isCorrupt)
        }

        @Test func testPartialFrameWaitsForTheRest() throws {
            let data = try payload(["type": "ready"])
            let stream = frame(data)
            var frames = NowPlayingBridgeFrames()
            XCTAssertTrue(frames.append(stream.prefix(3)).isEmpty)
            XCTAssertTrue(frames.append(stream.dropFirst(3).prefix(2)).isEmpty)
            XCTAssertEqual(frames.append(stream.dropFirst(5)), [data])
        }

        @Test func testImpossibleLengthMarksTheStreamCorrupt() throws {
            var zero = NowPlayingBridgeFrames()
            XCTAssertTrue(zero.append(Data([0, 0, 0, 0, 1, 2])).isEmpty)
            XCTAssertTrue(zero.isCorrupt)
            // Corrupt stays corrupt: later good frames are not trusted.
            XCTAssertTrue(zero.append(frame(try payload(["type": "ready"]))).isEmpty)

            var huge = NowPlayingBridgeFrames()
            XCTAssertTrue(huge.append(Data([0xFF, 0xFF, 0xFF, 0xFF])).isEmpty)
            XCTAssertTrue(huge.isCorrupt)

            // A good frame before the bad length still comes out.
            var mixed = NowPlayingBridgeFrames()
            let good = try payload(["type": "none"])
            XCTAssertEqual(mixed.append(frame(good) + Data([0, 0, 0, 0])), [good])
            XCTAssertTrue(mixed.isCorrupt)
        }

        // MARK: Messages

        @Test func testDecodesReadyNoneAndInfo() throws {
            XCTAssertEqual(NowPlayingBridgeMessage.decode(try payload(["type": "ready"])), .ready)
            XCTAssertEqual(NowPlayingBridgeMessage.decode(try payload(["type": "none"])), .nothing)
            let art = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
            let message = NowPlayingBridgeMessage.decode(
                try payload([
                    "type": "info", "title": " Lightning ", "artist": "Brave Band", "album": "Bottle",
                    "duration": 215.5, "elapsed": 30.0, "rate": 1.0, "timestamp": 700_000_000.0,
                    "playing": true, "pid": 4242, "bundle": "com.brave.Browser.helper",
                    "parentBundle": "com.brave.Browser", "artwork": art, "artworkMIME": "image/jpeg",
                ]))
            guard case .info(let state) = message else {
                Issue.record("expected info, got \(String(describing: message))")
                return
            }
            XCTAssertEqual(state.title, "Lightning")
            XCTAssertEqual(state.artist, "Brave Band")
            XCTAssertEqual(state.album, "Bottle")
            XCTAssertEqual(state.duration ?? 0, 215.5, accuracy: 1e-9)
            XCTAssertEqual(state.elapsed ?? 0, 30, accuracy: 1e-9)
            XCTAssertTrue(state.isPlaying)
            XCTAssertEqual(state.pid, 4242)
            XCTAssertEqual(state.artwork, art)
            XCTAssertFalse(state.artworkUnchanged)
            // Credited to the browser, not its helper.
            XCTAssertEqual(state.appBundleID, "com.brave.Browser")
        }

        @Test func testHelperBundleIsCanonicalisedWhenThereIsNoParent() throws {
            let message = NowPlayingBridgeMessage.decode(
                try payload([
                    "type": "info", "title": "Song", "playing": false, "bundle": "com.google.Chrome.helper.renderer",
                ]))
            guard case .info(let state) = message else {
                Issue.record("expected info")
                return
            }
            XCTAssertEqual(state.appBundleID, "com.google.Chrome")
            XCTAssertNil(state.parentBundleID)
            XCTAssertFalse(state.isPlaying)
        }

        @Test func testMalformedPayloadsAreRejected() throws {
            XCTAssertNil(NowPlayingBridgeMessage.decode(Data()))
            XCTAssertNil(NowPlayingBridgeMessage.decode(Data("not a plist".utf8)))
            XCTAssertNil(NowPlayingBridgeMessage.decode(try payload(["kind": "info"])))
            XCTAssertNil(NowPlayingBridgeMessage.decode(try payload(["type": "mystery"])))
            // Info without a title is nothing playing, not a blank card.
            XCTAssertEqual(NowPlayingBridgeMessage.decode(try payload(["type": "info", "title": "  "])), .nothing)
            XCTAssertEqual(NowPlayingBridgeMessage.decode(try payload(["type": "info", "artist": "x"])), .nothing)
        }

        @Test func testPlayingFallsBackToRateAndBadNumbersAreDropped() throws {
            let message = NowPlayingBridgeMessage.decode(
                try payload([
                    "type": "info", "title": "Song", "rate": 1.0, "duration": "long", "elapsed": -0.0,
                    "artwork": Data(),
                    "artworkUnchanged": true,
                ]))
            guard case .info(let state) = message else {
                Issue.record("expected info")
                return
            }
            XCTAssertTrue(state.isPlaying)
            XCTAssertNil(state.duration)
            XCTAssertNil(state.artwork)
            XCTAssertTrue(state.artworkUnchanged)
        }

        // MARK: Time

        @Test func testElapsedMovesOnWhilePlayingAndStopsAtTheEnd() {
            var state = NowPlayingBridgeState(
                title: "Song", duration: 100, elapsed: 10, rate: 1, timestamp: 1000,
                isPlaying: true)
            XCTAssertEqual(state.elapsed(atReferenceTime: 1005) ?? 0, 15, accuracy: 1e-9)
            XCTAssertEqual(state.elapsed(atReferenceTime: 5000) ?? 0, 100, accuracy: 1e-9)
            // A clock behind the timestamp never moves it backwards.
            XCTAssertEqual(state.elapsed(atReferenceTime: 990) ?? 0, 10, accuracy: 1e-9)
            state.rate = 2
            XCTAssertEqual(state.elapsed(atReferenceTime: 1005) ?? 0, 20, accuracy: 1e-9)
            state.isPlaying = false
            XCTAssertEqual(state.elapsed(atReferenceTime: 1005) ?? 0, 10, accuracy: 1e-9)
            state.elapsed = nil
            XCTAssertNil(state.elapsed(atReferenceTime: 1005))
        }

        /// A playing session with no rate (or a rate of 0) used to keep the
        /// elapsed time from `timestamp`, which can be a minute old: the
        /// lyrics sat at that spot (the intro dots) while the song was sung.
        @Test func testPlayingWithoutARateStillMovesOn() throws {
            var state = NowPlayingBridgeState(
                title: "Song", duration: 200, elapsed: 0, rate: 0, timestamp: 1000,
                isPlaying: true)
            XCTAssertEqual(state.elapsed(atReferenceTime: 1060) ?? 0, 60, accuracy: 1e-9, "counts as 1x")
            state.rate = .nan
            XCTAssertEqual(state.elapsed(atReferenceTime: 1005) ?? 0, 5, accuracy: 1e-9)
            state.isPlaying = false
            XCTAssertEqual(state.elapsed(atReferenceTime: 1060) ?? 0, 0, accuracy: 1e-9, "paused stays put")
            // Decoded from the reader: "playing" with no rate key at all.
            let message = NowPlayingBridgeMessage.decode(
                try payload([
                    "type": "info", "title": "Song", "elapsed": 10.0, "timestamp": 1000.0, "duration": 200.0,
                    "playing": true,
                ]))
            guard case .info(let decoded)? = message else {
                Issue.record("expected info")
                return
            }
            XCTAssertTrue(decoded.isPlaying)
            XCTAssertEqual(decoded.elapsed(atReferenceTime: 1005) ?? 0, 15, accuracy: 1e-9)
        }

        @Test func testInfoIsASystemCandidateTheArbiterTrusts() {
            let state = NowPlayingBridgeState(
                title: "Song", artist: "Band", duration: 200, elapsed: 50, rate: 1,
                timestamp: 1000, isPlaying: true, parentBundleID: "com.brave.Browser")
            let info = state.info(
                sourceName: "Brave", sourceBundleID: state.appBundleID, uptime: 42, referenceTime: 1010)
            XCTAssertEqual(info.kind, .system)
            XCTAssertTrue(info.isPlaying)
            XCTAssertEqual(info.sampledAt, 42)
            XCTAssertEqual(info.elapsed ?? 0, 60, accuracy: 1e-9)
            XCTAssertEqual(info.sourceBundleID, "com.brave.Browser")

            // A playing system entry beats a browser tab guessed from sound,
            // even while that browser leads.
            let tab = NowPlayingInfo(
                title: "Other video", sourceName: "Brave", sourceBundleID: "com.brave.Browser",
                kind: .browser, playback: .unknown)
            let chosen = NowPlayingArbiter.choose(
                [tab, info], previous: tab, audioActive: true,
                preferredBundleID: "com.brave.Browser")
            XCTAssertEqual(chosen?.title, "Song")
        }

        // MARK: Tabs

        @Test func testFocusingAnotherMediaTabKeepsTheOneShown() {
            func tab(_ title: String) -> NowPlayingInfo {
                NowPlayingInfo(
                    title: title, sourceName: "Brave", sourceBundleID: "com.brave.Browser", kind: .browser,
                    playback: .unknown)
            }
            let song = tab("The song")
            let video = tab("I Caught Lightning in a Bottle")
            // The video's tab is now in front (listed first); the song tab
            // was showing and is still open.
            let chosen = NowPlayingArbiter.choose(
                [video, song], previous: song, audioActive: true,
                preferredBundleID: "com.brave.Browser")
            XCTAssertEqual(chosen?.title, "The song")
            XCTAssertEqual(chosen?.playback, .playing)
            // The song tab closed or moved on: back to the front tab.
            let next = NowPlayingArbiter.choose(
                [video], previous: song, audioActive: true,
                preferredBundleID: "com.brave.Browser")
            XCTAssertEqual(next?.title, "I Caught Lightning in a Bottle")
        }
    }
}

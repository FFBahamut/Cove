import Testing

@testable import CoveCore
@testable import CoveKit

// Tests for AccessibilityText helper strings.
extension CoveSuite {
    struct AccessibilityTextTests {
        @Test func testTitleAndArtist() {
            #expect(
                AccessibilityText.closedCapsuleLabel(title: "Blinding Lights", artist: "The Weeknd")
                    == "Cove, now playing: Blinding Lights by The Weeknd")
            let info = NowPlayingInfo(
                title: "Shape of You", artist: "Ed Sheeran", sourceName: "Spotify", kind: .app, playback: .playing)
            #expect(AccessibilityText.closedCapsuleLabel(nowPlaying: info) == "Cove, now playing: Shape of You by Ed Sheeran")
        }

        @Test func testTitleOnly() {
            #expect(AccessibilityText.closedCapsuleLabel(title: "Midnight City", artist: nil) == "Cove, now playing: Midnight City")
            #expect(AccessibilityText.closedCapsuleLabel(title: "Midnight City", artist: "") == "Cove, now playing: Midnight City")
            #expect(AccessibilityText.closedCapsuleLabel(title: "  Midnight City  ", artist: "   ") == "Cove, now playing: Midnight City")
        }

        @Test func testNothingPlayingAndEmptyStrings() {
            #expect(AccessibilityText.closedCapsuleLabel(nowPlaying: nil) == "Cove")
            #expect(AccessibilityText.closedCapsuleLabel(title: nil, artist: nil) == "Cove")
            #expect(AccessibilityText.closedCapsuleLabel(title: "", artist: "") == "Cove")
            #expect(AccessibilityText.closedCapsuleLabel(title: "   ", artist: "Someone") == "Cove")
        }

        @Test func testPlayPauseLabel() {
            #expect(AccessibilityText.playPauseLabel(isPlaying: true) == "Pause")
            #expect(AccessibilityText.playPauseLabel(isPlaying: false) == "Play")
        }
    }
}

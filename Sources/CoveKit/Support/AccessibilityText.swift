import CoveCore
import Foundation

/// VoiceOver strings shared by island controls and tested without AppKit.
public enum AccessibilityText: Sendable {
    /// Spoken label for the compact play / pause overlay on artwork.
    public static func playPauseLabel(isPlaying: Bool) -> String {
        isPlaying ? "Pause" : "Play"
    }

    /// Spoken label for the closed capsule: `"Cove, now playing: <title> by <artist>"`,
    /// `"Cove, now playing: <title>"`, or `"Cove"` when nothing is playing.
    public static func closedCapsuleLabel(title: String?, artist: String?) -> String {
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanTitle.isEmpty else { return "Cove" }
        let cleanArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cleanArtist.isEmpty {
            return "Cove, now playing: \(cleanTitle)"
        }
        return "Cove, now playing: \(cleanTitle) by \(cleanArtist)"
    }

    /// Convenience overload reading from `NowPlayingInfo`.
    public static func closedCapsuleLabel(nowPlaying: NowPlayingInfo?) -> String {
        closedCapsuleLabel(title: nowPlaying?.title, artist: nowPlaying?.artist)
    }
}

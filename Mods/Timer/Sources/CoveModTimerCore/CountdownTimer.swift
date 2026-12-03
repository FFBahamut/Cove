import Foundation

// MARK: - Cove's timer

/// A simple countdown (menu > Timer). Pure: the caller schedules a wake-up
/// for `end` and asks `isFinished`.
public struct CountdownTimer: Sendable, Equatable {
    public let duration: TimeInterval
    public let end: TimeInterval

    /// Starts a timer of `duration` seconds at `now` (monotonic). Durations
    /// are clamped to 1 s ... 24 h.
    public init(duration: TimeInterval, now: TimeInterval) {
        let clamped = duration.isFinite ? min(max(duration, 1), 24 * 3600) : 60
        self.duration = clamped
        self.end = now + clamped
    }

    public func remaining(at now: TimeInterval) -> TimeInterval {
        max(end - now, 0)
    }

    public func isFinished(at now: TimeInterval) -> Bool {
        now >= end
    }

    /// 0 at the start, 1 when done.
    public func progress(at now: TimeInterval) -> Double {
        min(max(1 - remaining(at: now) / duration, 0), 1)
    }

    /// "4:59", "1:02:03".
    public static func format(_ seconds: TimeInterval) -> String {
        let total = Int(max(seconds.isFinite ? seconds : 0, 0).rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// "5 Minute Timer", "1 Hour Timer", "90 Second Timer".
    public static func label(for duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded())
        if seconds % 3600 == 0 {
            let hours = seconds / 3600
            return "\(hours) Hour Timer"
        }
        if seconds % 60 == 0 {
            let minutes = seconds / 60
            return "\(minutes) Minute Timer"
        }
        return "\(seconds) Second Timer"
    }

    /// Menu choices, in seconds.
    public static let presets: [TimeInterval] = [60, 3 * 60, 5 * 60, 10 * 60, 15 * 60, 25 * 60, 45 * 60, 3600]
}

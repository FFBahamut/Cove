import CoveCore
import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

// MARK: - Next calendar event

/// The next meeting as the open island shows it ("Standup · in 12 min").
public struct UpcomingEvent: Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    /// Calendar colour (sRGB), for the little dot.
    public var color: RGBAColor
    /// Video call link found in the event, if any.
    public var callURL: URL?

    public init(title: String, start: Date, end: Date, color: RGBAColor = RGBAColor(0.4, 0.7, 1), callURL: URL? = nil) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.isEmpty ? "Untitled event" : trimmed
        self.start = start
        self.end = max(end, start)
        self.color = color
        self.callURL = callURL
    }

    /// "in 12 min", "in 1 h 5 min", "now · 20 min left"; nil once it's over.
    public func countdown(at now: Date) -> String? {
        if now >= end { return nil }
        if now >= start {
            let left = Self.minutes(end.timeIntervalSince(now))
            return left <= 1 ? "ending" : "now · \(Self.span(left)) left"
        }
        let until = Self.minutes(start.timeIntervalSince(now))
        return until <= 0 ? "starting" : "in \(Self.span(until))"
    }

    /// Starts within five minutes (or is running): the chip is highlighted.
    public func isImminent(at now: Date) -> Bool {
        now < end && start.timeIntervalSince(now) <= 5 * 60
    }

    /// Whole minutes, rounded up (so "in 1 min" until it starts).
    static func minutes(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int((seconds / 60).rounded(.up))
    }

    static func span(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// The event to show from a day's list: the first one that hasn't
    /// ended, skipping all-day entries (the caller filters those), starting
    /// within `horizon`.
    public static func next(in events: [UpcomingEvent], now: Date, horizon: TimeInterval = 12 * 3600) -> UpcomingEvent?
    {
        events
            .filter { $0.end > now && $0.start.timeIntervalSince(now) <= horizon }
            .min { $0.start < $1.start }
    }

    /// First Zoom / Meet / Teams / Webex / FaceTime link in `text`.
    public static func callURL(in text: String?) -> URL? {
        guard let text, !text.isEmpty else { return nil }
        let hosts = [
            "zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com",
        ]
        for word in text.split(whereSeparator: { $0.isWhitespace || $0 == "<" || $0 == ">" || $0 == "\"" }) {
            let candidate = String(word).trimmingCharacters(in: CharacterSet(charactersIn: ".,;()[]"))
            guard candidate.hasPrefix("https://"), let url = URL(string: candidate),
                let host = url.host?.lowercased()
            else { continue }
            if hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return url }
        }
        return nil
    }
}

import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

// MARK: - Which display

/// Which screen the island lives on.
public enum DisplayPreference: String, Sendable, CaseIterable {
    /// The built-in display with the notch if there is one, else the main
    /// display (the old behaviour).
    case automatic
    /// The display with the menu bar (System Settings > Displays > main).
    case main
    /// Whichever display the pointer is on (moves after a short pause).
    case followMouse

    public var displayName: String {
        switch self {
        case .automatic: return "Automatic (notch display)"
        case .main: return "Main Display"
        case .followMouse: return "Follow the Mouse"
        }
    }

    public init(persisted raw: String?) {
        self = raw.flatMap(DisplayPreference.init(rawValue:)) ?? .automatic
    }
}

/// Follow-the-mouse: moves the island to another display only after the
/// pointer has stayed there for `delay` (no jumping while crossing over),
/// and never while the island is open.
public struct ScreenFollower: Sendable, Equatable {
    public let delay: TimeInterval
    public private(set) var currentIndex: Int?
    private var candidate: Int?
    private var candidateSince: TimeInterval = 0

    public init(delay: TimeInterval = 0.45) {
        self.delay = delay.isFinite ? max(delay, 0) : 0.45
    }

    /// Index of the frame containing `point` (edges belong to the first
    /// match), nil when it's on none.
    public static func screenIndex(containing point: CGPoint, in frames: [CGRect]) -> Int? {
        frames.firstIndex { frame in
            point.x >= frame.minX && point.x <= frame.maxX && point.y >= frame.minY && point.y <= frame.maxY
        }
    }

    /// Records which display the island is on now (after a relayout).
    public mutating func settle(on index: Int?) {
        currentIndex = index
        candidate = nil
    }

    /// Feeds a pointer sample. Returns the display index to move to, or nil
    /// to stay.
    public mutating func update(pointer: CGPoint, frames: [CGRect], islandOpen: Bool, now: TimeInterval) -> Int? {
        guard let index = Self.screenIndex(containing: pointer, in: frames), index != currentIndex, !islandOpen else {
            candidate = nil
            return nil
        }
        if candidate != index {
            candidate = index
            candidateSince = now
        }
        guard now - candidateSince >= delay else { return nil }
        candidate = nil
        return index
    }

    /// When a pending move would be due (to schedule a check).
    public var pendingDeadline: TimeInterval? {
        candidate == nil ? nil : candidateSince + delay
    }
}

// MARK: - Gentle mode

/// "Calmer" rendering: softer beat pulse and glow at night, and lower frame
/// rates on battery.
public struct GentlePolicy: Sendable, Equatable {
    public var calmAtNight: Bool
    /// Hours (0...23) of the night window; it may wrap past midnight.
    public var nightStartHour: Int
    public var nightEndHour: Int
    /// On battery, use the Low Power Mode frame caps.
    public var saveBattery: Bool

    public init(calmAtNight: Bool = false, nightStartHour: Int = 22, nightEndHour: Int = 7, saveBattery: Bool = false) {
        self.calmAtNight = calmAtNight
        self.nightStartHour = min(max(nightStartHour, 0), 23)
        self.nightEndHour = min(max(nightEndHour, 0), 23)
        self.saveBattery = saveBattery
    }

    public func isNight(hour: Int) -> Bool {
        let h = ((hour % 24) + 24) % 24
        if nightStartHour == nightEndHour { return false }
        if nightStartHour < nightEndHour { return h >= nightStartHour && h < nightEndHour }
        return h >= nightStartHour || h < nightEndHour
    }

    /// Multiplier for the beat pulse (and the glow that follows it).
    public func motionScale(hour: Int) -> Float {
        calmAtNight && isNight(hour: hour) ? 0.35 : 1
    }

    /// Overall visualizer brightness.
    public func intensity(hour: Int) -> Double {
        calmAtNight && isNight(hour: hour) ? 0.72 : 1
    }

    /// Frame-rate profile to use given the real one.
    public func effectiveProfile(_ profile: PowerProfile) -> PowerProfile {
        saveBattery && profile == .battery ? .lowPower : profile
    }
}

// MARK: - Versions and the update feed

/// A dotted version ("1.2.10"); missing parts count as 0.
public struct AppVersion: Sendable, Comparable, CustomStringConvertible {
    public let parts: [Int]

    public init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        // Ignore build metadata / pre-release tails: "1.2.0-beta" -> 1.2.0.
        if let cut = text.firstIndex(where: { $0 == "-" || $0 == "+" || $0 == " " }) { text = String(text[..<cut]) }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.count <= 4 else { return nil }
        var values: [Int] = []
        for piece in pieces {
            guard let value = Int(piece), value >= 0 else { return nil }
            values.append(value)
        }
        // Kept as written ("1.1.0" shows as 1.1.0); comparisons pad with 0s.
        parts = values
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for i in 0..<count {
            let a = i < lhs.parts.count ? lhs.parts[i] : 0
            let b = i < rhs.parts.count ? rhs.parts[i] : 0
            if a != b { return a < b }
        }
        return false
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

/// The JSON file `Tools/release.sh` publishes next to each release:
/// `{"version": "1.1.0", "url": "https://…/Cove-1.1.0.zip", "sha256": "…", "notes": "…"}`.
public struct UpdateFeed: Sendable, Equatable {
    public let version: AppVersion
    public let downloadURL: URL
    public let sha256: String
    public let notes: String

    /// nil for anything malformed, non-https, or without a 64-hex checksum.
    public init?(json data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let versionText = object["version"] as? String, let version = AppVersion(versionText),
            let urlText = object["url"] as? String, let url = URL(string: urlText), url.scheme == "https",
            let sum = (object["sha256"] as? String)?.lowercased(),
            sum.count == 64, sum.allSatisfy({ $0.isHexDigit })
        else { return nil }
        self.version = version
        self.downloadURL = url
        self.sha256 = sum
        self.notes = (object["notes"] as? String) ?? ""
    }

    public func isNewer(than installed: String) -> Bool {
        guard let current = AppVersion(installed) else { return true }
        return current < version
    }

    /// Auto-check at most once a day.
    public static func isCheckDue(lastCheck: Date?, now: Date, interval: TimeInterval = 24 * 3600) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval || now < lastCheck
    }
}

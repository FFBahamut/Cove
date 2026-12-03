import Foundation

/// A short message the closed island widens to show for a moment: a volume
/// or brightness change, the charger, headphones, a finished timer.
public enum IslandBanner: Sendable, Equatable {
    /// Output volume `level` 0...1 (muted shows the crossed-out speaker).
    case volume(level: Float, muted: Bool)
    /// Display brightness 0...1.
    case brightness(level: Float)
    /// Power adapter connected (`percent` nil when the Mac has no battery).
    case charging(percent: Int?)
    /// Running on battery again.
    case onBattery(percent: Int?)
    /// A new audio output became the default (AirPods, other headphones).
    case audioDevice(name: String, isHeadphones: Bool)
    /// Cove's timer ran out.
    case timerFinished(label: String)

    /// Level meters update in place while they're showing; alerts queue.
    public var isLevel: Bool {
        switch self {
        case .volume, .brightness: return true
        default: return false
        }
    }

    /// Two banners of the same kind replace each other instead of queueing.
    public var kind: Int {
        switch self {
        case .volume: return 0
        case .brightness: return 1
        case .charging, .onBattery: return 2
        case .audioDevice: return 3
        case .timerFinished: return 4
        }
    }

    /// Seconds on screen after the last update.
    public var duration: TimeInterval {
        switch self {
        case .volume, .brightness: return 1.6
        case .charging, .onBattery: return 2.6
        case .audioDevice: return 3
        case .timerFinished: return 5
        }
    }

    /// SF Symbol for the leading icon.
    public var symbolName: String {
        switch self {
        case .volume(let level, let muted):
            if muted || level <= 0.001 { return "speaker.slash.fill" }
            if level < 0.34 { return "speaker.wave.1.fill" }
            if level < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness(let level):
            return level < 0.4 ? "sun.min.fill" : "sun.max.fill"
        case .charging: return "battery.100.bolt"
        case .onBattery(let percent):
            guard let percent else { return "battery.75" }
            if percent <= 15 { return "battery.25" }
            if percent <= 60 { return "battery.50" }
            return "battery.75"
        case .audioDevice(let name, let isHeadphones):
            let lower = name.lowercased()
            if lower.contains("airpods max") { return "airpodsmax" }
            if lower.contains("airpods pro") { return "airpodspro" }
            if lower.contains("airpods") { return "airpods" }
            return isHeadphones ? "headphones" : "hifispeaker.fill"
        case .timerFinished: return "timer"
        }
    }

    /// Main text (level banners show a bar instead, plus the percentage).
    public var title: String {
        switch self {
        case .volume(let level, let muted):
            return muted ? "Muted" : "\(Self.percent(level))%"
        case .brightness(let level):
            return "\(Self.percent(level))%"
        case .charging(let percent):
            return percent.map { "Charging · \($0)%" } ?? "Charging"
        case .onBattery(let percent):
            return percent.map { "On Battery · \($0)%" } ?? "On Battery"
        case .audioDevice(let name, _):
            return name
        case .timerFinished(let label):
            return label
        }
    }

    /// Small secondary text after the title, if any.
    public var subtitle: String? {
        switch self {
        case .audioDevice: return "Connected"
        case .timerFinished: return "Done"
        default: return nil
        }
    }

    /// Fill of the level bar (nil for alerts).
    public var level: Float? {
        switch self {
        case .volume(let level, let muted): return muted ? 0 : Self.unit(level)
        case .brightness(let level): return Self.unit(level)
        default: return nil
        }
    }

    static func unit(_ value: Float) -> Float {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    public static func percent(_ value: Float) -> Int {
        Int((unit(value) * 100).rounded())
    }
}

/// Which banner is showing and for how long. Level banners of the same kind
/// update the one on screen (holding a volume key just moves the bar);
/// alerts wait their turn behind it, newest of each kind only. Pure and
/// time-injected for tests.
public struct BannerQueue: Sendable, Equatable {
    public private(set) var current: IslandBanner?
    public private(set) var hideAt: TimeInterval = 0
    public private(set) var pending: [IslandBanner] = []
    /// Bumps whenever `current` changes or updates (drives animations).
    public private(set) var serial = 0

    public static let maximumPending = 4

    public init() {}

    /// Shows `banner` now, updates the one on screen, or queues it.
    public mutating func post(_ banner: IslandBanner, now: TimeInterval) {
        expire(now: now)
        if let current, current.kind == banner.kind {
            self.current = banner
            hideAt = now + banner.duration
            serial &+= 1
            return
        }
        if current == nil || banner.isLevel {
            // Level banners interrupt alerts (you're pressing a key right
            // now); the interrupted alert goes back to the front of the
            // queue.
            if let current, !current.isLevel {
                pending.removeAll { $0.kind == current.kind }
                pending.insert(current, at: 0)
            }
            show(banner, now: now)
            return
        }
        pending.removeAll { $0.kind == banner.kind }
        pending.append(banner)
        if pending.count > Self.maximumPending { pending.removeFirst(pending.count - Self.maximumPending) }
    }

    /// Drops the current banner once its time is up and moves to the next.
    /// Returns true when what's on screen changed.
    @discardableResult
    public mutating func expire(now: TimeInterval) -> Bool {
        guard current != nil, now >= hideAt else { return false }
        if pending.isEmpty {
            current = nil
            hideAt = 0
            serial &+= 1
        } else {
            show(pending.removeFirst(), now: now)
        }
        return true
    }

    /// Hides everything (the island opened, alerts switched off).
    public mutating func clear() {
        guard current != nil || !pending.isEmpty else { return }
        current = nil
        pending.removeAll()
        hideAt = 0
        serial &+= 1
    }

    /// When `expire` next has something to do.
    public var nextDeadline: TimeInterval? {
        current == nil ? nil : hideAt
    }

    private mutating func show(_ banner: IslandBanner, now: TimeInterval) {
        current = banner
        hideAt = now + banner.duration
        serial &+= 1
    }
}

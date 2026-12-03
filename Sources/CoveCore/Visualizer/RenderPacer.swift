import Foundation

/// How much rendering the current UI state needs.
public enum RenderDemand: Sendable, Equatable {
    /// Overlay hidden or Dormant: no rendering.
    case none
    /// Ambient Pulse: two tiny wings -> 30 fps is visually identical.
    case ambient
    /// Expanded pill: full 60 fps.
    case full
}

/// Power situation, which lowers the frame-rate caps.
public enum PowerProfile: Sendable, Equatable, CaseIterable {
    /// On AC power: 60 / 30 fps.
    case normal
    /// On battery: 40 / 20 fps (still fluid, ~⅓ less GPU and CPU work).
    case battery
    /// Low Power Mode: 30 / 15 fps.
    case lowPower

    public var label: String {
        switch self {
        case .normal: return "AC power"
        case .battery: return "battery"
        case .lowPower: return "Low Power Mode"
        }
    }

    /// Low Power Mode wins over battery.
    public init(onBattery: Bool, lowPowerMode: Bool) {
        self = lowPowerMode ? .lowPower : (onBattery ? .battery : .normal)
    }
}

/// Chooses the render/analysis rate. Besides the per-state cap it detects a
/// *settled* picture (no audio and every bar/peak below a threshold for
/// `idleDelay`) and pauses rendering entirely, even while the pill is open,
/// so an expanded-but-silent Cove costs ~nothing. Any audio resumes the
/// demanded rate on the next probe.
public struct RenderPacer: Sendable, Equatable {
    public static let fullRate: Double = 60
    /// Cheap RMS-only probe rate used while rendering is paused.
    public static let probeRate: Double = 8

    public var idleDelay: TimeInterval
    public var settleThreshold: Float
    /// Lowers the caps on battery / in Low Power Mode.
    public var power: PowerProfile = .normal

    /// Current render rate in frames per second; 0 = paused.
    public private(set) var rate: Double = 0
    private var quietSince: TimeInterval?

    public init(idleDelay: TimeInterval = 1.2, settleThreshold: Float = 0.004) {
        self.idleDelay = idleDelay
        self.settleThreshold = settleThreshold
    }

    public static func cap(for demand: RenderDemand) -> Double {
        cap(for: demand, power: .normal)
    }

    public static func cap(for demand: RenderDemand, power: PowerProfile) -> Double {
        let full: Double
        switch power {
        case .normal: full = fullRate
        case .battery: full = 40
        case .lowPower: full = 30
        }
        switch demand {
        case .none: return 0
        case .ambient: return full / 2
        case .full: return full
        }
    }

    /// True while paused because the picture settled (not because of demand).
    public var isIdle: Bool { rate == 0 && quietSince != nil }

    /// Updates and returns the render rate.
    /// - Parameters:
    ///   - peakValue: the largest bar/peak value currently on screen.
    @discardableResult
    public mutating func update(demand: RenderDemand, audioActive: Bool, peakValue: Float, now: TimeInterval) -> Double
    {
        let cap = Self.cap(for: demand, power: power)
        guard cap > 0 else {
            quietSince = nil
            rate = 0
            return rate
        }
        let settled = !audioActive && !(peakValue.isFinite && peakValue >= settleThreshold)
        if settled {
            let since = quietSince ?? now
            quietSince = since
            rate = (now - since) >= idleDelay ? 0 : cap
        } else {
            quietSince = nil
            rate = cap
        }
        return rate
    }

    /// Timer interval for the analysis clock at the current rate.
    public var analysisInterval: TimeInterval {
        1 / (rate > 0 ? rate : Self.probeRate)
    }
}

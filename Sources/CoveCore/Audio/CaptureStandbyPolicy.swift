import Foundation

/// Decides when the SCK tap can be switched off completely.
///
/// If no process is using any output device and we've heard nothing for
/// `silenceGrace`, nothing can be playing, so capture goes to standby. Unknown
/// device state never allows standby, any sound resets the clock, and after
/// waking we stay up for at least `minimumAwake` so a flaky app can't make it
/// flap.
public struct CaptureStandbyPolicy: Sendable, Equatable {
    public enum Decision: Sendable, Equatable {
        case capture
        case standby
    }

    public var silenceGrace: TimeInterval
    public var minimumAwake: TimeInterval

    public private(set) var decision: Decision = .capture
    private var quietSince: TimeInterval?
    private var awakeSince: TimeInterval?

    public init(silenceGrace: TimeInterval = 20, minimumAwake: TimeInterval = 5) {
        self.silenceGrace = silenceGrace
        self.minimumAwake = minimumAwake
    }

    /// - Parameters:
    ///   - outputRunning: true if any output device is running somewhere,
    ///     false if none is, nil if unknown/unsupported.
    ///   - audioActive: Cove currently hears audio above the threshold.
    @discardableResult
    public mutating func update(outputRunning: Bool?, audioActive: Bool, now: TimeInterval) -> Decision {
        switch decision {
        case .standby:
            // Only an output stream (or unknown state) wakes us: there is no
            // audio to hear while the tap is down.
            if outputRunning != false || audioActive {
                decision = .capture
                awakeSince = now
                quietSince = nil
            }
        case .capture:
            if awakeSince == nil { awakeSince = now }
            if audioActive || outputRunning != false {
                quietSince = nil
            } else {
                let since = quietSince ?? now
                quietSince = since
                let awakeLongEnough = now - (awakeSince ?? now) >= minimumAwake
                if now - since >= silenceGrace && awakeLongEnough {
                    decision = .standby
                    awakeSince = nil
                }
            }
        }
        return decision
    }

    /// Forgets all history (capture restarted or stopped by the user).
    public mutating func reset() {
        decision = .capture
        quietSince = nil
        awakeSince = nil
    }

    /// When the next evaluation could flip to standby (for a one-shot timer),
    /// or nil if standby is not pending.
    public var standbyDeadline: TimeInterval? {
        guard decision == .capture, let quietSince else { return nil }
        return max(quietSince + silenceGrace, (awakeSince ?? quietSince) + minimumAwake)
    }
}

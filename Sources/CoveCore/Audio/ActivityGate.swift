import Foundation

/// Decides whether audio is "playing" from the measured level, with two
/// kinds of hysteresis so quiet passages and the gap between two songs don't
/// flip the island between "Live" and "Listening" every few frames:
///
/// - level: it turns on above `onLevel` but only counts as quiet again
///   below the lower `offLevel`;
/// - time: it has to stay above for `riseDelay` to turn on, and below for
///   `fallDelay` to turn off. Any loud moment while waiting restarts the
///   wait.
public struct ActivityGate: Sendable, Equatable {
    public let onLevel: Float
    public let offLevel: Float
    public let riseDelay: TimeInterval
    public let fallDelay: TimeInterval

    public private(set) var isActive = false
    private var loudSince: TimeInterval?
    private var quietSince: TimeInterval?

    public init(
        onLevel: Float = 0.0035, offLevel: Float = 0.002,
        riseDelay: TimeInterval = 0.1, fallDelay: TimeInterval = 2.5
    ) {
        let on = onLevel.isFinite ? max(onLevel, 0) : 0.0035
        self.onLevel = on
        self.offLevel = offLevel.isFinite ? min(max(offLevel, 0), on) : on
        self.riseDelay = riseDelay.isFinite ? max(riseDelay, 0) : 0
        self.fallDelay = fallDelay.isFinite ? max(fallDelay, 0) : 0
    }

    /// Feeds one level measurement taken at `now` (monotonic seconds) and
    /// returns the gate's state. NaN / infinite levels count as silence.
    @discardableResult
    public mutating func update(level rawLevel: Float, now: TimeInterval) -> Bool {
        let level = rawLevel.isFinite ? rawLevel : 0
        if isActive {
            loudSince = nil
            if level >= offLevel {
                quietSince = nil
            } else {
                let start = quietSince ?? now
                quietSince = start
                if now - start >= fallDelay {
                    isActive = false
                    quietSince = nil
                }
            }
        } else {
            quietSince = nil
            if level > onLevel {
                let start = loudSince ?? now
                loudSince = start
                if now - start >= riseDelay {
                    isActive = true
                    loudSince = nil
                }
            } else {
                loudSince = nil
            }
        }
        return isActive
    }

    /// Back to silent at once (capture stopped, test signal switched off).
    public mutating func reset() {
        isActive = false
        loudSince = nil
        quietSince = nil
    }
}

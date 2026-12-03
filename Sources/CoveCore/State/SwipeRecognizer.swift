import Foundation

/// Track-skip direction produced by a horizontal swipe.
public enum SkipDirection: Sendable, Equatable {
    /// Fingers (or the dragged pointer) moved left.
    case next
    /// Fingers (or the dragged pointer) moved right.
    case previous
}

/// Turns two-finger horizontal scrolls (or wheel tilts) into one skip per
/// gesture. Horizontal travel has to pass `threshold` and clearly beat
/// vertical travel, momentum events are ignored, and there's a short cooldown
/// between skips. Wheel events without phases count as one gesture until
/// `legacyGap` passes.
///
/// Deltas are finger deltas (positive = right), already adjusted for natural
/// scrolling.
public struct SwipeRecognizer: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case began
        case changed
        case ended
        case cancelled
        /// Inertial scrolling after the fingers lifted.
        case momentum
        /// No phase information (classic scroll wheel).
        case legacy
    }

    /// Points of finger travel for precise (trackpad) deltas.
    public var threshold: Double = 36
    /// Line units for non-precise (wheel) deltas.
    public var legacyThreshold: Double = 3
    public var dominance: Double = 1.6
    public var cooldown: TimeInterval = 0.45
    public var legacyGap: TimeInterval = 0.35

    private var accumulatedX = 0.0
    private var accumulatedY = 0.0
    private var firedThisGesture = false
    private var lastFire: TimeInterval = -.infinity
    private var lastLegacyEvent: TimeInterval = -.infinity

    public init() {}

    public mutating func handle(
        fingerDeltaX: Double, deltaY: Double, phase: Phase, precise: Bool,
        now: TimeInterval
    ) -> SkipDirection? {
        let dx = fingerDeltaX.isFinite ? fingerDeltaX : 0
        let dy = deltaY.isFinite ? deltaY : 0
        switch phase {
        case .began:
            resetGesture()
            accumulate(dx, dy)
        case .changed:
            accumulate(dx, dy)
        case .ended, .cancelled:
            accumulate(dx, dy)
            let result = evaluate(threshold: precise ? threshold : legacyThreshold, now: now)
            resetGesture()
            return result
        case .momentum:
            return nil
        case .legacy:
            if now - lastLegacyEvent > legacyGap { resetGesture() }
            lastLegacyEvent = now
            accumulate(dx, dy)
        }
        return evaluate(threshold: precise ? threshold : legacyThreshold, now: now)
    }

    /// Discards any partial gesture (pointer left the area, pill collapsed).
    public mutating func resetGesture() {
        accumulatedX = 0
        accumulatedY = 0
        firedThisGesture = false
    }

    /// Mouse click-drag swipe (SwiftUI drag translation, points).
    public static func direction(
        forDragWidth width: Double, height: Double,
        threshold: Double = 40, dominance: Double = 1.6
    ) -> SkipDirection? {
        guard width.isFinite, height.isFinite, abs(width) >= threshold,
            abs(width) >= dominance * abs(height)
        else { return nil }
        return width < 0 ? .next : .previous
    }

    private mutating func accumulate(_ dx: Double, _ dy: Double) {
        // Bounded so a runaway device cannot overflow the accumulator.
        accumulatedX = min(max(accumulatedX + dx, -10_000), 10_000)
        accumulatedY = min(max(accumulatedY + dy, -10_000), 10_000)
    }

    private mutating func evaluate(threshold: Double, now: TimeInterval) -> SkipDirection? {
        guard !firedThisGesture,
            abs(accumulatedX) >= threshold,
            abs(accumulatedX) >= dominance * abs(accumulatedY),
            now - lastFire >= cooldown
        else { return nil }
        firedThisGesture = true
        lastFire = now
        return accumulatedX < 0 ? .next : .previous
    }
}

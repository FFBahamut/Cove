import Foundation

/// Pure maths behind scroll-for-volume and drag-to-seek (unit-tested; the
/// AppKit / CoreAudio / AppleScript glue only applies the results).
public enum MediaGestureMath {
    /// Trackpad points of finger travel for the full 0 -> 100 % volume range.
    public static let preciseFullRange: Double = 220
    /// Classic wheel: one notch = 1/16 (the same step as the volume keys).
    public static let lineStep: Float = 1.0 / 16
    /// Vertical travel must dominate horizontal by this ratio.
    public static let verticalDominance: Double = 1.6

    /// Whether a scroll delta is a deliberate vertical (volume) gesture.
    public static func isVertical(deltaX: Double, deltaY: Double) -> Bool {
        guard deltaX.isFinite, deltaY.isFinite, deltaY != 0 else { return false }
        return abs(deltaY) > abs(deltaX) * verticalDominance
    }

    /// New volume (0...1) after scrolling `fingerDeltaUp` (positive = fingers
    /// / wheel moved up, already corrected for natural scrolling).
    public static func volume(after current: Float, fingerDeltaUp: Double, precise: Bool) -> Float {
        let base = current.isFinite ? min(max(current, 0), 1) : 0
        guard fingerDeltaUp.isFinite, fingerDeltaUp != 0 else { return base }
        let change: Float
        if precise {
            change = Float(fingerDeltaUp / preciseFullRange)
        } else {
            // Wheels report whole (sometimes accelerated) lines: at most 3
            // steps per event so a fast spin cannot jump to 100 %.
            let lines = min(max(fingerDeltaUp, -3), 3)
            change = Float(lines) * lineStep
        }
        return min(max(base + change, 0), 1)
    }

    /// Playback position (seconds) for a tap / drag at `fraction` of the
    /// progress bar. Stays 0.5 s short of the end so a seek never skips the
    /// track by accident. nil when the duration is unknown.
    public static func seekTarget(fraction: Double, duration: Double?) -> Double? {
        guard let duration, duration.isFinite, duration > 0, fraction.isFinite else { return nil }
        let clamped = min(max(fraction, 0), 1)
        return min(clamped * duration, max(duration - 0.5, 0))
    }

    /// AppleScript real literal for a position: always "." as the decimal
    /// separator (independent of the user's locale), 0.01 s resolution.
    public static func appleScriptSeconds(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(seconds, 0) : 0
        let hundredths = Int((value * 100).rounded())
        let fraction = hundredths % 100
        return "\(hundredths / 100).\(fraction < 10 ? "0" : "")\(fraction)"
    }
}

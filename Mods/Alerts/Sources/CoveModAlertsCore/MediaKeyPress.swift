import Foundation

// MARK: - Media keys

/// One volume / brightness key event, decoded from an `NX_SYSDEFINED`
/// event's `data1` (subtype 8, "aux control button").
public struct MediaKeyPress: Sendable, Equatable {
    public enum Key: Sendable, Equatable {
        case volumeUp, volumeDown, mute, brightnessUp, brightnessDown
    }

    public let key: Key
    public let isDown: Bool
    public let isRepeat: Bool

    /// `NX_KEYTYPE_*` codes from IOKit's ev_keymap.h.
    static let soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    /// `NSEvent.EventSubtype` value of media / aux keys.
    public static let auxControlSubtype = 8

    /// nil for anything that isn't one of the five keys.
    public init?(subtype: Int, data1: Int) {
        guard subtype == Self.auxControlSubtype else { return nil }
        let code = (data1 & 0xFFFF_0000) >> 16
        let flags = data1 & 0xFFFF
        let state = (flags & 0xFF00) >> 8
        switch code {
        case Self.soundUp: key = .volumeUp
        case Self.soundDown: key = .volumeDown
        case Self.mute: key = .mute
        case Self.brightnessUp: key = .brightnessUp
        case Self.brightnessDown: key = .brightnessDown
        default: return nil
        }
        isDown = state == 0x0A
        isRepeat = flags & 0x1 == 1
    }

    /// Volume / brightness steps like macOS: 16 per full range, or 64 with
    /// Option-Shift held.
    public static func step(fine: Bool) -> Float {
        fine ? 1.0 / 64 : 1.0 / 16
    }

    /// Next level after a press, snapped to the step grid like the system.
    public static func level(after current: Float, up: Bool, fine: Bool) -> Float {
        let step = step(fine: fine)
        let value = current.isFinite ? min(max(current, 0), 1) : 0
        let steps = (value / step).rounded()
        let next = (steps + (up ? 1 : -1)) * step
        return min(max(next, 0), 1)
    }
}

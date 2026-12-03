import Foundation

/// The four deterministic visual states from the Cove spec.
public enum NotchState: Int, Sendable, Comparable, CaseIterable, CustomStringConvertible {
    /// 0 px outside the physical notch; render loop and FFT paused.
    case dormant = 0
    /// Audio is playing: +32 px per side with live mini bars.
    case ambientPulse = 1
    /// Hover / Option-N: full pill with waveform, CPU/RAM rings, media controls.
    case hoverTelemetry = 2
    /// Drag near the top edge / clicked open: pill + frosted drop tray.
    case activeShelf = 3

    public static func < (lhs: NotchState, rhs: NotchState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// States that show the full telemetry pill and accept mouse input.
    public var isExpanded: Bool { self >= .hoverTelemetry }

    public var description: String {
        switch self {
        case .dormant: return "Dormant"
        case .ambientPulse: return "Ambient Pulse"
        case .hoverTelemetry: return "Hover Telemetry"
        case .activeShelf: return "Active Drop Shelf"
        }
    }
}

/// Raw (un-debounced) signals fed into the state machine.
public struct NotchInputs: Sendable, Equatable {
    /// Audio RMS currently above the silence threshold.
    public var audioActive: Bool
    /// Cursor inside the hot zone (the notch zone when collapsed, the visible
    /// content when expanded - the caller supplies the right zone, which adds
    /// natural spatial hysteresis).
    public var pointerInside: Bool
    /// Option-N toggled the telemetry pill open.
    public var hotkeyPinned: Bool
    /// A real drag-and-drop session is within 40 px of the top edge.
    public var dragSessionNearTop: Bool
    /// A drag session is over the drop tray (NSDraggingDestination).
    public var dragInsideShelf: Bool
    /// The user explicitly opened the shelf (menu or pill button).
    public var shelfPinned: Bool
    /// The shelf holds at least one staged item.
    public var shelfHasItems: Bool
    /// The user explicitly collapsed the tray while it was showing staged
    /// items; hovering then shows only telemetry until the pill collapses.
    public var shelfHiddenByUser: Bool

    public init(
        audioActive: Bool = false,
        pointerInside: Bool = false,
        hotkeyPinned: Bool = false,
        dragSessionNearTop: Bool = false,
        dragInsideShelf: Bool = false,
        shelfPinned: Bool = false,
        shelfHasItems: Bool = false,
        shelfHiddenByUser: Bool = false
    ) {
        self.audioActive = audioActive
        self.pointerInside = pointerInside
        self.hotkeyPinned = hotkeyPinned
        self.dragSessionNearTop = dragSessionNearTop
        self.dragInsideShelf = dragInsideShelf
        self.shelfPinned = shelfPinned
        self.shelfHasItems = shelfHasItems
        self.shelfHiddenByUser = shelfHiddenByUser
    }
}

/// Boolean debouncer with independent rise/fall delays (temporal hysteresis).
public struct Debouncer: Sendable, Equatable {
    public private(set) var value: Bool
    private var pendingTarget: Bool?
    private var pendingSince: TimeInterval = 0

    public init(initialValue: Bool = false) {
        value = initialValue
    }

    /// Feeds a raw sample; the output flips only after the raw value has been
    /// stable for `riseDelay` (false->true) or `fallDelay` (true->false).
    @discardableResult
    public mutating func update(raw: Bool, now: TimeInterval, riseDelay: TimeInterval, fallDelay: TimeInterval) -> Bool
    {
        if raw == value {
            pendingTarget = nil
            return value
        }
        if pendingTarget != raw {
            pendingTarget = raw
            pendingSince = now
        }
        let delay = max(raw ? riseDelay : fallDelay, 0)
        // Same expression as `deadline(...)`, so a timer fired exactly at the
        // reported deadline always commits (`now - since >= delay` can be
        // false at that instant due to floating-point rounding, which would
        // make the host re-arm a timer for a deadline already in the past).
        if now >= pendingSince + delay {
            value = raw
            pendingTarget = nil
        }
        return value
    }

    /// Time at which a pending flip will commit, if one is pending.
    public func deadline(riseDelay: TimeInterval, fallDelay: TimeInterval) -> TimeInterval? {
        guard let target = pendingTarget else { return nil }
        return pendingSince + max(target ? riseDelay : fallDelay, 0)
    }
}

/// Deterministic, side-effect-free state machine. Time is injected so it is
/// fully unit-testable; the app drives it with `ProcessInfo.systemUptime`.
public struct NotchStateMachine: Sendable {
    public struct Timing: Sendable, Equatable {
        /// Audio must stay above threshold this long before Ambient appears.
        public var audioRiseDelay: TimeInterval
        /// Silence must last this long before collapsing (bridges song gaps).
        public var audioFallDelay: TimeInterval
        /// Pointer dwell before expanding (ignores fly-through cursors).
        public var hoverRiseDelay: TimeInterval
        /// Grace period after the pointer leaves before collapsing.
        public var hoverFallDelay: TimeInterval
        /// Keep the shelf open briefly after a drag leaves/ends.
        public var dragFallDelay: TimeInterval

        public init(
            audioRiseDelay: TimeInterval = 0.12,
            audioFallDelay: TimeInterval = 1.6,
            hoverRiseDelay: TimeInterval = 0.06,
            hoverFallDelay: TimeInterval = 0.35,
            dragFallDelay: TimeInterval = 0.6
        ) {
            self.audioRiseDelay = audioRiseDelay
            self.audioFallDelay = audioFallDelay
            self.hoverRiseDelay = hoverRiseDelay
            self.hoverFallDelay = hoverFallDelay
            self.dragFallDelay = dragFallDelay
        }
    }

    public let timing: Timing
    public private(set) var state: NotchState = .dormant
    public private(set) var inputs = NotchInputs()

    private var audio = Debouncer()
    private var hover = Debouncer()
    private var drag = Debouncer()

    public init(timing: Timing = Timing()) {
        self.timing = timing
    }

    /// Debounced flags, exposed for tests.
    var isAudioLatched: Bool { audio.value }
    var isDragLatched: Bool { drag.value }

    /// Applies new raw inputs at time `now` and returns the resulting state.
    @discardableResult
    public mutating func update(_ newInputs: NotchInputs, now: TimeInterval) -> NotchState {
        inputs = newInputs
        return evaluate(now: now)
    }

    /// Re-evaluates pending debounce timers without changing inputs.
    @discardableResult
    public mutating func tick(now: TimeInterval) -> NotchState {
        evaluate(now: now)
    }

    /// Earliest time at which a pending debounce could change the state.
    /// The host schedules a one-shot timer for it instead of polling.
    public var nextDeadline: TimeInterval? {
        [
            audio.deadline(riseDelay: timing.audioRiseDelay, fallDelay: timing.audioFallDelay),
            hover.deadline(riseDelay: timing.hoverRiseDelay, fallDelay: timing.hoverFallDelay),
            drag.deadline(riseDelay: 0, fallDelay: timing.dragFallDelay),
        ]
        .compactMap { $0 }
        .min()
    }

    /// Pure resolution of the target state from debounced flags.
    public static func resolve(
        audio: Bool,
        hover: Bool,
        drag: Bool,
        hotkeyPinned: Bool,
        shelfPinned: Bool,
        shelfHasItems: Bool,
        shelfHiddenByUser: Bool = false
    ) -> NotchState {
        let wantsTelemetry = hover || hotkeyPinned
        if drag || shelfPinned || (wantsTelemetry && shelfHasItems && !shelfHiddenByUser) {
            return .activeShelf
        }
        if wantsTelemetry {
            return .hoverTelemetry
        }
        if audio || shelfHasItems {
            return .ambientPulse
        }
        return .dormant
    }

    private mutating func evaluate(now: TimeInterval) -> NotchState {
        audio.update(
            raw: inputs.audioActive, now: now,
            riseDelay: timing.audioRiseDelay, fallDelay: timing.audioFallDelay)
        hover.update(
            raw: inputs.pointerInside, now: now,
            riseDelay: timing.hoverRiseDelay, fallDelay: timing.hoverFallDelay)
        drag.update(
            raw: inputs.dragSessionNearTop || inputs.dragInsideShelf, now: now,
            riseDelay: 0, fallDelay: timing.dragFallDelay)
        state = Self.resolve(
            audio: audio.value,
            hover: hover.value,
            drag: drag.value,
            hotkeyPinned: inputs.hotkeyPinned,
            shelfPinned: inputs.shelfPinned,
            shelfHasItems: inputs.shelfHasItems,
            shelfHiddenByUser: inputs.shelfHiddenByUser
        )
        return state
    }
}

import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Result of feeding one event into a `NotchSession`.
public struct NotchSessionChange: Sendable, Equatable {
    public let previous: NotchState
    public let current: NotchState
    public var didChange: Bool { previous != current }
    /// Expanding (bigger state) vs collapsing - used to pick the spring.
    public var isExpanding: Bool { current > previous }
}

/// The complete, deterministic interaction model of the overlay: raw events
/// in (pointer, drags, audio, hot key, menu toggles, screen changes, time),
/// visual state + mouse pass-through decision out.
///
/// `AppCoordinator` is a thin AppKit adapter around this value type, so the
/// exact logic that runs in the app is exercised by the scenario/fuzz tests
/// on any platform. All times are monotonic seconds (`systemUptime`).
public struct NotchSession: Sendable {
    public private(set) var machine: NotchStateMachine
    public private(set) var inputs = NotchInputs()
    public private(set) var layout: NotchLayout?
    public private(set) var metrics = NotchMetrics(notchSize: NotchGeometry.islandSize, hasHardwareNotch: false)
    public private(set) var panelFrame: CGRect = .zero
    public private(set) var pointer: CGPoint = CGPoint(x: -100_000, y: -100_000)
    public private(set) var isOverlayVisible = true
    /// Floating capsule or attached to the notch. Attached by default here;
    /// the app passes the user's choice.
    public private(set) var islandStyle: IslandStyle = .attached
    /// Global rect of the floating process list (while a ring is hovered).
    /// It extends the hot zone and the mouse-accepting area so the pill stays
    /// open while the user reads the list.
    public private(set) var detailRect: CGRect?
    /// Where the floating island sits (and so which way it opens).
    public private(set) var placement: IslandPlacement = .topCenter
    /// Whether anything can take a drop (a mod with a drop tray is on).
    /// Without one, drags never open the island and the tray never shows.
    public private(set) var acceptsDrops = true
    /// Length of the playing capsule (see `NotchMetrics.activityLength`).
    public private(set) var activityLength: CGFloat = NotchMetrics.floatingActivityWidth
    /// Extra open-island width for mod columns (see `NotchMetrics.modColumnsWidth`).
    public private(set) var modColumnsWidth: CGFloat = 0
    /// The open-island size asked for (the shown one, `metrics.openSize`,
    /// falls back to standard on a screen too small for large). Standard
    /// here; the app passes the user's choice.
    public private(set) var openIslandSize: OpenIslandSize = .standard
    /// An island drag in progress: where it started.
    private var islandMove: IslandMove?
    private struct IslandMove: Sendable {
        let startPointer: CGPoint
        let startAnchor: CGPoint
        let startPlacement: IslandPlacement
    }

    public init(timing: NotchStateMachine.Timing = NotchStateMachine.Timing()) {
        machine = NotchStateMachine(timing: timing)
    }

    public var state: NotchState { machine.state }
    public var nextDeadline: TimeInterval? { isOverlayVisible ? machine.nextDeadline : nil }
    public var isShelfPinned: Bool { inputs.shelfPinned }
    public var isMovingIsland: Bool { islandMove != nil }
    public var isDragInFlight: Bool { inputs.dragSessionNearTop || inputs.dragInsideShelf }

    /// Whether the panel should currently receive mouse events.
    public var acceptsMouse: Bool {
        if islandMove != nil && isOverlayVisible { return true }
        return NotchInteraction.acceptsMouse(
            state: state,
            metrics: metrics,
            layout: layout,
            pointer: pointer,
            dragInFlight: isDragInFlight,
            overlayVisible: isOverlayVisible,
            detailRect: state.isExpanded ? detailRect : nil
        )
    }

    /// Whether a drop at a global point lands on the visible tray.
    public func dropZoneContains(_ point: CGPoint) -> Bool {
        NotchInteraction.dropZoneContains(point, state: state, metrics: metrics, layout: layout)
    }

    // MARK: - Events

    /// New screen geometry (launch, display change, Space change).
    @discardableResult
    public mutating func setLayout(_ newLayout: NotchLayout?, now: TimeInterval) -> NotchSessionChange {
        layout = newLayout
        // New geometry (display change, Space switch) ends any island drag:
        // its start point belongs to the old layout.
        islandMove = nil
        if let newLayout {
            let size = NotchMetrics.openSize(
                openIslandSize, fitting: newLayout, style: islandStyle,
                placement: placement)
            metrics = NotchMetrics(layout: newLayout, style: islandStyle, placement: placement)
                .with(activityLength: activityLength)
                .with(openSize: size)
                .with(
                    modColumnsWidth: NotchMetrics.modColumnsWidth(
                        modColumnsWidth, fitting: newLayout,
                        style: islandStyle, placement: placement,
                        openSize: size))
            panelFrame = metrics.panelFrame(in: newLayout)
        } else {
            panelFrame = .zero
        }
        return refreshPointer(now: now)
    }

    /// Switches between the floating capsule and the attached notch. Sizes,
    /// panel frame and hot zones follow; the state itself is kept.
    @discardableResult
    public mutating func setIslandStyle(_ style: IslandStyle, now: TimeInterval) -> NotchSessionChange {
        guard style != islandStyle else { return NotchSessionChange(previous: state, current: state) }
        islandStyle = style
        if style != .floating { islandMove = nil }
        metrics = NotchMetrics(
            notchSize: metrics.notchSize, hasHardwareNotch: metrics.hasHardwareNotch, style: style,
            placement: placement
        ).with(activityLength: activityLength)
            .with(modColumnsWidth: modColumnsWidth)
            .with(openSize: openIslandSize)
        return setLayout(layout, now: now)
    }

    /// Standard or large open island: the open sizes, panel frame and hot
    /// zones follow; the state is kept.
    @discardableResult
    public mutating func setOpenIslandSize(_ size: OpenIslandSize, now: TimeInterval) -> NotchSessionChange {
        guard size != openIslandSize else { return NotchSessionChange(previous: state, current: state) }
        openIslandSize = size
        metrics = metrics.with(openSize: size)
        return setLayout(layout, now: now)
    }

    /// Moves the floating island (menu preset or restored preference). Kept
    /// while attached and applied when floating again.
    @discardableResult
    public mutating func setPlacement(_ newPlacement: IslandPlacement, now: TimeInterval) -> NotchSessionChange {
        guard newPlacement != placement else { return NotchSessionChange(previous: state, current: state) }
        placement = newPlacement
        metrics = metrics.with(placement: newPlacement)
        return setLayout(layout, now: now)
    }

    /// A wider or narrower playing capsule (lyrics on or off). Hot zones
    /// follow; the panel frame doesn't change (it's sized for the open panel).
    @discardableResult
    public mutating func setActivityLength(_ length: CGFloat, now: TimeInterval) -> NotchSessionChange {
        let clamped = metrics.with(activityLength: length).activityLength
        guard clamped != activityLength else { return NotchSessionChange(previous: state, current: state) }
        activityLength = clamped
        metrics = metrics.with(activityLength: clamped)
        return setLayout(layout, now: now)
    }

    /// Mod columns switched on or off: the open island and the panel frame
    /// grow or shrink by their width.
    @discardableResult
    public mutating func setModColumnsWidth(_ width: CGFloat, now: TimeInterval) -> NotchSessionChange {
        let clamped = metrics.with(modColumnsWidth: width).modColumnsWidth
        guard clamped != modColumnsWidth else { return NotchSessionChange(previous: state, current: state) }
        modColumnsWidth = clamped
        metrics = metrics.with(modColumnsWidth: clamped)
        return setLayout(layout, now: now)
    }

    /// Turns drop handling on or off. Off clears every drag / tray input.
    @discardableResult
    public mutating func setAcceptsDrops(_ accepts: Bool, now: TimeInterval) -> NotchSessionChange {
        guard accepts != acceptsDrops else { return NotchSessionChange(previous: state, current: state) }
        acceptsDrops = accepts
        if !accepts {
            inputs.dragSessionNearTop = false
            inputs.dragInsideShelf = false
            inputs.shelfPinned = false
            inputs.shelfHasItems = false
            inputs.shelfHiddenByUser = false
        }
        return evaluate(now: now)
    }

    // MARK: Moving the island by dragging

    /// Starts a drag of the open floating island (from its top bar). While
    /// it lasts the island stays open and takes the mouse, whatever the
    /// pointer does. Returns false when there's nothing to move (attached,
    /// hidden, no screen).
    @discardableResult
    public mutating func beginIslandMove(at location: CGPoint, now: TimeInterval) -> Bool {
        guard islandStyle == .floating, isOverlayVisible, state.isExpanded, let layout,
            location.x.isFinite, location.y.isFinite
        else { return false }
        islandMove = IslandMove(
            startPointer: location, startAnchor: metrics.anchorPoint(in: layout),
            startPlacement: placement)
        pointer = location
        return true
    }

    /// The pointer moved during an island drag: the content follows it,
    /// re-anchoring (and so re-orienting) by the part of the screen it's in.
    @discardableResult
    public mutating func moveIsland(to location: CGPoint, now: TimeInterval) -> NotchSessionChange {
        guard let move = islandMove, let layout, location.x.isFinite, location.y.isFinite else {
            return NotchSessionChange(previous: state, current: state)
        }
        pointer = location
        let anchor = CGPoint(
            x: move.startAnchor.x + location.x - move.startPointer.x,
            y: move.startAnchor.y + location.y - move.startPointer.y)
        let rect = NotchMetrics.rect(of: metrics.contentSize(for: state), at: anchor, placement: move.startPlacement)
        let next = IslandMover.placement(forContentRect: rect, metrics: metrics, layout: layout)
        if next != placement {
            placement = next
            metrics = metrics.with(placement: next)
            panelFrame = metrics.panelFrame(in: layout)
        }
        return refreshPointer(now: now)
    }

    /// Mouse released: the island stays where it is. Safe to call twice.
    @discardableResult
    public mutating func endIslandMove(now: TimeInterval) -> NotchSessionChange {
        guard islandMove != nil else { return NotchSessionChange(previous: state, current: state) }
        islandMove = nil
        return refreshPointer(now: now, forceEvaluate: true)
    }

    @discardableResult
    public mutating func pointerMoved(to location: CGPoint, now: TimeInterval) -> NotchSessionChange {
        pointer = location
        return refreshPointer(now: now)
    }

    /// Left-button drag. Only real drag-and-drop sessions arm the shelf.
    /// Plain drags (moving a window, selecting text, resizing) never *open*
    /// the pill: while collapsed they only clear hover; while expanded they
    /// are tracked like normal movement so leaving the pill still collapses it.
    @discardableResult
    public mutating func dragMoved(to location: CGPoint, isDragSession: Bool, now: TimeInterval) -> NotchSessionChange {
        pointer = location
        let previous = state
        guard isDragSession && acceptsDrops else {
            if state.isExpanded { return refreshPointer(now: now) }
            if inputs.pointerInside {
                inputs.pointerInside = false
                return evaluate(now: now)
            }
            return NotchSessionChange(previous: previous, current: previous)
        }
        guard isOverlayVisible, let layout else {
            return refreshPointer(now: now)
        }
        let near = NotchInteraction.isDragNearTop(
            location, layout: layout, panelFrame: panelFrame, state: state, metrics: metrics)
        if near != inputs.dragSessionNearTop {
            inputs.dragSessionNearTop = near
        }
        let pointerChange = refreshPointer(now: now, forceEvaluate: true)
        return NotchSessionChange(previous: previous, current: pointerChange.current)
    }

    /// Mouse button released: any drag is over (dropped or cancelled).
    @discardableResult
    public mutating func mouseReleased(now: TimeInterval) -> NotchSessionChange {
        guard inputs.dragSessionNearTop || inputs.dragInsideShelf else {
            return NotchSessionChange(previous: state, current: state)
        }
        inputs.dragSessionNearTop = false
        inputs.dragInsideShelf = false
        return evaluate(now: now)
    }

    /// NSDraggingDestination entered/exited the tray.
    @discardableResult
    public mutating func setDropInside(_ inside: Bool, now: TimeInterval) -> NotchSessionChange {
        let inside = inside && acceptsDrops
        guard inputs.dragInsideShelf != inside else { return NotchSessionChange(previous: state, current: state) }
        inputs.dragInsideShelf = inside
        return evaluate(now: now)
    }

    @discardableResult
    public mutating func setAudioActive(_ active: Bool, now: TimeInterval) -> NotchSessionChange {
        guard inputs.audioActive != active else { return evaluate(now: now) }
        inputs.audioActive = active
        return evaluate(now: now)
    }

    /// Option-N. (The adapter makes the overlay visible first if it was hidden.)
    @discardableResult
    public mutating func toggleHotkeyPin(now: TimeInterval) -> NotchSessionChange {
        inputs.hotkeyPinned.toggle()
        return evaluate(now: now)
    }

    /// Menu "Show Shelf" / pill tray button. Closing an open tray that holds
    /// items hides it until the pill collapses (so hovering then shows the
    /// telemetry view instead of immediately reopening the tray).
    @discardableResult
    public mutating func toggleShelfPinned(now: TimeInterval) -> NotchSessionChange {
        guard acceptsDrops else { return NotchSessionChange(previous: state, current: state) }
        if state == .activeShelf {
            inputs.shelfPinned = false
            inputs.shelfHiddenByUser = true
        } else {
            inputs.shelfPinned = true
            inputs.shelfHiddenByUser = false
        }
        return evaluate(now: now)
    }

    @discardableResult
    public mutating func setShelfHasItems(_ hasItems: Bool, now: TimeInterval) -> NotchSessionChange {
        inputs.shelfHasItems = hasItems && acceptsDrops
        if hasItems { inputs.shelfHiddenByUser = false }
        return evaluate(now: now)
    }

    /// Menu "Show Cove". Hiding resets every transient input (audio and
    /// staged items are facts about the world and are kept).
    @discardableResult
    public mutating func setOverlayVisible(_ visible: Bool, now: TimeInterval) -> NotchSessionChange {
        let previous = state
        guard visible != isOverlayVisible else { return NotchSessionChange(previous: previous, current: previous) }
        isOverlayVisible = visible
        if !visible {
            machine = NotchStateMachine(timing: machine.timing)
            inputs.pointerInside = false
            inputs.hotkeyPinned = false
            inputs.dragSessionNearTop = false
            inputs.dragInsideShelf = false
            inputs.shelfPinned = false
            inputs.shelfHiddenByUser = false
            detailRect = nil
            islandMove = nil
            return NotchSessionChange(previous: previous, current: machine.state)
        }
        return refreshPointer(now: now, forceEvaluate: true)
    }

    /// The process list appeared / moved / disappeared (global rect).
    @discardableResult
    public mutating func setDetailRect(_ rect: CGRect?, now: TimeInterval) -> NotchSessionChange {
        let sanitized = rect.flatMap { $0.isNull || $0.isEmpty || !$0.minX.isFinite || !$0.minY.isFinite ? nil : $0 }
        guard sanitized != detailRect else { return NotchSessionChange(previous: state, current: state) }
        detailRect = sanitized
        return refreshPointer(now: now)
    }

    /// Debounce deadline reached.
    @discardableResult
    public mutating func tick(now: TimeInterval) -> NotchSessionChange {
        evaluate(now: now)
    }

    // MARK: - Private

    /// Pointer inside the hot zone of `candidate` (plus the detail list while
    /// expanded).
    private func isPointerInside(for candidate: NotchState) -> Bool {
        guard let layout else { return false }
        // Mid-drag the island follows the pointer a beat behind; it's held.
        if islandMove != nil { return true }
        if NotchInteraction.hotZone(for: candidate, metrics: metrics, layout: layout).contains(pointer) {
            return true
        }
        if candidate.isExpanded, let detailRect {
            return detailRect.insetBy(
                dx: -NotchInteraction.expandedHotZoneMargin,
                dy: -NotchInteraction.expandedHotZoneMargin
            ).contains(pointer)
        }
        return false
    }

    private mutating func refreshPointer(now: TimeInterval, forceEvaluate: Bool = false) -> NotchSessionChange {
        guard isOverlayVisible else { return NotchSessionChange(previous: state, current: state) }
        let inside = isPointerInside(for: state)
        if inside != inputs.pointerInside || forceEvaluate {
            inputs.pointerInside = inside
            return evaluate(now: now)
        }
        return NotchSessionChange(previous: state, current: state)
    }

    private mutating func evaluate(now: TimeInterval) -> NotchSessionChange {
        let previous = state
        guard isOverlayVisible else { return NotchSessionChange(previous: previous, current: previous) }
        var next = machine.update(inputs, now: now)
        if next != previous, layout != nil {
            // The hot zone depends on the state: re-check the pointer once
            // against the new zone so the inputs stay consistent.
            if !next.isExpanded { detailRect = nil }
            let inside = isPointerInside(for: next)
            if inside != inputs.pointerInside {
                inputs.pointerInside = inside
                next = machine.update(inputs, now: now)
            }
        }
        if next != previous && !next.isExpanded {
            inputs.shelfHiddenByUser = false
        }
        return NotchSessionChange(previous: previous, current: next)
    }
}

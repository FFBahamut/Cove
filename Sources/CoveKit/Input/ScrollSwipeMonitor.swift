import AppKit
import CoveCore

/// One scroll event, reduced to what `SwipeRecognizer` needs.
struct ScrollSample {
    /// Horizontal finger travel (positive = fingers moved right), corrected
    /// for the natural-scrolling preference.
    let fingerDeltaX: Double
    /// Vertical finger / wheel travel (positive = up), natural-scrolling corrected.
    let fingerDeltaUp: Double
    let deltaY: Double
    let phase: SwipeRecognizer.Phase
    let precise: Bool
}

/// Scroll-wheel observation for swipe-to-skip and scroll-for-volume.
///
/// Local monitor: scroll events delivered to our own panel. Global monitor:
/// the same events when the panel lets them pass through. Exactly one of
/// the two sees any given event, so nothing is counted twice. Installed
/// only while the pill is expanded - a global scroll monitor would
/// otherwise wake Cove for every scroll in every app.
@MainActor
final class ScrollSwipeMonitor {
    var onScroll: ((ScrollSample) -> Void)?

    private let cleanup = MainActorCleanupBag()
    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let globalToken = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { @Sendable [weak self] event in
            let mainThreadEvent = UncheckedSendable(event)
            MainActor.assumeIsolated { self?.handle(mainThreadEvent.value) }
        }
        let localToken = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { @Sendable [weak self] event in
            let mainThreadEvent = UncheckedSendable(event)
            MainActor.assumeIsolated { self?.handle(mainThreadEvent.value) }
            return event
        }
        let tokens = UncheckedSendable([globalToken, localToken].compactMap { $0 })
        cleanup.add {
            for token in tokens.value {
                NSEvent.removeMonitor(token)
            }
        }
    }

    func stop() {
        cleanup.drain()
        isRunning = false
    }

    private func handle(_ event: NSEvent) {
        let dx = Double(event.scrollingDeltaX)
        let dy = Double(event.scrollingDeltaY)
        let phase: SwipeRecognizer.Phase
        if !event.momentumPhase.isEmpty {
            phase = .momentum
        } else if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            phase = .began
        } else if event.phase.contains(.ended) {
            phase = .ended
        } else if event.phase.contains(.cancelled) {
            phase = .cancelled
        } else if event.phase.contains(.changed) || event.phase.contains(.stationary) {
            phase = .changed
        } else {
            phase = .legacy
        }
        onScroll?(
            ScrollSample(
                fingerDeltaX: event.isDirectionInvertedFromDevice ? dx : -dx,
                fingerDeltaUp: event.isDirectionInvertedFromDevice ? -dy : dy,
                deltaY: dy,
                phase: phase,
                precise: event.hasPreciseScrollingDeltas
            ))
    }
}

import Foundation

/// A main-run-loop `Timer` wrapper that is safe to own from `@MainActor`
/// classes under Swift 6:
/// * The handler is a `@MainActor` closure, invoked via
///   `MainActor.assumeIsolated` (valid because the timer is scheduled on the
///   main run loop, so it always fires on the main thread).
/// * Scheduled in `.common` modes so it keeps firing during menu tracking and
///   drag sessions.
/// * Invalidates itself in `deinit`, so owners never need to touch the timer
///   from their own non-isolated `deinit`.
public final class MainRunLoopTimer: @unchecked Sendable {
    /// Only mutated on the main actor.
    private var timer: Timer?

    public init() {}

    @MainActor
    public var isScheduled: Bool { timer != nil }

    /// (Re)schedules the timer. Any previous schedule is cancelled.
    @MainActor
    public func schedule(
        interval: TimeInterval,
        repeats: Bool = true,
        tolerance: TimeInterval? = nil,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        invalidate()
        let clamped = max(interval, 0.001)
        let newTimer = Timer(timeInterval: clamped, repeats: repeats) { [weak self] _ in
            MainActor.assumeIsolated {
                if !repeats { self?.timer = nil }
                action()
            }
        }
        newTimer.tolerance = tolerance ?? clamped * 0.1
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    @MainActor
    public func invalidate() {
        timer?.invalidate()
        timer = nil
    }

    deinit {
        // Owners are main-actor objects, so the last release happens on the
        // main thread - the thread the timer was scheduled on.
        timer?.invalidate()
    }
}

import Foundation

/// Teardown actions (event monitors, hot keys...) that run exactly once, on
/// the main actor - on `drain()` or when the bag is deallocated.
///
/// Needed because a `@MainActor` class's `deinit` is nonisolated in Swift 6
/// and can't touch its non-Sendable monitor tokens. If the bag dies off the
/// main thread, the actions are re-dispatched to the main queue.
public final class MainActorCleanupBag: @unchecked Sendable {
    /// Only mutated on the main actor (`add`/`drain` are `@MainActor`).
    private var actions: [@MainActor @Sendable () -> Void] = []

    public init() {}

    @MainActor
    public func add(_ action: @escaping @MainActor @Sendable () -> Void) {
        actions.append(action)
    }

    /// Runs all registered actions in reverse registration order (LIFO).
    @MainActor
    public func drain() {
        let pending = actions
        actions.removeAll()
        for action in pending.reversed() {
            action()
        }
    }

    @MainActor
    public var isEmpty: Bool { actions.isEmpty }

    deinit {
        let pending = actions
        guard !pending.isEmpty else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for action in pending.reversed() { action() }
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for action in pending.reversed() { action() }
                }
            }
        }
    }
}

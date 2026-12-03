import AppKit
import CoveCore

/// Watches the pointer and drags with global + local NSEvent monitors (mouse
/// monitors don't need Accessibility permission).
///
/// A real drag-and-drop is told apart from a window move or text selection by
/// the drag pasteboard's `changeCount` changing after mouse-down.
@MainActor
final class InteractionMonitor {
    /// Pointer moved (global AppKit coordinates).
    var onPointerMoved: ((CGPoint) -> Void)?
    /// Left-button drag (global location, true if a drag-and-drop session).
    var onDrag: ((CGPoint, Bool) -> Void)?
    /// Left button released (any drag is over).
    var onMouseUp: ((CGPoint) -> Void)?

    private let cleanup = MainActorCleanupBag()
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var dragChangeCountAtMouseDown = 0
    private(set) var isRunning = false

    private static let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]

    func start() {
        guard !isRunning else { return }
        isRunning = true
        dragChangeCountAtMouseDown = dragPasteboard.changeCount

        // Monitor handlers are invoked on the main thread. The closures are
        // explicitly @Sendable (no inferred isolation -> no runtime executor
        // assertion) and hop into the main actor with assumeIsolated.
        let globalToken = NSEvent.addGlobalMonitorForEvents(matching: Self.mask) { @Sendable [weak self] event in
            let mainThreadEvent = UncheckedSendable(event)
            MainActor.assumeIsolated {
                self?.handle(mainThreadEvent.value)
            }
        }
        let localToken = NSEvent.addLocalMonitorForEvents(matching: Self.mask) { @Sendable [weak self] event in
            let mainThreadEvent = UncheckedSendable(event)
            MainActor.assumeIsolated {
                self?.handle(mainThreadEvent.value)
            }
            return event
        }

        // Tokens are opaque `Any` objects only ever used on the main thread.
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
        let location = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            dragChangeCountAtMouseDown = dragPasteboard.changeCount
            onPointerMoved?(location)
        case .leftMouseDragged:
            // `onDrag` alone: the session tracks the pointer during drags and
            // does not treat plain drags (window moves, text
            // selection) as hover. Also reporting them as pointer movement
            // would re-arm hover and pop the pill open mid window-drag.
            let isDragSession = dragPasteboard.changeCount != dragChangeCountAtMouseDown
            onDrag?(location, isDragSession)
        case .leftMouseUp:
            onMouseUp?(location)
            onPointerMoved?(location)
        default:
            onPointerMoved?(location)
        }
    }
}

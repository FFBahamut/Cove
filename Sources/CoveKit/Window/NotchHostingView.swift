import AppKit
import CoveCore
import SwiftUI

/// Receives system drag-and-drop on behalf of the overlay (NSDraggingDestination).
@MainActor
protocol NotchDropTarget: AnyObject {
    /// Whether a drop at this global point would land on the drop tray.
    func dropZoneContains(globalPoint: CGPoint) -> Bool
    func dropSessionEntered()
    func dropSessionExited()
    /// Returns true if at least one item was staged.
    func performDrop(from pasteboard: NSPasteboard) -> Bool
}

/// `NSHostingView` subclass that
/// * accepts the first mouse click even though the panel never becomes key
///   (so buttons/drag handles work on the first click without focus theft);
/// * implements `NSDraggingDestination` for files, URLs and text - only over
///   the visible drop tray, everything else is rejected.
final class NotchHostingView: NSHostingView<NotchRootView> {
    weak var dropTarget: NotchDropTarget?
    private var isDropSessionInside = false

    static let acceptedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string]

    required init(rootView: NotchRootView) {
        super.init(rootView: rootView)
        registerForDraggedTypes(Self.acceptedTypes)
    }

    @available(*, unavailable, message: "NotchHostingView is created programmatically")
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        evaluateDrag(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        evaluateDrag(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        setInside(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        setInside(false)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        evaluateDrag(sender) != []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { setInside(false) }
        guard isAcceptable(sender) else { return false }
        return dropTarget?.performDrop(from: sender.draggingPasteboard) ?? false
    }

    // MARK: Private

    private func evaluateDrag(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let acceptable = isAcceptable(sender)
        setInside(acceptable)
        return acceptable ? .copy : []
    }

    private func isAcceptable(_ sender: any NSDraggingInfo) -> Bool {
        // Ignore drags that originate from our own shelf (drag-out).
        guard sender.draggingSource == nil, let window, let dropTarget else { return false }
        let global = NotchGeometry.globalPoint(fromWindowPoint: sender.draggingLocation, windowFrame: window.frame)
        return dropTarget.dropZoneContains(globalPoint: global)
    }

    private func setInside(_ inside: Bool) {
        guard inside != isDropSessionInside else { return }
        isDropSessionInside = inside
        if inside {
            dropTarget?.dropSessionEntered()
        } else {
            dropTarget?.dropSessionExited()
        }
    }
}

import AppKit
import CoveCore
import CoveKit
import CoveModShelfCore
import SwiftUI
import UniformTypeIdentifiers

/// "Drag All" handle: an AppKit `NSDraggingSource` that starts a single
/// multi-item drag session with every staged item, so all files/links can be
/// dropped into Mail, Finder, a browser or an IDE on any Space at once.
/// (SwiftUI's `.onDrag` only supports one `NSItemProvider` per gesture.)
struct DragAllHandle: NSViewRepresentable {
    let items: [ShelfItem]
    let images: [ShelfItem.ID: NSImage]

    func makeNSView(context: Context) -> DragAllSourceView {
        let view = DragAllSourceView()
        view.update(items: items, images: images)
        return view
    }

    func updateNSView(_ nsView: DragAllSourceView, context: Context) {
        nsView.update(items: items, images: images)
    }
}

final class DragAllSourceView: NSView, NSDraggingSource {
    private var items: [ShelfItem] = []
    private var images: [ShelfItem.ID: NSImage] = [:]
    private var mouseDownEvent: NSEvent?
    private var isHighlighted = false {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 76, height: 30) }
    override var isFlipped: Bool { true }

    func update(items: [ShelfItem], images: [ShelfItem.ID: NSImage]) {
        self.items = items
        self.images = images
        toolTip = items.isEmpty ? nil : "Drag all \(items.count) item(s) out"
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        isHighlighted = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        isHighlighted = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent, !items.isEmpty else { return }
        let dx = event.locationInWindow.x - start.locationInWindow.x
        let dy = event.locationInWindow.y - start.locationInWindow.y
        guard dx * dx + dy * dy >= 9 else { return }  // 3 pt drag threshold
        mouseDownEvent = nil

        let origin = convert(start.locationInWindow, from: nil)
        let draggingItems: [NSDraggingItem] = items.enumerated().map { index, item in
            let draggingItem = NSDraggingItem(pasteboardWriter: ShelfController.pasteboardWriter(for: item))
            let image = images[item.id] ?? NSWorkspace.shared.icon(for: .data)
            let offset = CGFloat(min(index, 6)) * 4
            let frame = NSRect(x: origin.x - 22 + offset, y: origin.y - 22 + offset, width: 44, height: 44)
            draggingItem.setDraggingFrame(frame, contents: image)
            return draggingItem
        }
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        // Copy semantics: the shelf hands out references; Finder copies files.
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isHighlighted = false
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor.white.withAlphaComponent(isHighlighted ? 0.28 : 0.14).setFill()
        background.fill()

        let enabled = !items.isEmpty
        let tint = NSColor.white.withAlphaComponent(enabled ? 0.95 : 0.4)
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        let symbolSize = NSSize(width: 14, height: 14)
        if let symbol = NSImage(
            systemSymbolName: "square.and.arrow.up.on.square", accessibilityDescription: "Drag all")?
            .withSymbolConfiguration(symbolConfig)
        {
            symbol.draw(
                in: NSRect(
                    x: 8, y: (bounds.height - symbolSize.height) / 2, width: symbolSize.width, height: symbolSize.height
                ))
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: tint,
        ]
        let title = NSAttributedString(string: "Drag All", attributes: attributes)
        let titleSize = title.size()
        title.draw(at: NSPoint(x: 27, y: (bounds.height - titleSize.height) / 2))
    }
}

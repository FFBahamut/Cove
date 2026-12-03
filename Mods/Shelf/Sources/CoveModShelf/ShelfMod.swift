import AppKit
import CoveCore
import CoveKit
import CoveModShelfCore
import Observation
import SwiftUI

/// Shelf: drop files or text on the island to keep them close, drag them
/// out again (one at a time or all at once), AirDrop them. Pinned items
/// come back after a restart.
@MainActor
public final class ShelfMod: CoveMod {
    public let info = ModInfo(
        id: "shelf",
        name: "Shelf",
        summary: "Drop files or text on the island to keep them handy, then drag them out where you need them.",
        symbol: "tray.full",
        permissions: [.files]
    )

    let shelf = ShelfController()
    private weak var host: (any ModHost)?
    private var restored = false

    public init() {}

    public func start(host: any ModHost) {
        self.host = host
        shelf.onItemsChanged = { [weak self] hasItems in
            self?.host?.setHasStagedContent(hasItems)
        }
        if !restored {
            restored = true
            shelf.restorePins()
        }
        host.setHasStagedContent(shelf.hasItems)
    }

    public func stop() {
        shelf.onItemsChanged = nil
        shelf.isDropTargeted = false
        host?.setHasStagedContent(false)
        host = nil
    }

    // MARK: Slots

    public func capsuleBadge(_ context: ModContext) -> AnyView? {
        guard shelf.hasItems else { return nil }
        return AnyView(ShelfCountBadge(count: shelf.items.count, accent: context.accent))
    }

    public func headerButton(_ context: ModContext) -> AnyView? {
        AnyView(
            ShelfToggleButton(
                count: shelf.items.count, isOpen: context.state == .activeShelf,
                accent: context.accent
            ) { [weak self] in
                self?.host?.toggleTray()
            })
    }

    public func tray(_ context: ModContext) -> AnyView? {
        guard context.state == .activeShelf else { return nil }
        return AnyView(ShelfTrayView(shelf: shelf, size: context.metrics.traySize))
    }

    public func menuItems() -> [ModMenuItem] {
        [
            ModMenuItem("Show Shelf", checked: host?.isTrayOpen ?? false) { [weak self] in
                self?.host?.toggleTray()
            }
        ]
    }

    // MARK: Drops

    public var acceptsDrops: Bool { true }

    public func dropTargetChanged(_ isInside: Bool) {
        shelf.isDropTargeted = isInside
    }

    public func performDrop(from pasteboard: NSPasteboard) -> Bool {
        shelf.accept(pasteboard: pasteboard)
    }

    public func islandStateChanged(_ state: NotchState, previous: NotchState) {
        if state == .activeShelf && previous != .activeShelf {
            shelf.pruneMissingFiles()
        }
        if !state.isExpanded {
            shelf.isDropTargeted = false
        }
    }
}

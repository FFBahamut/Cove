import AppKit
import CoveCore
import CoveKit
import CoveModShelfCore
import Observation
import UniformTypeIdentifiers

/// Main-actor façade over the pure `DropShelfStore`: pasteboard parsing,
/// thumbnails, drag-out item providers, and change notifications.
///
/// Zero-copy: dropped files are kept as `URL` references extracted from the
/// drag pasteboard's `NSPasteboardItem`s (the items themselves are invalidated
/// by AppKit when the next drag begins, so the URL/string they carry is what
/// is retained). No file data is read or written; no temp files are created.
@MainActor
@Observable
final class ShelfController {
    private(set) var store: DropShelfStore
    private(set) var thumbnails: [ShelfItem.ID: NSImage] = [:]
    /// True while a drag session hovers over the tray (drives the dashed
    /// border highlight).
    var isDropTargeted = false

    @ObservationIgnored var onItemsChanged: ((Bool) -> Void)?
    private let thumbnailProvider = ThumbnailProvider()

    static let thumbnailSize = CGSize(width: 44, height: 44)

    /// Where pinned items are kept between launches (files as URLs, text
    /// as text; see `ShelfPinCodec`).
    static let pinsDefaultsKey = "Cove.shelfPins"

    init(capacity: Int = DropShelfStore.defaultCapacity) {
        store = DropShelfStore(capacity: capacity)
    }

    /// Puts last session's pinned items back (missing files are skipped).
    func restorePins() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.pinsDefaultsKey) ?? []
        let payloads = ShelfPinCodec.decode(saved).filter { payload in
            guard case .file(let url) = payload else { return true }
            return FileManager.default.fileExists(atPath: url.path)
        }
        guard store.restorePinned(payloads) > 0 else { return }
        for item in store.items where thumbnails[item.id] == nil {
            loadThumbnail(for: item)
        }
        onItemsChanged?(hasItems)
    }

    private func savePins() {
        UserDefaults.standard.set(ShelfPinCodec.encode(store.pinnedItems), forKey: Self.pinsDefaultsKey)
    }

    /// Pinned items stay through Clear and come back after a relaunch.
    func togglePin(_ id: ShelfItem.ID) {
        guard let item = store.items.first(where: { $0.id == id }),
            store.setPinned(!item.isPinned, id: id)
        else { return }
        savePins()
    }

    var hasPinnedItems: Bool { store.items.contains(where: \.isPinned) }

    /// Clear: everything but the pinned items.
    func clearUnpinned() {
        let removed = store.removeUnpinned()
        guard !removed.isEmpty else { return }
        for item in removed { thumbnails[item.id] = nil }
        onItemsChanged?(hasItems)
    }

    var items: [ShelfItem] { store.items }
    var hasItems: Bool { !store.isEmpty }

    // MARK: - Mutations

    /// Stages everything readable from `pasteboard`. Returns true if at least
    /// one new item was added.
    @discardableResult
    func accept(pasteboard: NSPasteboard) -> Bool {
        add(Self.payloads(from: pasteboard))
    }

    @discardableResult
    func add(_ payloads: [ShelfItem.Payload]) -> Bool {
        guard !payloads.isEmpty else { return false }
        let wasEmpty = store.isEmpty
        let result = store.add(payloads)
        for item in result.added {
            loadThumbnail(for: item)
        }
        if wasEmpty != store.isEmpty || !result.added.isEmpty {
            onItemsChanged?(hasItems)
        }
        return !result.added.isEmpty
    }

    func remove(_ id: ShelfItem.ID) {
        guard let removed = store.remove(id: id) else { return }
        thumbnails[id] = nil
        if removed.isPinned { savePins() }
        onItemsChanged?(hasItems)
    }

    func removeAll() {
        guard !store.isEmpty else { return }
        let hadPins = hasPinnedItems
        store.removeAll()
        thumbnails.removeAll()
        if hadPins { savePins() }
        onItemsChanged?(false)
    }

    /// Drops file items whose targets were deleted or moved.
    func pruneMissingFiles() {
        let removed = store.pruneMissingFiles()
        guard !removed.isEmpty else { return }
        for item in removed { thumbnails[item.id] = nil }
        if removed.contains(where: \.isPinned) { savePins() }
        onItemsChanged?(hasItems)
    }

    // MARK: - Sharing

    /// What AirDrop / Share gets for an item (file URL, web link, or text).
    private func shareable(_ item: ShelfItem) -> Any {
        switch item.payload {
        case .file(let url): return url
        case .link(let url): return url
        case .text(let text): return text
        }
    }

    func canAirDrop(_ items: [ShelfItem]) -> Bool {
        guard !items.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return false }
        return service.canPerform(withItems: items.map(shareable))
    }

    /// Opens the AirDrop sheet with `items` (Cove comes to the front so the
    /// sheet can show).
    func airDrop(_ items: [ShelfItem]) {
        guard let service = NSSharingService(named: .sendViaAirDrop) else { return }
        let payload = items.map(shareable)
        guard service.canPerform(withItems: payload) else { return }
        NSApp.activate()
        service.perform(withItems: payload)
    }

    /// Copies the item: files as file references plus their path as text
    /// (so pasting works in Finder and in a terminal), links and text as is.
    func copy(_ item: ShelfItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        switch item.payload {
        case .file(let url):
            pasteboard.writeObjects([url as NSURL])
            pasteboard.setString(url.path, forType: .string)
        case .link(let url):
            pasteboard.writeObjects([url as NSURL])
            pasteboard.setString(url.absoluteString, forType: .string)
        case .text(let text):
            pasteboard.setString(text, forType: .string)
        }
    }

    func copyPath(_ item: ShelfItem) {
        guard let url = item.fileURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    func revealInFinder(_ item: ShelfItem) {
        guard let url = item.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func open(_ item: ShelfItem) {
        switch item.payload {
        case .file(let url), .link(let url): NSWorkspace.shared.open(url)
        case .text: copy(item)
        }
    }

    // MARK: - Presentation

    func image(for item: ShelfItem) -> NSImage {
        thumbnails[item.id] ?? thumbnailProvider.placeholder(for: item)
    }

    /// Item provider for SwiftUI `.onDrag` (drag-out to any app / Space).
    func itemProvider(for item: ShelfItem) -> NSItemProvider {
        switch item.payload {
        case .file(let url):
            let provider = NSItemProvider(object: url as NSURL)
            provider.suggestedName = url.lastPathComponent
            return provider
        case .link(let url):
            return NSItemProvider(object: url as NSURL)
        case .text(let text):
            return NSItemProvider(object: text as NSString)
        }
    }

    /// Pasteboard writers for the multi-item AppKit drag source.
    static func pasteboardWriter(for item: ShelfItem) -> any NSPasteboardWriting {
        switch item.payload {
        case .file(let url), .link(let url):
            return url as NSURL
        case .text(let text):
            return text as NSString
        }
    }

    // MARK: - Pasteboard parsing

    /// Extracts file URLs, web URLs or text from a (drag) pasteboard.
    static func payloads(from pasteboard: NSPasteboard) -> [ShelfItem.Payload] {
        let urlOptions: [NSPasteboard.ReadingOptionKey: Any] = [:]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: urlOptions) as? [URL],
            !urls.isEmpty
        {
            return urls.map { $0.isFileURL ? .file($0) : .link($0) }
        }
        if let strings = pasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String],
            !strings.isEmpty
        {
            return strings.compactMap { string in
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                if let url = URL(string: trimmed),
                    let scheme = url.scheme?.lowercased(),
                    ["http", "https"].contains(scheme),
                    url.host != nil
                {
                    return .link(url)
                }
                return .text(string)
            }
        }
        return []
    }

    // MARK: - Private

    private func loadThumbnail(for item: ShelfItem) {
        guard item.fileURL != nil else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let id = item.id
        thumbnailProvider.requestThumbnail(for: item, size: Self.thumbnailSize, scale: scale) { [weak self] image in
            guard let self, self.store.items.contains(where: { $0.id == id }) else { return }
            self.thumbnails[id] = image
        }
    }
}

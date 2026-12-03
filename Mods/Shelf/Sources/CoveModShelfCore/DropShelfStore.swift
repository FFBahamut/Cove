import Foundation

/// One staged item. Holds only a lightweight reference (file URL / web URL)
/// or a short text snippet in memory - the shelf never copies file contents
/// and never writes anything to disk.
public struct ShelfItem: Identifiable, Hashable, Sendable {
    public enum Payload: Hashable, Sendable {
        /// A file or folder on disk (referenced, not copied).
        case file(URL)
        /// A web (or other non-file) URL.
        case link(URL)
        /// A plain-text snippet.
        case text(String)
    }

    public let id: UUID
    public let payload: Payload
    public let addedAt: Date
    /// Pinned items survive "Clear" and relaunches.
    public var isPinned: Bool

    public init(id: UUID = UUID(), payload: Payload, addedAt: Date = Date(), isPinned: Bool = false) {
        self.id = id
        self.payload = payload
        self.addedAt = addedAt
        self.isPinned = isPinned
    }

    /// File URL for `.file` payloads.
    public var fileURL: URL? {
        if case .file(let url) = payload { return url }
        return nil
    }

    /// Short label for the UI.
    public var displayName: String {
        switch payload {
        case .file(let url):
            let name = url.lastPathComponent
            return name.isEmpty ? url.path : name
        case .link(let url):
            return url.host ?? url.absoluteString
        case .text(let text):
            let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
            let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
            return trimmed.count > 40 ? String(trimmed.prefix(39)) + "…" : trimmed
        }
    }

    /// Identity used for duplicate detection.
    public var deduplicationKey: String {
        ShelfItem.deduplicationKey(for: payload)
    }

    public static func deduplicationKey(for payload: Payload) -> String {
        switch payload {
        case .file(let url):
            return "file:" + url.standardizedFileURL.path
        case .link(let url):
            return "link:" + url.absoluteString
        case .text(let text):
            return "text:" + text
        }
    }
}

/// Pure value-type model of the drop shelf (no AppKit), so every rule is unit
/// testable: duplicate rejection, capacity limit, removal, pruning of files
/// that were deleted/moved since they were staged.
public struct DropShelfStore: Sendable, Equatable {
    public static let defaultCapacity = 24
    /// Text snippets longer than this are truncated to keep memory bounded.
    public static let maximumTextLength = 100_000

    public struct AddResult: Sendable, Equatable {
        public var added: [ShelfItem] = []
        public var duplicates: Int = 0
        public var rejectedForCapacity: Int = 0
        public var invalid: Int = 0

        public init() {}

        public var addedCount: Int { added.count }
    }

    public let capacity: Int
    public private(set) var items: [ShelfItem] = []

    public init(capacity: Int = DropShelfStore.defaultCapacity) {
        self.capacity = max(capacity, 1)
    }

    public var count: Int { items.count }
    public var isEmpty: Bool { items.isEmpty }
    public var isFull: Bool { items.count >= capacity }

    public func contains(_ payload: ShelfItem.Payload) -> Bool {
        let key = ShelfItem.deduplicationKey(for: normalized(payload) ?? payload)
        return items.contains { $0.deduplicationKey == key }
    }

    /// Adds payloads in order. Duplicates (already staged, or repeated within
    /// the same drop) are skipped; items beyond `capacity` are rejected - the
    /// shelf never silently evicts something the user staged.
    @discardableResult
    public mutating func add(_ payloads: [ShelfItem.Payload], now: Date = Date()) -> AddResult {
        var result = AddResult()
        var keys = Set(items.map(\.deduplicationKey))
        for raw in payloads {
            guard let payload = normalized(raw) else {
                result.invalid += 1
                continue
            }
            let key = ShelfItem.deduplicationKey(for: payload)
            if keys.contains(key) {
                result.duplicates += 1
                continue
            }
            guard items.count < capacity else {
                result.rejectedForCapacity += 1
                continue
            }
            let item = ShelfItem(payload: payload, addedAt: now)
            items.append(item)
            keys.insert(key)
            result.added.append(item)
        }
        return result
    }

    @discardableResult
    public mutating func remove(id: ShelfItem.ID) -> ShelfItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index)
    }

    public mutating func removeAll() {
        items.removeAll()
    }

    /// "Clear": removes everything except pinned items. Returns what went.
    @discardableResult
    public mutating func removeUnpinned() -> [ShelfItem] {
        let removed = items.filter { !$0.isPinned }
        items.removeAll { !$0.isPinned }
        return removed
    }

    /// Pins or unpins an item. Pinned items sit at the front in the order
    /// they were pinned. Returns false for an unknown id.
    @discardableResult
    public mutating func setPinned(_ pinned: Bool, id: ShelfItem.ID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        guard items[index].isPinned != pinned else { return true }
        var item = items.remove(at: index)
        item.isPinned = pinned
        // Pinned: last of the pinned group. Unpinned: first of the rest.
        let pinnedCount = items.filter(\.isPinned).count
        items.insert(item, at: pinnedCount)
        return true
    }

    public var pinnedItems: [ShelfItem] { items.filter(\.isPinned) }

    /// Adds previously saved pinned payloads (at launch), pinned.
    @discardableResult
    public mutating func restorePinned(_ payloads: [ShelfItem.Payload], now: Date = Date()) -> Int {
        let result = add(payloads, now: now)
        for item in result.added { setPinned(true, id: item.id) }
        return result.added.count
    }

    /// Removes file items whose target no longer exists. Returns the pruned
    /// items. `fileExists` is injectable for tests.
    @discardableResult
    public mutating func pruneMissingFiles(
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> [ShelfItem] {
        var removed: [ShelfItem] = []
        items.removeAll { item in
            guard let url = item.fileURL else { return false }
            if fileExists(url) { return false }
            removed.append(item)
            return true
        }
        return removed
    }

    /// Validates and canonicalizes a payload; nil means "reject".
    private func normalized(_ payload: ShelfItem.Payload) -> ShelfItem.Payload? {
        switch payload {
        case .file(let url):
            guard url.isFileURL, !url.path.isEmpty else { return nil }
            return .file(url.standardizedFileURL)
        case .link(let url):
            guard !url.isFileURL, url.scheme != nil, !url.absoluteString.isEmpty else { return nil }
            return .link(url)
        case .text(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if text.count > Self.maximumTextLength {
                return .text(String(text.prefix(Self.maximumTextLength)))
            }
            return .text(text)
        }
    }
}

/// Saves pinned shelf items as plain strings ("file:/path", "link:https://…",
/// "text:…") for UserDefaults. Unreadable entries are skipped on load.
public enum ShelfPinCodec {
    public static func encode(_ items: [ShelfItem]) -> [String] {
        items.map { item in
            switch item.payload {
            case .file(let url): return "file:" + url.path
            case .link(let url): return "link:" + url.absoluteString
            case .text(let text): return "text:" + text
            }
        }
    }

    public static func decode(_ strings: [String]) -> [ShelfItem.Payload] {
        strings.compactMap { entry in
            guard let colon = entry.firstIndex(of: ":") else { return nil }
            let kind = entry[..<colon]
            let value = String(entry[entry.index(after: colon)...])
            guard !value.isEmpty else { return nil }
            switch kind {
            case "file":
                guard value.hasPrefix("/") else { return nil }
                return .file(URL(fileURLWithPath: value))
            case "link":
                guard let url = URL(string: value), url.scheme != nil, !url.isFileURL else { return nil }
                return .link(url)
            case "text":
                return .text(value)
            default:
                return nil
            }
        }
    }
}

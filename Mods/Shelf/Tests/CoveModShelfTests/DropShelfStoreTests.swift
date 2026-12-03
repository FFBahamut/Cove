import Foundation
import Testing

@testable import CoveCore
@testable import CoveModShelfCore

// Tests for the shelf store: adding, duplicates, invalid payloads and removal.
extension ShelfSuite {
    final class DropShelfStoreTests {
        private let scratchDirectory: URL

        init() throws {
            scratchDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("CoveTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: scratchDirectory)
        }

        private func makeFile(_ name: String, contents: String = "hello") throws -> URL {
            let url = scratchDirectory.appendingPathComponent(name)
            try Data(contents.utf8).write(to: url)
            return url
        }

        private func fileURL(_ path: String) -> URL {
            URL(fileURLWithPath: path)
        }

        // MARK: - Adding & duplicates

        @Test func testAddsFilesLinksAndText() {
            var store = DropShelfStore()
            let result = store.add([
                .file(fileURL("/Users/me/Documents/Report.pdf")),
                .link(URL(string: "https://example.com/design")!),
                .text("Meeting notes"),
            ])
            XCTAssertEqual(result.addedCount, 3)
            XCTAssertEqual(store.count, 3)
            XCTAssertEqual(store.items.map(\.displayName), ["Report.pdf", "example.com", "Meeting notes"])
            XCTAssertFalse(store.isEmpty)
        }

        @Test func testRejectsDuplicatesAcrossAndWithinDrops() {
            var store = DropShelfStore()
            store.add([.file(fileURL("/tmp/a/Design.png"))])
            let result = store.add([
                .file(fileURL("/tmp/a/../a/Design.png")),  // same file, non-standard path
                .file(fileURL("/tmp/a/Other.png")),
                .file(fileURL("/tmp/a/Other.png")),  // repeated within the drop
                .text("x"), .text("x"),
            ])
            XCTAssertEqual(result.addedCount, 2)
            XCTAssertEqual(result.duplicates, 3)
            XCTAssertEqual(store.count, 3)
            XCTAssertTrue(store.contains(.file(fileURL("/tmp/a/./Design.png"))))
        }

        @Test func testFileAndLinkWithSamePathAreDistinct() {
            var store = DropShelfStore()
            let result = store.add([
                .file(fileURL("/srv/index.html")),
                .link(URL(string: "https://srv/index.html")!),
            ])
            XCTAssertEqual(result.addedCount, 2)
        }

        @Test func testRejectsInvalidPayloads() {
            var store = DropShelfStore()
            let result = store.add([
                .text("   \n\t "),
                .link(fileURL("/etc/hosts")),  // file URL is not a link
                .link(URL(string: "relative/path")!),  // no scheme
            ])
            XCTAssertEqual(result.invalid, 3)
            XCTAssertTrue(store.isEmpty)
        }

        @Test func testLongTextIsTruncated() {
            var store = DropShelfStore()
            let huge = String(repeating: "a", count: DropShelfStore.maximumTextLength + 500)
            store.add([.text(huge)])
            guard case .text(let stored) = store.items.first?.payload else {
                return XCTFail("expected text payload")
            }
            XCTAssertEqual(stored.count, DropShelfStore.maximumTextLength)
            XCTAssertLessThanOrEqual(store.items[0].displayName.count, 40)
        }

        // MARK: - Removal

        @Test func testRemoveSingleItemAndClearAll() {
            var store = DropShelfStore()
            store.add([.text("one"), .text("two"), .text("three")])
            let middle = store.items[1]
            XCTAssertEqual(store.remove(id: middle.id), middle)
            XCTAssertEqual(store.items.map(\.displayName), ["one", "three"])
            XCTAssertNil(store.remove(id: middle.id), "removing twice is a no-op")
            XCTAssertNil(store.remove(id: UUID()))
            // A removed item can be staged again.
            XCTAssertEqual(store.add([.text("two")]).addedCount, 1)
            store.removeAll()
            XCTAssertTrue(store.isEmpty)
            XCTAssertEqual(store.count, 0)
        }

        // MARK: - Capacity

        @Test func testMaximumCapacityRejectsWithoutEvicting() {
            var store = DropShelfStore(capacity: 3)
            let first = store.add((1...5).map { .text("item \($0)") })
            XCTAssertEqual(first.addedCount, 3)
            XCTAssertEqual(first.rejectedForCapacity, 2)
            XCTAssertTrue(store.isFull)
            XCTAssertEqual(store.items.map(\.displayName), ["item 1", "item 2", "item 3"], "never evicts staged items")

            let duplicateWhenFull = store.add([.text("item 1")])
            XCTAssertEqual(duplicateWhenFull.duplicates, 1, "duplicates are reported as duplicates even when full")
            XCTAssertEqual(duplicateWhenFull.rejectedForCapacity, 0)

            store.remove(id: store.items[0].id)
            XCTAssertFalse(store.isFull)
            XCTAssertEqual(store.add([.text("item 4")]).addedCount, 1)
        }

        @Test func testDefaultCapacityAndMinimum() {
            XCTAssertEqual(DropShelfStore().capacity, DropShelfStore.defaultCapacity)
            XCTAssertEqual(DropShelfStore(capacity: 0).capacity, 1)
            var store = DropShelfStore()
            let result = store.add((0..<100).map { .text("t\($0)") })
            XCTAssertEqual(result.addedCount, DropShelfStore.defaultCapacity)
            XCTAssertEqual(store.count, DropShelfStore.defaultCapacity)
        }

        // MARK: - Pruning

        @Test func testPruneRemovesMissingFilesOnly() throws {
            let kept = try makeFile("Report.pdf")
            let doomed = try makeFile("Design.png")
            var store = DropShelfStore()
            store.add([.file(kept), .file(doomed), .text("note"), .link(URL(string: "https://apple.com")!)])
            try FileManager.default.removeItem(at: doomed)

            let removed = store.pruneMissingFiles()
            XCTAssertEqual(removed.map(\.displayName), ["Design.png"])
            XCTAssertEqual(store.items.map(\.displayName), ["Report.pdf", "note", "apple.com"])
            XCTAssertTrue(store.pruneMissingFiles().isEmpty, "idempotent")
        }

        @Test func testPruneWithInjectedExistenceCheck() {
            var store = DropShelfStore()
            store.add([.file(fileURL("/a/1")), .file(fileURL("/a/2")), .file(fileURL("/a/3"))])
            let removed = store.pruneMissingFiles { $0.lastPathComponent != "2" }
            XCTAssertEqual(removed.count, 1)
            XCTAssertEqual(store.items.compactMap(\.fileURL).map(\.lastPathComponent), ["1", "3"])
        }

        // MARK: - Zero disk copies

        @Test func testStagingNeverCreatesFilesOrCopies() throws {
            let source = try makeFile("Big.bin", contents: String(repeating: "z", count: 64 * 1024))
            let tempRoot = FileManager.default.temporaryDirectory
            let tempBefore = Set(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path))
            let scratchBefore = Set(try FileManager.default.contentsOfDirectory(atPath: scratchDirectory.path))

            var store = DropShelfStore()
            store.add([.file(source), .text("snippet"), .link(URL(string: "https://example.org")!)])
            _ = store.pruneMissingFiles()
            store.remove(id: store.items[1].id)
            store.removeAll()

            let tempAfter = Set(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path))
            let scratchAfter = Set(try FileManager.default.contentsOfDirectory(atPath: scratchDirectory.path))
            XCTAssertEqual(scratchAfter, scratchBefore, "no files may be created next to the source")
            let created = tempAfter.subtracting(tempBefore).filter { !$0.hasPrefix("CoveTests-") }
            // Other processes may write to $TMPDIR concurrently; anything Cove
            // would create carries its name.
            XCTAssertTrue(
                created.filter { $0.localizedCaseInsensitiveContains("cove") }.isEmpty,
                "unexpected temp files: \(created)")
            // The original file is untouched (referenced, never moved/copied).
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        }

        @Test func testItemsReferenceOriginalURL() throws {
            let source = try makeFile("Report.pdf")
            var store = DropShelfStore()
            store.add([.file(source)])
            XCTAssertEqual(store.items.first?.fileURL, source.standardizedFileURL)
        }

        @Test func testItemsAreValueTypesSafeToShare() {
            var a = DropShelfStore()
            a.add([.text("x")])
            let b = a
            a.removeAll()
            XCTAssertEqual(b.count, 1, "copy-on-write value semantics")
            XCTAssertNotEqual(a, b)
        }
    }
}

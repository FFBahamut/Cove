import Foundation
import Testing

@testable import CoveCore
@testable import CoveModShelfCore

/// Many items at once, duplicates, missing files, files deleted while the
/// shelf is looking at them, and drags cancelled halfway. Uses real files in
/// a scratch folder that's removed afterwards.
extension ShelfSuite {
    final class ShelfStressTests {
        private let scratch: URL

        init() throws {
            scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("CoveShelfStress-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: scratch)
        }

        private func makeFiles(_ count: Int, prefix: String = "file") throws -> [URL] {
            try (0..<count).map { index in
                let url = scratch.appendingPathComponent("\(prefix)-\(index).txt")
                try Data("item \(index)".utf8).write(to: url)
                return url
            }
        }

        /// Invariants that must hold after anything.
        private func check(_ store: DropShelfStore, _ context: String) {
            let keys = store.items.map(\.deduplicationKey)
            XCTAssertEqual(Set(keys).count, keys.count, "\(context): duplicate items")
            XCTAssertLessThanOrEqual(store.count, store.capacity, "\(context): over capacity")
            let firstUnpinned = store.items.firstIndex { !$0.isPinned } ?? store.items.count
            XCTAssertTrue(
                store.items[firstUnpinned...].allSatisfy { !$0.isPinned }, "\(context): pinned item after unpinned")
        }

        @Test func testAThousandFilesAtOnce() throws {
            let files = try makeFiles(1000)
            var shelf = DropShelfStore()
            let first = shelf.add(files.map { .file($0) })
            XCTAssertEqual(first.addedCount, DropShelfStore.defaultCapacity)
            XCTAssertEqual(first.rejectedForCapacity, 1000 - DropShelfStore.defaultCapacity)
            XCTAssertEqual(first.duplicates, 0)
            check(shelf, "default capacity")

            var big = DropShelfStore(capacity: 1000)
            XCTAssertEqual(big.add(files.map { .file($0) }).addedCount, 1000)
            let again = big.add(files.map { .file($0) })
            XCTAssertEqual(again.addedCount, 0)
            XCTAssertEqual(again.duplicates, 1000)
            check(big, "1000")
            // Removing them all one by one, in a scrambled order.
            var random = ShelfRandom(seed: shelfStressSeed(7))
            for item in big.items.shuffled(using: &random) {
                XCTAssertNotNil(big.remove(id: item.id))
            }
            XCTAssertTrue(big.isEmpty)
            XCTAssertNil(big.remove(id: UUID()), "removing twice")
        }

        @Test func testDuplicatesInOneDropUnderDifferentSpellings() throws {
            let file = try makeFiles(1, prefix: "dup")[0]
            let folder = file.deletingLastPathComponent()
            let spellings: [ShelfItem.Payload] = [
                .file(file),
                .file(URL(fileURLWithPath: folder.path + "/./" + file.lastPathComponent)),
                .file(URL(fileURLWithPath: folder.path + "/x/../" + file.lastPathComponent)),
                .file(file),
            ]
            var shelf = DropShelfStore()
            let result = shelf.add(spellings)
            XCTAssertEqual(result.addedCount, 1)
            XCTAssertEqual(result.duplicates, 3)
            check(shelf, "spellings")
        }

        @Test func testMissingAndInvalidFiles() throws {
            var shelf = DropShelfStore(capacity: 100)
            let ghosts = (0..<20).map { ShelfItem.Payload.file(scratch.appendingPathComponent("never-\($0).txt")) }
            let junk: [ShelfItem.Payload] = [
                .text("   \n"), .link(URL(fileURLWithPath: "/tmp/x")), .file(URL(string: "https://example.com")!),
            ]
            let result = shelf.add(ghosts + junk)
            XCTAssertEqual(result.addedCount, 20, "a dropped path is referenced, not checked")
            XCTAssertEqual(result.invalid, 3)
            XCTAssertEqual(shelf.pruneMissingFiles().count, 20)
            XCTAssertTrue(shelf.isEmpty)
        }

        /// Files deleted on disk while the shelf keeps pruning (what happens
        /// when a file disappears while its thumbnail is still loading): the
        /// final prune leaves exactly the files that still exist.
        @Test func testFilesDeletedWhileTheShelfIsLooking() async throws {
            let files = try makeFiles(300, prefix: "vanish")
            var shelf = DropShelfStore(capacity: 300)
            shelf.add(files.map { .file($0) })
            let doomed = Array(files.enumerated().filter { $0.offset % 3 == 0 }.map(\.element))
            let deleter = Task.detached {
                for url in doomed { try? FileManager.default.removeItem(at: url) }
            }
            var rounds = 0
            while rounds < 200 {
                shelf.pruneMissingFiles()
                check(shelf, "mid-deletion")
                rounds += 1
                await Task.yield()
            }
            await deleter.value
            shelf.pruneMissingFiles()
            let left = Set(shelf.items.compactMap { $0.fileURL?.standardizedFileURL.path })
            let expected = Set(
                files.filter { FileManager.default.fileExists(atPath: $0.path) }.map { $0.standardizedFileURL.path })
            XCTAssertEqual(left, expected)
            XCTAssertEqual(left.count, 200)
        }

        @Test func testRandomAddRemovePinTwoHundredRounds() throws {
            let files = try makeFiles(60, prefix: "mix")
            var random = ShelfRandom(seed: shelfStressSeed(42))
            var shelf = DropShelfStore()
            for round in 0..<200 {
                switch Int.random(in: 0..<6, using: &random) {
                case 0, 1:
                    let batch = (0..<Int.random(in: 1...30, using: &random)).map { _ in
                        ShelfItem.Payload.file(files.randomElement(using: &random)!)
                    }
                    shelf.add(batch)
                case 2:
                    if let item = shelf.items.randomElement(using: &random) { shelf.remove(id: item.id) }
                case 3:
                    if let item = shelf.items.randomElement(using: &random) {
                        shelf.setPinned(!item.isPinned, id: item.id)
                    }
                case 4:
                    shelf.removeUnpinned()
                    XCTAssertTrue(shelf.items.allSatisfy(\.isPinned))
                default:
                    shelf.add([.text("note \(round % 7)"), .link(URL(string: "https://example.com/\(round % 5)")!)])
                }
                check(shelf, "round \(round)")
            }
            // Pins survive a "relaunch" through the codec.
            let saved = ShelfPinCodec.encode(shelf.pinnedItems)
            var relaunched = DropShelfStore()
            XCTAssertEqual(relaunched.restorePinned(ShelfPinCodec.decode(saved)), shelf.pinnedItems.count)
            XCTAssertEqual(relaunched.items.map(\.deduplicationKey), shelf.pinnedItems.map(\.deduplicationKey))
        }

        @Test func testPinCodecWithAwkwardEntries() {
            let awkward: [ShelfItem.Payload] = [
                .file(URL(fileURLWithPath: "/tmp/with space/and:colon/ünïcødé.txt")),
                .text("two\nlines: with a colon"),
                .link(URL(string: "https://example.com/a?b=c:d")!),
            ]
            var shelf = DropShelfStore()
            shelf.add(awkward)
            let decoded = ShelfPinCodec.decode(
                ShelfPinCodec.encode(shelf.items) + ["", ":", "file:", "file:relative", "bogus:x", "link:not a url"])
            XCTAssertEqual(decoded.count, 3, "corrupt entries skipped, good ones kept")
            var again = DropShelfStore()
            XCTAssertEqual(again.add(decoded).addedCount, 3)
        }

        /// A drag that opens the shelf and is then cancelled (dropped
        /// elsewhere, or Escape) must let the island close again.
        @Test func testDragCancelledHalfway() {
            let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
            let screen = ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
                safeAreaTopInset: 32,
                auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 662, height: 32),
                auxiliaryTopRightArea: CGRect(x: 850, y: 950, width: 662, height: 32)
            )
            // Escape keeps the button down; the drag still ends with a
            // mouse-up, wherever the pointer is by then.
            for cancel in ["release elsewhere", "escape over the island", "leave and wait"] {
                var session = NotchSession()
                var now: TimeInterval = 1_000
                session.setLayout(NotchGeometry.layout(for: screen), now: now)
                guard let layout = session.layout else {
                    XCTFail("no layout")
                    return
                }
                let notch = CGPoint(x: layout.notchRect.midX, y: layout.notchRect.midY)
                let far = CGPoint(x: 200, y: 300)
                func advance(_ seconds: TimeInterval) {
                    let target = now + seconds
                    var guardCount = 0
                    while let deadline = session.nextDeadline, deadline <= target, guardCount < 1_000 {
                        guardCount += 1
                        now = max(now, deadline)
                        session.tick(now: now)
                    }
                    XCTAssertLessThan(guardCount, 1_000, "timer storm")
                    now = target
                }
                session.dragMoved(to: notch, isDragSession: true, now: now)
                advance(1)
                XCTAssertEqual(session.state, .activeShelf, "\(cancel): the drag should open the shelf")
                switch cancel {
                case "release elsewhere":
                    session.dragMoved(to: far, isDragSession: true, now: now)
                    session.mouseReleased(now: now)
                case "escape over the island":
                    session.dragMoved(to: notch, isDragSession: true, now: now)
                    session.mouseReleased(now: now)
                    session.pointerMoved(to: far, now: now)
                default:
                    // Dragged away and held there: the shelf closes before
                    // the button comes up.
                    session.dragMoved(to: far, isDragSession: true, now: now)
                    advance(5)
                    XCTAssertEqual(session.state, .dormant, "\(cancel): still open while held far away")
                    session.mouseReleased(now: now)
                }
                advance(5)
                XCTAssertEqual(session.state, .dormant, "\(cancel): stuck open")
                XCTAssertFalse(session.isDragInFlight, "\(cancel): drag still in flight")
                XCTAssertNil(session.nextDeadline, "\(cancel): timer left pending")
            }
        }
    }
}

/// SplitMix64, so a failure reproduces.
struct ShelfRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

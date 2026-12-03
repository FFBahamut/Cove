import CoveCore
import Foundation
import Testing

@testable import CoveModShelfCore

// Tests for pinned shelf items surviving Clear and a relaunch.
extension ShelfSuite {
    struct ShelfTests {
        @Test func testPinnedShelfItemsSurviveClearAndRoundTrip() {
            var store = DropShelfStore()
            let a = URL(fileURLWithPath: "/tmp/a.txt")
            store.add([.file(a), .link(URL(string: "https://apple.com")!), .text("note: hello")])
            let link = store.items[1].id
            let text = store.items[2].id
            XCTAssertTrue(store.setPinned(true, id: text))
            XCTAssertTrue(store.setPinned(true, id: link))
            XCTAssertEqual(store.items.map(\.id).prefix(2), [text, link], "pinned first, in pin order")
            XCTAssertFalse(store.setPinned(true, id: UUID()))
            let removed = store.removeUnpinned()
            XCTAssertEqual(removed.map(\.fileURL), [a])
            XCTAssertEqual(store.count, 2)
            let saved = ShelfPinCodec.encode(store.pinnedItems)
            XCTAssertEqual(saved, ["text:note: hello", "link:https://apple.com"])
            var fresh = DropShelfStore()
            XCTAssertEqual(
                fresh.restorePinned(ShelfPinCodec.decode(saved + ["file:relative", "bogus", "link:", "file:/tmp/b"])), 3
            )
            XCTAssertEqual(fresh.pinnedItems.count, 3)
            XCTAssertEqual(fresh.pinnedItems.last?.fileURL?.path, "/tmp/b")
            XCTAssertTrue(fresh.setPinned(false, id: fresh.items[0].id))
            XCTAssertEqual(fresh.pinnedItems.count, 2)
            XCTAssertEqual(fresh.items[2].isPinned, false, "unpinned goes after the pinned group")
        }

        // MARK: Displays
    }
}

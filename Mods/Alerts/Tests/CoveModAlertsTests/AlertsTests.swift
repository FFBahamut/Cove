import CoveCore
import Foundation
import Testing

@testable import CoveModAlertsCore

// Tests for the Alerts mod: media-key decoding.
extension AlertsSuite {
    struct AlertsTests {
        @Test func testMediaKeyDecoding() {
            func data1(_ code: Int, down: Bool, repeating: Bool = false) -> Int {
                (code << 16) | ((down ? 0x0A : 0x0B) << 8) | (repeating ? 1 : 0)
            }
            XCTAssertEqual(MediaKeyPress(subtype: 8, data1: data1(0, down: true))?.key, .volumeUp)
            XCTAssertEqual(MediaKeyPress(subtype: 8, data1: data1(1, down: true))?.key, .volumeDown)
            XCTAssertEqual(MediaKeyPress(subtype: 8, data1: data1(7, down: true))?.key, .mute)
            XCTAssertEqual(MediaKeyPress(subtype: 8, data1: data1(2, down: true))?.key, .brightnessUp)
            XCTAssertEqual(MediaKeyPress(subtype: 8, data1: data1(3, down: false))?.isDown, false)
            XCTAssertEqual(MediaKeyPress(subtype: 8, data1: data1(0, down: true, repeating: true))?.isRepeat, true)
            XCTAssertNil(MediaKeyPress(subtype: 8, data1: data1(16, down: true)), "play/pause is left alone")
            XCTAssertNil(MediaKeyPress(subtype: 7, data1: data1(0, down: true)))
            XCTAssertEqual(MediaKeyPress.level(after: 0.5, up: true, fine: false), 0.5625, accuracy: 1e-6)
            XCTAssertEqual(MediaKeyPress.level(after: 0.51, up: false, fine: false), 0.4375, accuracy: 1e-6)
            XCTAssertEqual(MediaKeyPress.level(after: 1, up: true, fine: false), 1)
            XCTAssertEqual(MediaKeyPress.level(after: 0, up: false, fine: true), 0)
            XCTAssertEqual(MediaKeyPress.level(after: .nan, up: true, fine: true), 1.0 / 64, accuracy: 1e-6)
        }

        // MARK: Shelf pins
    }
}

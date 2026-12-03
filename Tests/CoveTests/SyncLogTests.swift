import Foundation
import Testing

@testable import CoveCore

#if canImport(CoveKit)
    @testable import CoveKit
#endif

// Tests for the hidden COVE_SYNC_LOG CSV writer: zero work when unset and safe output when set.
extension CoveSuite {
    struct SyncLogTests {
        @Test func testNoFileOpenedWhenEnvironmentVariableIsUnsetOrBlank() {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("cove-synclog-unset-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }

            XCTAssertNil(SyncLog.open(environment: [:]))
            XCTAssertNil(SyncLog.open(environment: [SyncLog.envKey: ""]))
            XCTAssertNil(SyncLog.open(environment: [SyncLog.envKey: "   \n  "]))
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        }

        @Test func testWritesHeaderAndExpectedAnonymousColumnsWhenSet() throws {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("cove-synclog-\(UUID().uuidString)")
            let logURL = folder.appendingPathComponent("sync.csv")
            defer { try? FileManager.default.removeItem(at: folder) }

            let logger = try XCTUnwrap(SyncLog.open(environment: [SyncLog.envKey: logURL.path]))
            logger.write(
                time: 100.125, position: 42.3456, rate: 1.0, source: .app,
                lineIndex: 5, duration: 215.5, event: .trackChange)
            logger.write(
                time: 100.175, position: 42.3956, rate: 1.5, source: .system,
                lineIndex: nil, duration: nil, event: .none)
            logger.write(
                time: 105.0, position: 80.0, rate: 1.0, source: .app,
                lineIndex: 12, duration: 215.5, event: .seek)
            logger.write(
                time: 110.0, position: 85.0, rate: 1.0, source: .app,
                lineIndex: 13, duration: 215.5, event: .pause)
            logger.write(
                time: 115.0, position: 85.0, rate: 1.0, source: .app,
                lineIndex: 13, duration: 215.5, event: .resume)
            logger.write(
                time: 200.0, position: 85.0, rate: 1.0, source: .system,
                lineIndex: 13, duration: 215.5, event: .wake)
            logger.close()

            let contents = try String(contentsOf: logURL, encoding: .utf8)
            let rows = contents.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            XCTAssertEqual(rows.count, 7)
            XCTAssertEqual(rows[0] + "\n", SyncLog.header)
            XCTAssertEqual(rows[1], "100.125000,42.3456,1.000,app,5,215.500,track change")
            XCTAssertEqual(rows[2], "100.175000,42.3956,1.500,system,-1,,none")
            XCTAssertEqual(rows[3], "105.000000,80.0000,1.000,app,12,215.500,seek")
            XCTAssertEqual(rows[4], "110.000000,85.0000,1.000,app,13,215.500,pause")
            XCTAssertEqual(rows[5], "115.000000,85.0000,1.000,app,13,215.500,resume")
            XCTAssertEqual(rows[6], "200.000000,85.0000,1.000,system,13,215.500,wake")
        }

        @Test func testSanitizesNonFiniteNumbersAndHandlesClosedStateSafely() throws {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("cove-synclog-nan-\(UUID().uuidString)")
            let logURL = folder.appendingPathComponent("sync.csv")
            defer { try? FileManager.default.removeItem(at: folder) }

            let logger = try XCTUnwrap(SyncLog.open(environment: [SyncLog.envKey: logURL.path]))
            logger.write(
                time: .nan, position: -5, rate: .infinity, source: .browser,
                lineIndex: 0, duration: .nan, event: .none)
            logger.close()
            logger.write(time: 1, position: 1, rate: 1, source: .app, lineIndex: 1, duration: 10, event: .none)

            let rows = try String(contentsOf: logURL, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
            XCTAssertEqual(rows.count, 2)
            XCTAssertEqual(rows[1], "0.000000,0.0000,1.000,browser,0,,none")
        }

        #if canImport(CoveKit)
            @MainActor @Test func testRecorderIsNilWhenEnvironmentVariableIsUnset() {
                if ProcessInfo.processInfo.environment[SyncLog.envKey] == nil {
                    XCTAssertNil(SyncLogRecorder.openIfEnabled())
                }
            }
        #endif
    }
}

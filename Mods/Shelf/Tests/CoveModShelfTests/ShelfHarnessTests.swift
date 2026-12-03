import Foundation
import Testing

@testable import CoveCore
@testable import CoveModShelfCore

/// The shelf's part of the version-to-version comparison (see
/// Tests/CoveTests/ComparisonHarness.swift): a seeded 2 000-operation run on
/// the real store, and the 1 000-item prune benchmark. Results go to
/// `$COVE_HARNESS_OUT` when it's set.
/// `COVE_STRESS_SEED` mixed into a stress test's usual seed (same rule as
/// `Harness.stressSeed` in CoveTests); unset, the usual seed.
func shelfStressSeed(_ usual: UInt64) -> UInt64 {
    guard let raw = ProcessInfo.processInfo.environment["COVE_STRESS_SEED"], let extra = UInt64(raw) else {
        return usual
    }
    return usual ^ (extra &* 0x9E37_79B9_7F4A_7C15)
}

extension ShelfSuite {
    struct ShelfHarnessTests {
        private static let environment = ProcessInfo.processInfo.environment

        private static func write(_ name: String, _ text: String) {
            guard let path = environment["COVE_HARNESS_OUT"], !path.isEmpty else { return }
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        private static var seeds: [UInt64] {
            let parsed = (environment["COVE_SEEDS"] ?? "").split(separator: ",").compactMap { part -> UInt64? in
                let text = part.trimmingCharacters(in: .whitespaces)
                return text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
            }
            return parsed.isEmpty ? [1, 2, 3] : parsed
        }

        static func trace(seed: UInt64, operations: Int = 2_000) -> [String] {
            var random = ShelfRandom(seed: seed)
            var store = DropShelfStore()
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            let files = (0..<40).map { URL(fileURLWithPath: "/cove-differential/shelf-\($0).txt") }
            var existing = Set(files.map(\.path))
            var trace = ["seed \(seed)"]

            func describe() -> String {
                store.items.map { ($0.isPinned ? "*" : "") + $0.deduplicationKey }.joined(separator: ",")
            }

            for index in 0..<operations {
                let label: String
                switch Int.random(in: 0..<10, using: &random) {
                case 0, 1, 2:
                    let batch = (0..<Int.random(in: 1...6, using: &random)).map { _ -> ShelfItem.Payload in
                        switch Int.random(in: 0..<8, using: &random) {
                        case 0: return .text("note \(Int.random(in: 0..<5, using: &random))")
                        case 1:
                            return .link(URL(string: "https://example.com/\(Int.random(in: 0..<5, using: &random))")!)
                        case 2: return .text("   ")
                        default: return .file(files.randomElement(using: &random)!)
                        }
                    }
                    let result = store.add(batch, now: now)
                    label =
                        "add \(batch.count) +\(result.added.count) dup\(result.duplicates) full\(result.rejectedForCapacity) bad\(result.invalid)"
                case 3:
                    if let item = store.items.randomElement(using: &random) {
                        label = "remove \(store.remove(id: item.id) != nil)"
                    } else {
                        label = "remove none"
                    }
                case 4:
                    if let item = store.items.randomElement(using: &random) {
                        label = "pin \(store.setPinned(!item.isPinned, id: item.id))"
                    } else {
                        label = "pin none"
                    }
                case 5:
                    label = "removeUnpinned -\(store.removeUnpinned().count)"
                case 6:
                    for file in files where Int.random(in: 0..<6, using: &random) == 0 { existing.remove(file.path) }
                    if Int.random(in: 0..<3, using: &random) == 0 { existing = Set(files.map(\.path)) }
                    let gone = existing
                    label = "prune -\(store.pruneMissingFiles { gone.contains($0.path) }.count)"
                case 7:
                    // Quit and relaunch: only pinned items come back.
                    let saved = ShelfPinCodec.encode(store.pinnedItems)
                    var relaunched = DropShelfStore()
                    let restored = relaunched.restorePinned(ShelfPinCodec.decode(saved), now: now)
                    store = relaunched
                    label = "relaunch \(restored)"
                case 8:
                    store.removeAll()
                    label = "removeAll"
                default:
                    label = "contains \(store.contains(.file(files.randomElement(using: &random)!)))"
                }
                trace.append("\(index) \(label) | \(store.count) \(describe())")
            }
            trace.append("final | \(store.count) \(describe())")
            return trace
        }

        @Test func testShelfDifferentialScenario() {
            for seed in Self.seeds {
                let first = Self.trace(seed: seed)
                XCTAssertEqual(first, Self.trace(seed: seed), "seed \(seed): same seed, different run")
                Self.write("trace-shelf-\(seed).txt", first.joined(separator: "\n") + "\n")
            }
        }

        /// The real store pruning 1 000 items (half of them deleted on disk),
        /// `COVE_BENCH_REPS` times.
        @Test func testPruneBenchmark() throws {
            let reps = max(Int(Self.environment["COVE_BENCH_REPS"].flatMap(Double.init) ?? 1), 1)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
                "CoveShelfBench-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let files = try (0..<1_000).map { index -> URL in
                let url = folder.appendingPathComponent("f\(index).txt")
                try Data("x".utf8).write(to: url)
                return url
            }
            for (offset, url) in files.enumerated() where offset % 2 == 0 {
                try FileManager.default.removeItem(at: url)
            }
            var samples: [UInt64] = []
            for _ in 0..<reps {
                var store = DropShelfStore(capacity: 1_000)
                _ = store.add(files.map { .file($0) })
                let start = DispatchTime.now().uptimeNanoseconds
                let removed = store.pruneMissingFiles()
                samples.append(DispatchTime.now().uptimeNanoseconds - start)
                XCTAssertEqual(removed.count, 500)
            }
            Self.write("bench-shelf.txt", "shelfPrune1000 " + samples.map(String.init).joined(separator: " ") + "\n")
        }
    }
}

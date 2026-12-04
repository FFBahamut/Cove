import CCove
import Dispatch
import Foundation
import Testing

@testable import CoveCore
@testable import CoveModMonitorCore

// Tests for per-process CPU and memory: display names, deltas and helper grouping.
extension MonitorSuite {
    struct ProcessUsageTests {
        private let second: UInt64 = 1_000_000_000

        private func snap(_ pid: Int32, _ name: String, cpuMs: UInt64, mem: UInt64, bundle: String? = nil)
            -> ProcessSnapshot
        {
            ProcessSnapshot(
                pid: pid, name: name, bundlePath: bundle, cpuTimeNanoseconds: cpuMs * 1_000_000, memoryBytes: mem)
        }

        // MARK: - Naming / grouping

        @Test func testDisplayNameUsesOutermostAppBundle() {
            let chrome =
                "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/131/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
            let result = ProcessUsageMath.displayName(forExecutablePath: chrome, fallback: "Google Chrome He")
            XCTAssertEqual(result.name, "Google Chrome")
            XCTAssertEqual(result.bundlePath, "/Applications/Google Chrome.app")

            let finder = ProcessUsageMath.displayName(
                forExecutablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", fallback: "")
            XCTAssertEqual(finder.name, "Finder")
            XCTAssertEqual(finder.bundlePath, "/System/Library/CoreServices/Finder.app")
        }

        @Test func testDisplayNameForPlainExecutablesAndFallbacks() {
            let ws = ProcessUsageMath.displayName(
                forExecutablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer",
                fallback: "x")
            XCTAssertEqual(ws.name, "WindowServer")
            XCTAssertNil(ws.bundlePath)
            XCTAssertEqual(
                ProcessUsageMath.displayName(forExecutablePath: "", fallback: " kernel_task ").name, "kernel_task")
            XCTAssertEqual(ProcessUsageMath.displayName(forExecutablePath: "", fallback: "").name, "Unknown")
            XCTAssertEqual(ProcessUsageMath.displayName(forExecutablePath: "/", fallback: "launchd").name, "launchd")
            // ".app" alone is not a bundle name.
            XCTAssertEqual(ProcessUsageMath.displayName(forExecutablePath: "/tmp/.app/tool", fallback: "").name, "tool")
        }

        // MARK: - Ranking

        @Test func testFirstPassHasMemoryButNoCPUBaseline() {
            let current = ProcessSampleSet(
                processes: [snap(1, "A", cpuMs: 500, mem: 300), snap(2, "B", cpuMs: 9_000, mem: 900)],
                timestampNanoseconds: 10 * second)
            let report = ProcessUsageMath.rank(previous: nil, current: current)
            XCTAssertFalse(report.hasCPUBaseline)
            XCTAssertTrue(report.topCPU.isEmpty, "no delta → no CPU ranking (avoids bogus since-boot numbers)")
            XCTAssertEqual(report.topMemory.map(\.name), ["B", "A"])
            XCTAssertEqual(report.processCount, 2)
        }

        @Test func testCPUPercentFromDeltas() {
            let previous = ProcessSampleSet(
                processes: [snap(1, "A", cpuMs: 1_000, mem: 1), snap(2, "B", cpuMs: 1_000, mem: 1)],
                timestampNanoseconds: 10 * second)
            // 2 s wall; A used 500 ms (25 %), B used 3 000 ms (150 %, multi-core).
            let current = ProcessSampleSet(
                processes: [snap(1, "A", cpuMs: 1_500, mem: 1), snap(2, "B", cpuMs: 4_000, mem: 1)],
                timestampNanoseconds: 12 * second)
            let report = ProcessUsageMath.rank(previous: previous, current: current)
            XCTAssertTrue(report.hasCPUBaseline)
            XCTAssertEqual(report.topCPU.map(\.name), ["B", "A"])
            XCTAssertEqual(report.topCPU[0].cpuPercent, 150, accuracy: 1e-9)
            XCTAssertEqual(report.topCPU[1].cpuPercent, 25, accuracy: 1e-9)
        }

        @Test func testHelpersAreGroupedAndSummed() {
            let previous = ProcessSampleSet(
                processes: [
                    snap(10, "Google Chrome", cpuMs: 0, mem: 0),
                    snap(11, "Google Chrome", cpuMs: 0, mem: 0),
                    snap(12, "Google Chrome", cpuMs: 0, mem: 0),
                    snap(20, "Safari", cpuMs: 0, mem: 0),
                ], timestampNanoseconds: 0 + 1)
            let current = ProcessSampleSet(
                processes: [
                    snap(10, "Google Chrome", cpuMs: 100, mem: 400_000_000, bundle: "/Applications/Google Chrome.app"),
                    snap(11, "Google Chrome", cpuMs: 200, mem: 300_000_000),
                    snap(12, "Google Chrome", cpuMs: 300, mem: 200_000_000),
                    snap(20, "Safari", cpuMs: 50, mem: 950_000_000),
                ], timestampNanoseconds: second + 1)
            let report = ProcessUsageMath.rank(previous: previous, current: current)
            let chrome = report.topCPU.first { $0.name == "Google Chrome" }
            XCTAssertEqual(chrome?.cpuPercent ?? 0, 60, accuracy: 1e-9)
            XCTAssertEqual(chrome?.processCount, 3)
            XCTAssertEqual(chrome?.bundlePath, "/Applications/Google Chrome.app")
            XCTAssertEqual(report.topMemory.map(\.name), ["Safari", "Google Chrome"])
            XCTAssertEqual(report.topMemory[1].memoryBytes, 900_000_000)
        }

        @Test func testNewReusedAndBackwardsPidsCountAsZero() {
            let previous = ProcessSampleSet(
                processes: [snap(1, "Old", cpuMs: 5_000, mem: 1), snap(2, "Steady", cpuMs: 100, mem: 1)],
                timestampNanoseconds: second)
            let current = ProcessSampleSet(
                processes: [
                    snap(1, "Reused", cpuMs: 9_000, mem: 1),  // pid reused by another program
                    snap(2, "Steady", cpuMs: 50, mem: 1),  // counter went backwards
                    snap(3, "Brand New", cpuMs: 7_000, mem: 1),  // appeared this interval
                ], timestampNanoseconds: 2 * second)
            let report = ProcessUsageMath.rank(previous: previous, current: current)
            XCTAssertTrue(report.topCPU.isEmpty, "no spikes from reused/new/backwards pids: \(report.topCPU)")
        }

        @Test func testIdleProcessesAreFilteredAndLimitApplied() {
            var previous: [ProcessSnapshot] = []
            var current: [ProcessSnapshot] = []
            for i in 0..<50 {
                previous.append(snap(Int32(i + 1), "p\(i)", cpuMs: 0, mem: UInt64(i)))
                current.append(snap(Int32(i + 1), "p\(i)", cpuMs: UInt64(i < 3 ? 0 : i * 10), mem: UInt64(i)))
            }
            let report = ProcessUsageMath.rank(
                previous: ProcessSampleSet(processes: previous, timestampNanoseconds: 1),
                current: ProcessSampleSet(processes: current, timestampNanoseconds: second + 1),
                limit: 5)
            XCTAssertEqual(report.topCPU.count, 5)
            XCTAssertEqual(report.topCPU.map(\.name), ["p49", "p48", "p47", "p46", "p45"])
            XCTAssertEqual(report.topMemory.count, 5)
            XCTAssertEqual(report.topMemory.first?.name, "p49")
            XCTAssertTrue(
                ProcessUsageMath.rank(
                    previous: nil, current: ProcessSampleSet(processes: current, timestampNanoseconds: 0), limit: -3
                ).topMemory.isEmpty)
        }

        @Test func testDeterministicTieBreaking() {
            let processes = ["zeta", "alpha", "mid"].enumerated().map {
                snap(Int32($0.offset + 1), $0.element, cpuMs: 0, mem: 100)
            }
            let report = ProcessUsageMath.rank(
                previous: nil, current: ProcessSampleSet(processes: processes, timestampNanoseconds: 1))
            XCTAssertEqual(report.topMemory.map(\.name), ["alpha", "mid", "zeta"])
        }

        @Test func testNonMonotonicTimestampsAndMemoryOverflowAreSafe() {
            let a = ProcessSampleSet(
                processes: [snap(1, "A", cpuMs: 0, mem: .max), snap(2, "A", cpuMs: 0, mem: .max)],
                timestampNanoseconds: 5 * second)
            let b = ProcessSampleSet(
                processes: [snap(1, "A", cpuMs: 10, mem: .max), snap(2, "A", cpuMs: 10, mem: .max)],
                timestampNanoseconds: 4 * second)
            let report = ProcessUsageMath.rank(previous: a, current: b)
            XCTAssertFalse(report.hasCPUBaseline, "clock went backwards → treated as no baseline")
            XCTAssertEqual(report.topMemory.first?.memoryBytes, .max, "saturates instead of trapping")
        }

        @Test func testCPUPercentGuards() {
            XCTAssertEqual(ProcessUsageMath.cpuPercent(cpuDeltaNanoseconds: 5, wallDeltaNanoseconds: 0), 0)
            XCTAssertEqual(ProcessUsageMath.cpuPercent(cpuDeltaNanoseconds: 0, wallDeltaNanoseconds: 10), 0)
            XCTAssertEqual(ProcessUsageMath.cpuPercent(cpuDeltaNanoseconds: 5, wallDeltaNanoseconds: 10), 50)
        }

        @Test func testSystemShareUsesTheHeadersScale() {
            // 210 % of one core on a 10-core Mac is 21 % of the whole Mac.
            XCTAssertEqual(ProcessUsageMath.systemShare(ofCorePercent: 210, cores: 10), 21, accuracy: 1e-9)
            XCTAssertEqual(ProcessUsageMath.systemShare(ofCorePercent: 56, cores: 10), 5.6, accuracy: 1e-9)
            XCTAssertEqual(
                ProcessUsageMath.formatPercent(ProcessUsageMath.systemShare(ofCorePercent: 210, cores: 10)), "21%")
            // Every core busy is 100 %, never more.
            XCTAssertEqual(ProcessUsageMath.systemShare(ofCorePercent: 800, cores: 8), 100)
            XCTAssertEqual(ProcessUsageMath.systemShare(ofCorePercent: 5_000, cores: 8), 100)
            // Bad input.
            XCTAssertEqual(ProcessUsageMath.systemShare(ofCorePercent: .nan, cores: 8), 0)
            XCTAssertEqual(ProcessUsageMath.systemShare(ofCorePercent: -3, cores: 8), 0)
            XCTAssertEqual(ProcessUsageMath.systemShare(ofCorePercent: 50, cores: 0), 50, "no core count: treat as one")
        }

        @Test func testRowsThatWouldReadZeroAreHidden() {
            let rows = [
                ProcessUsageEntry(name: "Busy", cpuPercent: 40, memoryBytes: 1, processCount: 1),
                ProcessUsageEntry(name: "Tiny", cpuPercent: 0.3, memoryBytes: 1, processCount: 1),
            ]
            // 0.3 % of one core is 0.03 % of a 10-core Mac: would read "0.0%".
            XCTAssertEqual(ProcessUsageMath.visibleCPU(rows, cores: 10).map(\.name), ["Busy"])
            XCTAssertEqual(ProcessUsageMath.visibleCPU(rows, cores: 1).map(\.name), ["Busy", "Tiny"])
            XCTAssertEqual(ProcessUsageMath.formatPercent(9.96), "10%", "never 10.0%")
            XCTAssertEqual(ProcessUsageMath.formatPercent(9.94), "9.9%")
        }

        @Test func testFormatting() {
            XCTAssertEqual(ProcessUsageMath.formatBytes(512), "512 B")
            XCTAssertEqual(ProcessUsageMath.formatBytes(2_048), "2 KB")
            XCTAssertEqual(ProcessUsageMath.formatBytes(5 * 1_048_576 + 300_000), "5.3 MB")
            XCTAssertEqual(ProcessUsageMath.formatBytes(84 * 1_048_576), "84 MB")
            XCTAssertEqual(ProcessUsageMath.formatBytes(1_288_490_189), "1.2 GB")
            XCTAssertEqual(ProcessUsageMath.formatPercent(0), "0%")
            XCTAssertEqual(ProcessUsageMath.formatPercent(.nan), "0%")
            XCTAssertEqual(ProcessUsageMath.formatPercent(0.44), "0.4%")
            XCTAssertEqual(ProcessUsageMath.formatPercent(12.4), "12%")
            XCTAssertEqual(ProcessUsageMath.formatPercent(143.2), "143%")
        }

        @Test func testRankingScalesToThousandsOfProcesses() {
            let count = 3_000
            let previous = ProcessSampleSet(
                processes: (0..<count).map { snap(Int32($0 + 1), "app\($0 % 700)", cpuMs: 0, mem: UInt64($0) * 1_000) },
                timestampNanoseconds: 1)
            let current = ProcessSampleSet(
                processes: (0..<count).map {
                    snap(Int32($0 + 1), "app\($0 % 700)", cpuMs: UInt64($0 % 97), mem: UInt64($0) * 1_000)
                },
                timestampNanoseconds: second + 1)
            let start = SelfCPUMeter.monotonicNanoseconds()
            var report = ProcessUsageReport.empty
            for _ in 0..<20 { report = ProcessUsageMath.rank(previous: previous, current: current) }
            let perPassMs = Double(SelfCPUMeter.monotonicNanoseconds() - start) / 20 / 1_000_000
            print("[perf] rank(\(count) processes): \(String(format: "%.2f", perPassMs)) ms/pass")
            XCTAssertEqual(report.topCPU.count, 5)
            if TestEnvironment.runningUnderSanitizer {
                print("[skip] ProcessUsageTests ranking-time check skipped under \(TestEnvironment.sanitizerName)")
            } else {
                XCTAssertLessThan(
                    perPassMs, TestEnvironment.scaledBudget(250),
                    "ranking must stay cheap (runs every 1.5 s only while a ring is hovered)")
            }
        }

        // MARK: - Live: this process

        @Test func testSelfCPUMeterLiveMeasuresBusyWork() throws {
            let meter = SelfCPUMeter()
            _ = meter.sample()
            // Burn ~150 ms of CPU on this thread.
            let deadline = SelfCPUMeter.monotonicNanoseconds() + 150_000_000
            var x = 0.0
            while SelfCPUMeter.monotonicNanoseconds() < deadline { x += sin(x + 1) }
            XCTAssertFalse(x.isNaN)
            let busy = try XCTUnwrap(meter.sample())
            print("[live] self CPU while spinning: \(String(format: "%.1f", busy)) %")
            XCTAssertTrue(busy.isFinite)
            XCTAssertGreaterThanOrEqual(busy, 0)

            usleep(200_000)
            let idle = try XCTUnwrap(meter.sample())
            print("[live] self CPU while sleeping: \(String(format: "%.1f", idle)) %")
            XCTAssertTrue(idle.isFinite)
            XCTAssertGreaterThanOrEqual(idle, 0)
            if TestEnvironment.enforceStrictHostBudgets {
                XCTAssertGreaterThan(busy, 30, "a spinning thread should register as substantial CPU")
                XCTAssertLessThan(busy, 100 * Double(ProcessInfo.processInfo.activeProcessorCount) + 25)
                XCTAssertLessThan(idle, busy)
            } else {
                print("[skip] ProcessUsageTests SelfCPUMeter CPU-threshold checks skipped (\(TestEnvironment.budgetSkipReason))")
            }
        }

        @Test func testMonotonicClockAdvances() {
            let a = SelfCPUMeter.monotonicNanoseconds()
            usleep(5_000)
            let b = SelfCPUMeter.monotonicNanoseconds()
            XCTAssertGreaterThan(b, a)
            XCTAssertGreaterThan(b - a, 4_000_000)
        }

        // MARK: - Live: whole system

        /// Samples the real process table twice while this test burns CPU on a
        /// background thread and holds a 64 MB allocation, then checks that the
        /// ranking pipeline puts this process where it belongs.
        @Test(.enabled(if: LiveProcessTable().isSupported, "no live process table on this platform"))
        func testLiveSystemSamplingRanksThisProcess() throws {
            let sampler = LiveProcessTable()

            let ballast = UnsafeMutablePointer<UInt8>.allocate(capacity: 64 * 1_048_576)
            ballast.initialize(repeating: 0xAB, count: 64 * 1_048_576)  // touch -> resident
            defer {
                ballast.deinitialize(count: 64 * 1_048_576)
                ballast.deallocate()
            }

            let first = sampler.sample()
            XCTAssertGreaterThan(first.processes.count, 0)
            let stop = SpinFlag()
            let group = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                var x = 0.0
                while !stop.isSet { x += sin(x + 1) }
                if x.isNaN { print("unreachable") }
            }
            usleep(600_000)
            let second = sampler.sample()
            stop.set()
            _ = group.wait(timeout: .now() + 5)

            let report = ProcessUsageMath.rank(previous: first, current: second, limit: 10)
            let ownPid = ProcessInfo.processInfo.processIdentifier
            let me = try XCTUnwrap(second.processes.first { $0.pid == ownPid }?.name, "own pid \(ownPid) not sampled")
            print("[live] processes: \(second.processes.count) readable, \(second.inaccessibleCount) inaccessible")
            print(
                "[live] top CPU: "
                    + report.topCPU.map { "\($0.name) \(ProcessUsageMath.formatPercent($0.cpuPercent))" }.joined(
                        separator: ", "))
            print(
                "[live] top RAM: "
                    + report.topMemory.map { "\($0.name) \(ProcessUsageMath.formatBytes($0.memoryBytes))" }.joined(
                        separator: ", "))
            XCTAssertTrue(report.hasCPUBaseline)
            if TestEnvironment.enforceStrictHostBudgets {
                let mine = try XCTUnwrap(
                    report.topCPU.first { $0.name == me }, "\(me) missing from top CPU \(report.topCPU)")
                XCTAssertGreaterThan(mine.cpuPercent, 30)
                let myMemory = second.processes.filter { $0.name == me }.map(\.memoryBytes).reduce(0, +)
                XCTAssertGreaterThan(myMemory, 60 * 1_048_576, "the 64 MB ballast must be visible")
            } else {
                print("[skip] ProcessUsageTests live CPU/memory ranking checks skipped (\(TestEnvironment.budgetSkipReason))")
            }
        }

        #if canImport(Darwin)
            @Test func testDarwinProcessSamplerReadsRealProcesses() throws {
                let sampler = ProcessSampler()
                let a = sampler.sample()
                usleep(300_000)
                let b = sampler.sample()
                XCTAssertGreaterThan(b.processes.count, 5)
                XCTAssertTrue(b.processes.contains { $0.pid == getpid() }, "own process must be readable")
                XCTAssertTrue(b.processes.allSatisfy { !$0.name.isEmpty })
                let report = ProcessUsageMath.rank(previous: a, current: b)
                XCTAssertFalse(report.topMemory.isEmpty)
                XCTAssertTrue(report.topMemory.allSatisfy { $0.memoryBytes > 0 })
            }
        #endif
    }
}

/// Stop signal between two test threads (release/acquire C atomics).
private final class SpinFlag: @unchecked Sendable {
    private let storage = UnsafeMutablePointer<Int64>.allocate(capacity: 1)
    init() { storage.initialize(to: 0) }
    deinit { storage.deallocate() }
    func set() { cove_atomic_store_release(storage, 1) }
    var isSet: Bool { cove_atomic_load_acquire(storage) == 1 }
}

/// Test-only live process table: `ProcessSampler` on macOS, `/proc` on Linux.
private struct LiveProcessTable {
    var isSupported: Bool {
        #if canImport(Darwin)
            return true
        #elseif os(Linux)
            return FileManager.default.fileExists(atPath: "/proc/self/stat")
        #else
            return false
        #endif
    }

    func sample() -> ProcessSampleSet {
        #if canImport(Darwin)
            return ProcessSampler().sample()
        #elseif os(Linux)
            return Self.sampleLinux()
        #else
            return ProcessSampleSet(processes: [], timestampNanoseconds: 0)
        #endif
    }

    #if os(Linux)
        private static func linuxName(pid: String) -> String? {
            let exe = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")) ?? ""
            let comm =
                (try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if exe.isEmpty && comm.isEmpty { return nil }
            return ProcessUsageMath.displayName(forExecutablePath: exe, fallback: comm).name
        }

        private static func sampleLinux() -> ProcessSampleSet {
            let timestamp = SelfCPUMeter.monotonicNanoseconds()
            let ticksPerSecond = UInt64(max(sysconf(Int32(_SC_CLK_TCK)), 1))
            let pageSize = UInt64(max(sysconf(Int32(_SC_PAGESIZE)), 1))
            var processes: [ProcessSnapshot] = []
            var inaccessible = 0
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
            for entry in entries {
                guard let pid = Int32(entry) else { continue }
                guard let stat = try? String(contentsOfFile: "/proc/\(entry)/stat", encoding: .utf8),
                    let statm = try? String(contentsOfFile: "/proc/\(entry)/statm", encoding: .utf8),
                    let close = stat.lastIndex(of: ")")
                else {
                    inaccessible += 1
                    continue
                }
                // Fields after "comm)": state is field 3; utime/stime are 14/15.
                let fields = stat[stat.index(after: close)...].split(separator: " ")
                guard fields.count > 13,
                    let utime = UInt64(fields[11]), let stime = UInt64(fields[12])
                else { continue }
                let rssPages = statm.split(separator: " ").dropFirst().first.flatMap { UInt64($0) } ?? 0
                let name = linuxName(pid: entry) ?? "pid \(pid)"
                processes.append(
                    ProcessSnapshot(
                        pid: pid,
                        name: name,
                        cpuTimeNanoseconds: (utime + stime) * (1_000_000_000 / ticksPerSecond),
                        memoryBytes: rssPages * pageSize
                    ))
            }
            return ProcessSampleSet(
                processes: processes, timestampNanoseconds: timestamp, inaccessibleCount: inaccessible)
        }
    #endif
}

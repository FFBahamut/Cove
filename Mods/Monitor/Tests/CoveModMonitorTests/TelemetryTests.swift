import Foundation
import Testing

@testable import CoveCore
@testable import CoveModMonitorCore

// Tests for system CPU usage maths, including counter wrap-around.
extension MonitorSuite {
    struct TelemetryTests {
        // MARK: - Pure math

        @Test func testClampPercent() {
            XCTAssertEqual(TelemetryMath.clampPercent(-5), 0)
            XCTAssertEqual(TelemetryMath.clampPercent(42.5), 42.5)
            XCTAssertEqual(TelemetryMath.clampPercent(250), 100)
            XCTAssertEqual(TelemetryMath.clampPercent(.nan), 0)
            XCTAssertEqual(TelemetryMath.clampPercent(.infinity), 0)
            XCTAssertEqual(TelemetryMath.clampPercent(-.infinity), 0)
        }

        @Test func testTickDeltaHandles32BitWrap() {
            XCTAssertEqual(TelemetryMath.tickDelta(previous: 100, current: 250), 150)
            XCTAssertEqual(TelemetryMath.tickDelta(previous: 0xFFFF_FFF0, current: 0x10), 0x20)
            XCTAssertEqual(TelemetryMath.tickDelta(previous: 7, current: 7), 0)
        }

        @Test func testCPUUsageFormula() {
            let previous = [
                CPULoadTicks(user: 100, system: 50, nice: 0, idle: 850),
                CPULoadTicks(user: 0, system: 0, nice: 0, idle: 0),
            ]
            let current = [
                CPULoadTicks(user: 160, system: 70, nice: 10, idle: 1_010),  // busy 90 / 250
                CPULoadTicks(user: 30, system: 20, nice: 0, idle: 200),  // busy 50 / 250
            ]
            // (user + sys + nice) / total = 140 / 500 = 28 %
            XCTAssertEqual(TelemetryMath.cpuUsagePercent(previous: previous, current: current)!, 28, accuracy: 1e-9)
        }

        @Test func testCPUUsageEdgeCases() {
            let a = [CPULoadTicks(user: 10, system: 10, nice: 0, idle: 80)]
            XCTAssertEqual(TelemetryMath.cpuUsagePercent(previous: a, current: a), 0, "no elapsed ticks → 0, not NaN")
            XCTAssertNil(TelemetryMath.cpuUsagePercent(previous: a, current: a + a), "core count changed")
            XCTAssertNil(TelemetryMath.cpuUsagePercent(previous: [], current: []))
            let fullyBusy = [CPULoadTicks(user: 110, system: 10, nice: 0, idle: 80)]
            XCTAssertEqual(TelemetryMath.cpuUsagePercent(previous: a, current: fullyBusy), 100)
            let idle = [CPULoadTicks(user: 10, system: 10, nice: 0, idle: 180)]
            XCTAssertEqual(TelemetryMath.cpuUsagePercent(previous: a, current: idle), 0)
        }

        @Test func testCPUUsageAcrossCounterWrapStaysBounded() {
            let previous = [CPULoadTicks(user: 0xFFFF_FF00, system: 0xFFFF_FF00, nice: 0, idle: 0xFFFF_FF00)]
            let current = [CPULoadTicks(user: 0x40, system: 0x40, nice: 0, idle: 0x100)]
            let value = TelemetryMath.cpuUsagePercent(previous: previous, current: current)!
            // busy = 0x140 + 0x140 = 640, idle = 0x200 = 512 -> 55.55...%
            XCTAssertEqual(value, 640.0 / 1_152.0 * 100, accuracy: 1e-9)
        }

        @Test func testMemoryUsageFormula() {
            // (active + wired + compressed) x page / physical
            let value = TelemetryMath.memoryUsagePercent(
                activePages: 200_000, wiredPages: 100_000, compressedPages: 50_000,
                pageSize: 16_384, physicalMemory: 16 * 1_073_741_824
            )
            XCTAssertEqual(value, 350_000.0 * 16_384 / (16 * 1_073_741_824) * 100, accuracy: 1e-9)
            XCTAssertGreaterThan(value, 0)
            XCTAssertLessThan(value, 100)
        }

        @Test func testMemoryUsageGuards() {
            XCTAssertEqual(
                TelemetryMath.memoryUsagePercent(
                    activePages: 1, wiredPages: 1, compressedPages: 1,
                    pageSize: 4_096, physicalMemory: 0), 0, "division by zero")
            XCTAssertEqual(
                TelemetryMath.memoryUsagePercent(
                    activePages: 1, wiredPages: 1, compressedPages: 1,
                    pageSize: 0, physicalMemory: 1_000), 0)
            XCTAssertEqual(
                TelemetryMath.memoryUsagePercent(
                    activePages: .max, wiredPages: .max, compressedPages: .max,
                    pageSize: 16_384, physicalMemory: 1), 100, "clamped")
        }

        // MARK: - Live Mach samplers (macOS only)

        #if canImport(Darwin)
            @Test func testMachCPUSamplerStaysBoundedAcrossRepeatedCalls() throws {
                let sampler = MachCPUSampler()
                var values: [Double] = []
                for i in 0..<25 {
                    // Generate a little load on alternate iterations so deltas vary.
                    if i % 2 == 0 {
                        var x = 0.0
                        for k in 0..<200_000 { x += sin(Double(k)) }
                        XCTAssertFalse(x.isNaN)
                    }
                    usleep(20_000)
                    let value = try XCTUnwrap(sampler.sample(), "host_processor_info failed")
                    XCTAssertTrue(value.isFinite)
                    XCTAssertGreaterThanOrEqual(value, 0)
                    XCTAssertLessThanOrEqual(value, 100)
                    values.append(value)
                }
                XCTAssertEqual(values.count, 25)
            }

            @Test func testMachCPUSamplerDoesNotLeakVMRegions() throws {
                // host_processor_info maps an array into our task; without
                // vm_deallocate the virtual size would grow by >= 1 page per call.
                let sampler = MachCPUSampler()
                _ = sampler.sample()
                let before = try XCTUnwrap(ProcessMemory.virtualSizeBytes())
                for _ in 0..<5_000 { _ = sampler.sample() }
                let after = try XCTUnwrap(ProcessMemory.virtualSizeBytes())
                let growth = after > before ? after - before : 0
                if TestEnvironment.enforceStrictHostBudgets {
                    // 5 000 leaked pages would be >= 20 MB (4 KB) / 80 MB (16 KB).
                    XCTAssertLessThan(growth, 16 * 1_048_576, "virtual size grew by \(growth) bytes")
                } else {
                    print("[skip] TelemetryTests VM-size growth check skipped (\(TestEnvironment.budgetSkipReason); measured \(growth) bytes)")
                }
            }

            @Test func testMachMemorySamplerStaysBoundedAcrossRepeatedCalls() throws {
                let sampler = MachMemorySampler()
                XCTAssertGreaterThan(sampler.physicalMemory, 0)
                XCTAssertGreaterThan(sampler.pageSize, 0)
                for _ in 0..<50 {
                    let value = try XCTUnwrap(sampler.sample(), "host_statistics64 failed")
                    XCTAssertTrue(value.isFinite)
                    XCTAssertGreaterThan(value, 0, "a running Mac always has wired memory")
                    XCTAssertLessThanOrEqual(value, 100)
                }
                XCTAssertNotNil(sampler.readStatistics())
            }

            @Test func testProcessFootprintIsPlausible() throws {
                let footprint = try XCTUnwrap(ProcessMemory.physicalFootprintBytes())
                XCTAssertGreaterThan(footprint, 1_048_576)
                XCTAssertLessThan(footprint, 64 * 1_073_741_824)
            }
        #endif
    }
}

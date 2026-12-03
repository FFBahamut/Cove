import CCove
import Foundation

#if canImport(Darwin)
    import Darwin
#endif

#if canImport(Darwin)
    /// This process's own memory footprint (what Activity Monitor's "Memory"
    /// column shows), used by the debug overlay and the leak tests.
    public enum ProcessMemory {
        public static func physicalFootprintBytes() -> UInt64? {
            var info = task_vm_info_data_t()
            var count = cove_task_vm_info_count()
            let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                    task_info(cove_mach_task_self(), task_flavor_t(TASK_VM_INFO), reboundPointer, &count)
                }
            }
            return result == KERN_SUCCESS ? info.phys_footprint : nil
        }

        public static func virtualSizeBytes() -> UInt64? {
            var info = task_vm_info_data_t()
            var count = cove_task_vm_info_count()
            let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                    task_info(cove_mach_task_self(), task_flavor_t(TASK_VM_INFO), reboundPointer, &count)
                }
            }
            return result == KERN_SUCCESS ? info.virtual_size : nil
        }
    }
#endif

/// CPU usage of the current process between successive calls, in percent
/// of one core. Portable (getrusage + monotonic clock), used by the debug
/// overlay to show Cove's own CPU cost. Not thread-safe: owned by a
/// single actor (the main actor in the app), so not `Sendable`.
public final class SelfCPUMeter {
    private var lastCPU: UInt64 = 0
    private var lastWall: UInt64 = 0

    public init() {
        var cpu: UInt64 = 0
        if cove_self_cpu_time_ns(&cpu) == 0 { lastCPU = cpu }
        lastWall = cove_monotonic_ns()
    }

    /// Percent of one core since the previous call (nil if unavailable).
    public func sample() -> Double? {
        var cpu: UInt64 = 0
        guard cove_self_cpu_time_ns(&cpu) == 0 else { return nil }
        let wall = cove_monotonic_ns()
        defer {
            lastCPU = cpu
            lastWall = wall
        }
        guard wall > lastWall, cpu >= lastCPU else { return 0 }
        let percent = Double(cpu - lastCPU) / Double(wall - lastWall) * 100
        return percent.isFinite && percent > 0 ? percent : 0
    }

    /// Monotonic clock helper shared with the samplers.
    public static func monotonicNanoseconds() -> UInt64 {
        cove_monotonic_ns()
    }
}

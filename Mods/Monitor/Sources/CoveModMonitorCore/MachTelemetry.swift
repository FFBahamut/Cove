#if canImport(Darwin)
    import Darwin
    import Foundation
    import CCove

    /// System CPU load from `host_processor_info`.
    ///
    /// The kernel maps the result array into our address space, so it's always
    /// freed with `vm_deallocate` (in a `defer`). The host port is taken once in
    /// `init` and released in `deinit`. Keeps the previous sample, so use it from
    /// one actor only.
    public final class MachCPUSampler {
        private let host: host_t
        private var previous: [CPULoadTicks] = []

        public init() {
            host = mach_host_self()
        }

        deinit {
            _ = mach_port_deallocate(cove_mach_task_self(), host)
        }

        /// CPU usage in percent since the previous call (since boot on the first
        /// call), bounded to `0 ... 100`. Returns nil if the kernel call fails.
        public func sample() -> Double? {
            guard let current = Self.readTicks(host: host) else { return nil }
            let baseline =
                previous.count == current.count
                ? previous
                : [CPULoadTicks](repeating: .zero, count: current.count)
            previous = current
            return TelemetryMath.cpuUsagePercent(previous: baseline, current: current)
        }

        /// Reads cumulative per-core ticks.
        public static func readTicks(host: host_t) -> [CPULoadTicks]? {
            var processorCount: natural_t = 0
            var infoArray: processor_info_array_t?
            var infoCount: mach_msg_type_number_t = 0

            let result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processorCount, &infoArray, &infoCount)
            guard result == KERN_SUCCESS, let info = infoArray else { return nil }
            defer {
                let byteCount = vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
                _ = vm_deallocate(cove_mach_task_self(), vm_address_t(UInt(bitPattern: info)), byteCount)
            }

            let stateCount = Int(CPU_STATE_MAX)
            let cores = Int(processorCount)
            guard cores > 0, Int(infoCount) >= cores * stateCount else { return nil }

            var ticks: [CPULoadTicks] = []
            ticks.reserveCapacity(cores)
            for core in 0..<cores {
                let base = core * stateCount
                func value<State: BinaryInteger>(_ state: State) -> UInt64 {
                    UInt64(UInt32(bitPattern: info[base + Int(state)]))
                }
                ticks.append(
                    CPULoadTicks(
                        user: value(CPU_STATE_USER),
                        system: value(CPU_STATE_SYSTEM),
                        nice: value(CPU_STATE_NICE),
                        idle: value(CPU_STATE_IDLE)
                    ))
            }
            return ticks
        }
    }

    /// Memory sampler built on `host_statistics64(HOST_VM_INFO64)`:
    /// `(active + wired + compressed) / physicalMemory`, matching Activity Monitor.
    public final class MachMemorySampler {
        private let host: host_t
        public let pageSize: UInt64
        public let physicalMemory: UInt64

        public init() {
            host = mach_host_self()
            let kernelPageSize = cove_vm_kernel_page_size()
            pageSize = kernelPageSize > 0 ? kernelPageSize : 4_096
            physicalMemory = ProcessInfo.processInfo.physicalMemory
        }

        deinit {
            _ = mach_port_deallocate(cove_mach_task_self(), host)
        }

        /// Memory usage in percent (`0 ... 100`), or nil if the kernel call fails.
        public func sample() -> Double? {
            guard let stats = readStatistics() else { return nil }
            return TelemetryMath.memoryUsagePercent(
                activePages: UInt64(stats.active_count),
                wiredPages: UInt64(stats.wire_count),
                compressedPages: UInt64(stats.compressor_page_count),
                pageSize: pageSize,
                physicalMemory: physicalMemory
            )
        }

        public func readStatistics() -> vm_statistics64_data_t? {
            var stats = vm_statistics64_data_t()
            var count = cove_host_vm_info64_count()
            let host = self.host
            let result = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                    host_statistics64(host, HOST_VM_INFO64, reboundPointer, &count)
                }
            }
            return result == KERN_SUCCESS ? stats : nil
        }
    }
#endif

#if canImport(Darwin)
    import CCove
    import Darwin
    import Foundation

    /// Per-process CPU time and memory footprint via `proc_listallpids` and
    /// `proc_pid_rusage` - no `ps`, no private APIs, no privileges. Processes we
    /// can't read (other users) are counted, not treated as errors. Names are
    /// cached per pid and buffers are reused between passes.
    ///
    /// Not thread-safe; `ProcessUsageMonitor` owns it.
    public final class ProcessSampler {
        private static let maximumProcesses = 8_192
        private static let pathCapacity = 4_096  // PROC_PIDPATHINFO_MAXSIZE
        private static let nameCapacity = 256

        private let pidBuffer: UnsafeMutablePointer<Int32>
        private let pathBuffer: UnsafeMutablePointer<CChar>
        private let nameBuffer: UnsafeMutablePointer<CChar>
        private var nameCache: [Int32: (name: String, bundlePath: String?, cpu: UInt64)] = [:]

        public init() {
            pidBuffer = .allocate(capacity: Self.maximumProcesses)
            pidBuffer.initialize(repeating: 0, count: Self.maximumProcesses)
            pathBuffer = .allocate(capacity: Self.pathCapacity)
            pathBuffer.initialize(repeating: 0, count: Self.pathCapacity)
            nameBuffer = .allocate(capacity: Self.nameCapacity)
            nameBuffer.initialize(repeating: 0, count: Self.nameCapacity)
        }

        deinit {
            pidBuffer.deinitialize(count: Self.maximumProcesses)
            pidBuffer.deallocate()
            pathBuffer.deinitialize(count: Self.pathCapacity)
            pathBuffer.deallocate()
            nameBuffer.deinitialize(count: Self.nameCapacity)
            nameBuffer.deallocate()
        }

        /// One full pass over all processes.
        public func sample() -> ProcessSampleSet {
            let timestamp = cove_monotonic_ns()
            let count = Int(cove_proc_list_pids(pidBuffer, Int32(Self.maximumProcesses)))
            var processes: [ProcessSnapshot] = []
            processes.reserveCapacity(count)
            var inaccessible = 0
            var alive = Set<Int32>()
            alive.reserveCapacity(count)

            for index in 0..<count {
                let pid = pidBuffer[index]
                guard pid > 0 else { continue }
                var cpu: UInt64 = 0
                var footprint: UInt64 = 0
                guard cove_proc_usage(pid, &cpu, &footprint) == 0 else {
                    inaccessible += 1
                    continue
                }
                alive.insert(pid)
                let identity = resolveName(pid: pid, cpu: cpu)
                processes.append(
                    ProcessSnapshot(
                        pid: pid,
                        name: identity.name,
                        bundlePath: identity.bundlePath,
                        cpuTimeNanoseconds: cpu,
                        memoryBytes: footprint
                    ))
            }
            if nameCache.count > alive.count {
                nameCache = nameCache.filter { alive.contains($0.key) }
            }
            return ProcessSampleSet(
                processes: processes, timestampNanoseconds: timestamp, inaccessibleCount: inaccessible)
        }

        private func resolveName(pid: Int32, cpu: UInt64) -> (name: String, bundlePath: String?) {
            if let cached = nameCache[pid], cpu >= cached.cpu {
                nameCache[pid]?.cpu = cpu
                return (cached.name, cached.bundlePath)
            }
            let pathLength = cove_proc_path(pid, pathBuffer, Int32(Self.pathCapacity))
            let path = pathLength > 0 ? String(cString: pathBuffer) : ""
            let nameLength = path.isEmpty ? cove_proc_name(pid, nameBuffer, Int32(Self.nameCapacity)) : 0
            let fallback = nameLength > 0 ? String(cString: nameBuffer) : "pid \(pid)"
            let resolved = ProcessUsageMath.displayName(forExecutablePath: path, fallback: fallback)
            nameCache[pid] = (resolved.name, resolved.bundlePath, cpu)
            return resolved
        }
    }
#endif

import CCove
import Foundation

/// One raw per-process measurement (cumulative CPU time + current memory).
public struct ProcessSnapshot: Sendable, Equatable {
    public var pid: Int32
    /// Display / grouping name (see `ProcessUsageMath.displayName`).
    public var name: String
    /// Outermost `.app` bundle path, if the executable lives in one (for icons).
    public var bundlePath: String?
    /// Cumulative user + system CPU time, nanoseconds.
    public var cpuTimeNanoseconds: UInt64
    /// Physical footprint in bytes (Activity Monitor's "Memory" column).
    public var memoryBytes: UInt64

    public init(pid: Int32, name: String, bundlePath: String? = nil, cpuTimeNanoseconds: UInt64, memoryBytes: UInt64) {
        self.pid = pid
        self.name = name
        self.bundlePath = bundlePath
        self.cpuTimeNanoseconds = cpuTimeNanoseconds
        self.memoryBytes = memoryBytes
    }
}

/// A full sampling pass: every readable process plus bookkeeping.
public struct ProcessSampleSet: Sendable, Equatable {
    public var processes: [ProcessSnapshot]
    /// Monotonic timestamp of the pass, nanoseconds.
    public var timestampNanoseconds: UInt64
    /// Processes that exist but could not be read (other users / exited).
    public var inaccessibleCount: Int

    public init(processes: [ProcessSnapshot], timestampNanoseconds: UInt64, inaccessibleCount: Int = 0) {
        self.processes = processes
        self.timestampNanoseconds = timestampNanoseconds
        self.inaccessibleCount = inaccessibleCount
    }
}

/// One row in the "what is using my CPU / RAM" list. Helper processes of an
/// app (e.g. "Google Chrome Helper (Renderer)") are grouped under the app.
public struct ProcessUsageEntry: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var bundlePath: String?
    /// CPU usage in percent of one core (Activity Monitor convention, so
    /// multi-threaded apps can exceed 100 %).
    public var cpuPercent: Double
    public var memoryBytes: UInt64
    /// Number of processes merged into this row.
    public var processCount: Int

    public init(name: String, bundlePath: String? = nil, cpuPercent: Double, memoryBytes: UInt64, processCount: Int) {
        self.name = name
        self.bundlePath = bundlePath
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.processCount = processCount
    }
}

/// Ranked result shown when hovering the CPU / RAM rings.
public struct ProcessUsageReport: Sendable, Equatable {
    public var topCPU: [ProcessUsageEntry]
    public var topMemory: [ProcessUsageEntry]
    /// Readable processes in the pass.
    public var processCount: Int
    public var inaccessibleCount: Int
    /// False on the very first pass (no CPU delta yet).
    public var hasCPUBaseline: Bool

    public init(
        topCPU: [ProcessUsageEntry], topMemory: [ProcessUsageEntry], processCount: Int, inaccessibleCount: Int,
        hasCPUBaseline: Bool
    ) {
        self.topCPU = topCPU
        self.topMemory = topMemory
        self.processCount = processCount
        self.inaccessibleCount = inaccessibleCount
        self.hasCPUBaseline = hasCPUBaseline
    }

    public static let empty = ProcessUsageReport(
        topCPU: [], topMemory: [], processCount: 0, inaccessibleCount: 0, hasCPUBaseline: false)
}

/// Pure, platform-independent ranking math (fully unit-tested on any OS).
public enum ProcessUsageMath {
    /// Rows shown per list.
    public static let defaultLimit = 5

    /// Human-friendly name for an executable path:
    /// * inside an app bundle -> the outermost `.app` name, so helpers
    ///   group under their app (`.../Google Chrome.app/.../Google Chrome Helper
    ///   (Renderer).app/...` -> "Google Chrome");
    /// * otherwise the executable's file name;
    /// * `fallback` (e.g. `proc_name`) if the path is empty.
    public static func displayName(forExecutablePath path: String, fallback: String) -> (
        name: String, bundlePath: String?
    ) {
        let trimmedFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            return (trimmedFallback.isEmpty ? "Unknown" : trimmedFallback, nil)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        if let index = components.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) {
            let bundleName = String(components[index].dropLast(4))
            let bundlePath = "/" + components[...index].joined(separator: "/")
            return (bundleName, bundlePath)
        }
        if let last = components.last, !last.isEmpty {
            return (String(last), nil)
        }
        return (trimmedFallback.isEmpty ? "Unknown" : trimmedFallback, nil)
    }

    /// CPU percent (of one core) for a CPU-time delta over a wall-time delta.
    @inlinable
    public static func cpuPercent(cpuDeltaNanoseconds: UInt64, wallDeltaNanoseconds: UInt64) -> Double {
        guard wallDeltaNanoseconds > 0 else { return 0 }
        let value = Double(cpuDeltaNanoseconds) / Double(wallDeltaNanoseconds) * 100
        guard value.isFinite, value > 0 else { return 0 }
        return value
    }

    /// Ranks `current` against `previous`.
    ///
    /// * CPU % uses the per-pid CPU-time delta. New pids (no previous sample),
    ///   reused pids (name changed) and counters that went backwards count as
    ///   0 for this interval instead of producing a bogus spike.
    /// * Rows are grouped by `name`; ties are broken by name so the output is
    ///   deterministic (no jittering rows between refreshes).
    public static func rank(previous: ProcessSampleSet?, current: ProcessSampleSet, limit: Int = defaultLimit)
        -> ProcessUsageReport
    {
        let wallDelta: UInt64
        var previousByPid: [Int32: ProcessSnapshot] = [:]
        if let previous, current.timestampNanoseconds > previous.timestampNanoseconds {
            wallDelta = current.timestampNanoseconds - previous.timestampNanoseconds
            previousByPid.reserveCapacity(previous.processes.count)
            for snapshot in previous.processes {
                previousByPid[snapshot.pid] = snapshot
            }
        } else {
            wallDelta = 0
        }
        let hasBaseline = wallDelta > 0

        struct Accumulator {
            var bundlePath: String?
            var cpu: Double = 0
            var memory: UInt64 = 0
            var count: Int = 0
        }
        var groups: [String: Accumulator] = [:]
        groups.reserveCapacity(min(current.processes.count, 512))

        for snapshot in current.processes {
            var cpu = 0.0
            if hasBaseline,
                let old = previousByPid[snapshot.pid],
                old.name == snapshot.name,
                snapshot.cpuTimeNanoseconds >= old.cpuTimeNanoseconds
            {
                cpu = cpuPercent(
                    cpuDeltaNanoseconds: snapshot.cpuTimeNanoseconds - old.cpuTimeNanoseconds,
                    wallDeltaNanoseconds: wallDelta)
            }
            var group = groups[snapshot.name] ?? Accumulator()
            if group.bundlePath == nil { group.bundlePath = snapshot.bundlePath }
            group.cpu += cpu
            let (sum, overflow) = group.memory.addingReportingOverflow(snapshot.memoryBytes)
            group.memory = overflow ? .max : sum
            group.count += 1
            groups[snapshot.name] = group
        }

        let entries = groups.map { name, group in
            ProcessUsageEntry(
                name: name, bundlePath: group.bundlePath, cpuPercent: group.cpu,
                memoryBytes: group.memory, processCount: group.count)
        }
        let cappedLimit = max(limit, 0)

        let topCPU: [ProcessUsageEntry]
        if hasBaseline {
            topCPU = Array(
                entries
                    .filter { $0.cpuPercent >= 0.05 }
                    .sorted { lhs, rhs in
                        lhs.cpuPercent != rhs.cpuPercent ? lhs.cpuPercent > rhs.cpuPercent : lhs.name < rhs.name
                    }
                    .prefix(cappedLimit))
        } else {
            topCPU = []
        }
        let topMemory = Array(
            entries
                .sorted { lhs, rhs in
                    lhs.memoryBytes != rhs.memoryBytes ? lhs.memoryBytes > rhs.memoryBytes : lhs.name < rhs.name
                }
                .prefix(cappedLimit))

        return ProcessUsageReport(
            topCPU: topCPU,
            topMemory: topMemory,
            processCount: current.processes.count,
            inaccessibleCount: current.inaccessibleCount,
            hasCPUBaseline: hasBaseline
        )
    }

    /// "512 KB", "84 MB", "1.2 GB" (binary units, like Activity Monitor).
    public static func formatBytes(_ bytes: UInt64) -> String {
        let kb = 1_024.0
        let value = Double(bytes)
        if value < kb { return "\(bytes) B" }
        if value < kb * kb { return String(format: "%.0f KB", value / kb) }
        if value < kb * kb * kb {
            let mb = value / (kb * kb)
            return mb < 10 ? String(format: "%.1f MB", mb) : String(format: "%.0f MB", mb)
        }
        return String(format: "%.1f GB", value / (kb * kb * kb))
    }

    /// A per-core CPU percent (`ProcessUsageEntry.cpuPercent`, where 100 %
    /// is one full core) as a share of the whole Mac, where 100 % is every
    /// core busy: the same scale as the system-wide figure, so the rows and
    /// the header can be compared. Clamped to 0...100.
    public static func systemShare(ofCorePercent percent: Double, cores: Int) -> Double {
        guard percent.isFinite, percent > 0 else { return 0 }
        return min(percent / Double(max(cores, 1)), 100)
    }

    /// Rows below this share of the whole Mac would read "0.0%": not shown.
    public static let smallestShownShare = 0.05

    /// The CPU rows worth showing on a Mac with `cores` cores: those that
    /// don't round to "0.0%" of the whole Mac.
    public static func visibleCPU(_ entries: [ProcessUsageEntry], cores: Int) -> [ProcessUsageEntry] {
        entries.filter { systemShare(ofCorePercent: $0.cpuPercent, cores: cores) >= smallestShownShare }
    }

    /// "0.4%", "12%", "143%". One decimal only below 9.95, so a value
    /// just under 10 reads "10%", never "10.0%".
    public static func formatPercent(_ percent: Double) -> String {
        guard percent.isFinite, percent > 0 else { return "0%" }
        return percent < 9.95 ? String(format: "%.1f%%", percent) : String(format: "%.0f%%", percent)
    }
}

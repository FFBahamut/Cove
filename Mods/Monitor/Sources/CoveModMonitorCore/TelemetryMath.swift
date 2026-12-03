import Foundation

/// Cumulative per-core tick counters as reported by
/// `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`. The kernel stores them as
/// 32-bit `natural_t` values, which wrap around on long uptimes; deltas are
/// therefore computed modulo 2^3^2.
public struct CPULoadTicks: Sendable, Equatable {
    public var user: UInt64
    public var system: UInt64
    public var nice: UInt64
    public var idle: UInt64

    public init(user: UInt64, system: UInt64, nice: UInt64, idle: UInt64) {
        self.user = user
        self.system = system
        self.nice = nice
        self.idle = idle
    }

    public static let zero = CPULoadTicks(user: 0, system: 0, nice: 0, idle: 0)
}

public enum TelemetryMath {
    /// Clamps to `0 ... 100`, mapping NaN/Inf to 0.
    @inlinable
    public static func clampPercent(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 100)
    }

    /// Wrap-aware delta of two 32-bit kernel tick counters stored in UInt64.
    @inlinable
    public static func tickDelta(previous: UInt64, current: UInt64) -> UInt64 {
        let p = previous & 0xFFFF_FFFF
        let c = current & 0xFFFF_FFFF
        return c >= p ? c - p : (c + (1 << 32)) - p
    }

    /// Whole-machine CPU usage between two samples:
    /// `Σ(user + system + nice) / Σ(user + system + nice + idle) x 100`.
    /// Returns nil if the core count changed (e.g. sampling glitch); returns 0
    /// when no ticks elapsed.
    public static func cpuUsagePercent(previous: [CPULoadTicks], current: [CPULoadTicks]) -> Double? {
        guard !current.isEmpty, previous.count == current.count else { return nil }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        for (p, c) in zip(previous, current) {
            let user = tickDelta(previous: p.user, current: c.user)
            let system = tickDelta(previous: p.system, current: c.system)
            let nice = tickDelta(previous: p.nice, current: c.nice)
            let idle = tickDelta(previous: p.idle, current: c.idle)
            let coreBusy = user &+ system &+ nice
            busy &+= coreBusy
            total &+= coreBusy &+ idle
        }
        guard total > 0 else { return 0 }
        return clampPercent(Double(busy) / Double(total) * 100)
    }

    /// Activity-Monitor-style memory pressure:
    /// `(active + wired + compressed) x pageSize / physicalMemory x 100`.
    public static func memoryUsagePercent(
        activePages: UInt64,
        wiredPages: UInt64,
        compressedPages: UInt64,
        pageSize: UInt64,
        physicalMemory: UInt64
    ) -> Double {
        guard physicalMemory > 0, pageSize > 0 else { return 0 }
        let pages = Double(activePages) + Double(wiredPages) + Double(compressedPages)
        let used = pages * Double(pageSize)
        return clampPercent(used / Double(physicalMemory) * 100)
    }
}

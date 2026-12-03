import CoveCore
import CoveKit
import CoveModMonitorCore
import Foundation

/// Samples CPU and RAM every 1.5 s via Mach host APIs - only while the
/// telemetry pill is visible, so the Dormant/Ambient states cost nothing.
@MainActor
final class TelemetryService {
    static let interval: TimeInterval = 1.5
    /// Delay of the first CPU reading after activation (fresh baseline).
    static let primingDelay: TimeInterval = 0.3

    private let cpuSampler = MachCPUSampler()
    private let memorySampler = MachMemorySampler()
    private let timer = MainRunLoopTimer()
    private let primingTimer = MainRunLoopTimer()

    private(set) var cpuPercent: Double = 0
    private(set) var memoryPercent: Double = 0
    private(set) var isActive = false

    /// Installed physical memory, bytes.
    let physicalMemoryBytes = ProcessInfo.processInfo.physicalMemory
    /// Logical CPU count (for "per-core" explanations in the UI).
    let logicalCores = ProcessInfo.processInfo.activeProcessorCount

    /// (cpu %, ram %)
    var onUpdate: ((Double, Double) -> Void)?

    init() {
        memoryPercent = memorySampler.sample() ?? 0
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            // Re-baseline: the previous CPU sample may be minutes old, and a
            // delta over that span is not "current" usage. Memory is an
            // instantaneous reading, so publish it right away.
            _ = cpuSampler.sample()
            if let memory = memorySampler.sample() { memoryPercent = memory }
            onUpdate?(cpuPercent, memoryPercent)
            primingTimer.schedule(interval: Self.primingDelay, repeats: false, tolerance: 0.05) { [weak self] in
                self?.sampleNow()
            }
            timer.schedule(interval: Self.interval, tolerance: 0.25) { [weak self] in
                self?.sampleNow()
            }
        } else {
            primingTimer.invalidate()
            timer.invalidate()
        }
    }

    func sampleNow() {
        if let cpu = cpuSampler.sample() { cpuPercent = cpu }
        if let memory = memorySampler.sample() { memoryPercent = memory }
        onUpdate?(cpuPercent, memoryPercent)
    }

    /// Bytes in use corresponding to `memoryPercent`.
    var usedMemoryBytes: UInt64 {
        let fraction = min(max(memoryPercent / 100, 0), 1)
        return UInt64(Double(physicalMemoryBytes) * fraction)
    }
}

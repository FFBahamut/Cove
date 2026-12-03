import CoveCore
import CoveKit
import CoveModMonitorCore
import Foundation

/// Owns the (non-thread-safe) `ProcessSampler` and the previous pass, off the
/// main thread. A sampling pass touches every process (~1-4 ms), so it never
/// runs on the main actor.
actor ProcessSamplingWorker {
    /// A baseline older than this is too stale to compute "current" CPU usage
    /// (it would average over the whole time the pill was collapsed).
    static let maximumBaselineAge: UInt64 = 4_000_000_000
    /// Interval of the quick baseline pair taken when no fresh baseline exists.
    static let primingDelay: Duration = .milliseconds(350)

    private let sampler = ProcessSampler()
    private var previous: ProcessSampleSet?

    func next(limit: Int) async -> ProcessUsageReport {
        let now = SelfCPUMeter.monotonicNanoseconds()
        if previous == nil || now &- (previous?.timestampNanoseconds ?? 0) > Self.maximumBaselineAge {
            previous = sampler.sample()
            try? await Task.sleep(for: Self.primingDelay)
        }
        let current = sampler.sample()
        let report = ProcessUsageMath.rank(previous: previous, current: current, limit: limit)
        previous = current
        return report
    }
}

/// Per-process CPU / memory breakdown shown when hovering the rings. Samples
/// every 1.5 s, only while the telemetry pill is expanded, so the data is
/// already warm when the pointer reaches a ring and costs nothing otherwise.
@MainActor
final class ProcessUsageMonitor {
    static let interval: TimeInterval = 1.5
    static let rowLimit = 5

    private let worker = ProcessSamplingWorker()
    private let timer = MainRunLoopTimer()
    private var inFlight = false
    private(set) var isActive = false
    private(set) var latest: ProcessUsageReport = .empty

    var onUpdate: ((ProcessUsageReport) -> Void)?

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            sampleNow()
            timer.schedule(interval: Self.interval, tolerance: 0.25) { [weak self] in
                self?.sampleNow()
            }
        } else {
            timer.invalidate()
        }
    }

    private func sampleNow() {
        guard !inFlight else { return }
        inFlight = true
        let worker = self.worker
        Task { [weak self] in
            let report = await worker.next(limit: Self.rowLimit)
            guard let self else { return }
            self.inFlight = false
            guard self.isActive else { return }
            self.latest = report
            self.onUpdate?(report)
        }
    }
}

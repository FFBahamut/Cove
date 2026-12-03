import AppKit
import CoveCore
import CoveKit
import CoveModMonitorCore
import Observation
import SwiftUI

/// System Monitor: CPU and memory rings beside the player in the open
/// island. Hovering a ring shows the processes using the most of it.
/// Sampling runs only while the island is open.
@MainActor
@Observable
public final class MonitorMod: CoveMod {
    public let info = ModInfo(
        id: "monitor",
        name: "System Monitor",
        summary: "CPU and memory rings in the open island. Hover one to see the busiest processes.",
        symbol: "gauge.with.dots.needle.33percent"
    )

    private(set) var cpuPercent: Double = 0
    private(set) var memoryPercent: Double = 0
    private(set) var processReport: ProcessUsageReport = .empty
    /// Ring whose process list is shown.
    private(set) var hoveredGauge: TelemetryGauge?

    @ObservationIgnored private let telemetry = TelemetryService()
    @ObservationIgnored private let processes = ProcessUsageMonitor()
    @ObservationIgnored private var tracker = GaugeHoverTracker()
    @ObservationIgnored private let hoverTimer = MainRunLoopTimer()
    @ObservationIgnored private weak var host: (any ModHost)?
    /// Panel-local ring frames. Not observed: they change on every frame
    /// of a spring.
    @ObservationIgnored private var gaugeFrames: [TelemetryGauge: CGRect] = [:]

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public init() {}

    public func start(host: any ModHost) {
        self.host = host
        telemetry.onUpdate = { [weak self] cpu, memory in
            guard let self else { return }
            self.cpuPercent = cpu
            self.memoryPercent = memory
        }
        processes.onUpdate = { [weak self] report in
            withAnimation(NotchStyle.content) { self?.processReport = report }
        }
        updateSampling()
    }

    public func stop() {
        telemetry.setActive(false)
        processes.setActive(false)
        telemetry.onUpdate = nil
        processes.onUpdate = nil
        hoverTimer.invalidate()
        _ = tracker.update(hovered: nil, insideDetail: false, expanded: false, now: now)
        hoveredGauge = nil
        gaugeFrames = [:]
        host = nil
    }

    // MARK: Slots

    public func sideColumn(_ context: ModContext) -> AnyView? {
        AnyView(MonitorRings(mod: self))
    }

    /// The open island grows by this, so the rings don't squeeze the player.
    public var sideColumnWidth: CGFloat { MonitorRings.width }

    public func card(_ context: ModContext) -> AnyView? {
        guard context.state.isExpanded, let gauge = hoveredGauge else { return nil }
        return AnyView(
            ProcessListCard(
                gauge: gauge,
                report: processReport,
                cpuPercent: cpuPercent,
                memoryPercent: memoryPercent,
                usedMemoryBytes: usedMemoryBytes,
                physicalMemoryBytes: telemetry.physicalMemoryBytes,
                logicalCores: telemetry.logicalCores
            ))
    }

    // MARK: Events

    public func islandStateChanged(_ state: NotchState, previous: NotchState) {
        updateSampling()
        if !state.isExpanded || !(host?.isOverlayVisible ?? false) {
            hoverTimer.invalidate()
            _ = tracker.update(hovered: nil, insideDetail: false, expanded: false, now: now)
            hoveredGauge = nil
        }
    }

    /// Hit-tests the pointer against the rings' frames. Driven by the
    /// island's own mouse monitors, so it works whether or not the
    /// non-activating panel gets SwiftUI hover events.
    public func pointerMoved() {
        guard let host else { return }
        let expanded = host.isOverlayVisible && host.islandState.isExpanded
        var hovered: TelemetryGauge?
        var insideDetail = false
        if expanded {
            let local = NotchInteraction.localPoint(fromGlobal: host.pointer, panelFrame: host.panelFrame)
            hovered = NotchInteraction.gauge(at: local, frames: gaugeFrames)
            if hoveredGauge != nil, let card = host.cardFrame {
                insideDetail = card.insetBy(dx: -6, dy: -10).contains(local)
            }
        }
        let active = tracker.update(hovered: hovered, insideDetail: insideDetail, expanded: expanded, now: now)
        if hoveredGauge != active {
            withAnimation(NotchStyle.card) { hoveredGauge = active }
            host.layoutChanged()
        }
        if let deadline = tracker.deadline {
            hoverTimer.schedule(interval: max(deadline - now, 0) + 0.002, repeats: false, tolerance: 0.01) {
                [weak self] in
                self?.pointerMoved()
            }
        } else {
            hoverTimer.invalidate()
        }
    }

    func gaugeFramesChanged(_ frames: [TelemetryGauge: CGRect]) {
        guard frames != gaugeFrames else { return }
        gaugeFrames = frames
        pointerMoved()
    }

    private func updateSampling() {
        let open = (host?.isOverlayVisible ?? false) && (host?.islandState.isExpanded ?? false)
        telemetry.setActive(open)
        processes.setActive(open)
    }

    private var usedMemoryBytes: UInt64 {
        let fraction = min(max(memoryPercent / 100, 0), 1)
        return UInt64(Double(telemetry.physicalMemoryBytes) * fraction)
    }
}

/// The two rings, on a faint glass plate.
struct MonitorRings: View {
    let mod: MonitorMod

    static let ringSpacing: CGFloat = 12
    static let horizontalPadding: CGFloat = 8
    /// Two rings, the gap between them and the padding: the column's width.
    static var width: CGFloat { 2 * RingGaugeView.outerWidth + ringSpacing + 2 * horizontalPadding }

    var body: some View {
        HStack(spacing: Self.ringSpacing) {
            RingGaugeView(
                gauge: .cpu, title: "CPU", percent: mod.cpuPercent,
                colors: [NotchStyle.cyanDeep, NotchStyle.cyan, NotchStyle.mint],
                isHighlighted: mod.hoveredGauge == .cpu)
            RingGaugeView(
                gauge: .memory, title: "RAM", percent: mod.memoryPercent,
                colors: [NotchStyle.violet, NotchStyle.pink],
                isHighlighted: mod.hoveredGauge == .memory)
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, 6)
        .frame(width: Self.width)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5)
                )
        )
        .onPreferenceChange(GaugeFramesKey.self) { [mod] frames in
            // Preference callbacks arrive on the main thread; newer SDKs
            // declare the closure `@Sendable`.
            MainActor.assumeIsolated {
                mod.gaugeFramesChanged(frames)
            }
        }
    }
}

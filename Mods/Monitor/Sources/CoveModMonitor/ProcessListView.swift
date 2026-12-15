import AppKit
import CoveCore
import CoveKit
import CoveModMonitorCore
import SwiftUI

/// Small LRU-ish cache of app icons for the process list (NSWorkspace icon
/// lookups hit the disk; the list refreshes every 1.5 s).
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private static let capacity = 96

    private var icons: [String: NSImage] = [:]
    private var order: [String] = []

    func icon(forBundlePath path: String) -> NSImage {
        if let cached = icons[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 32, height: 32)
        icons[path] = image
        order.append(path)
        if order.count > Self.capacity {
            let evicted = order.removeFirst()
            icons[evicted] = nil
        }
        return image
    }
}

/// Glass card listing the top processes for the hovered ring.
struct ProcessListCard: View {
    let gauge: TelemetryGauge
    let report: ProcessUsageReport
    let cpuPercent: Double
    let memoryPercent: Double
    let usedMemoryBytes: UInt64
    let physicalMemoryBytes: UInt64
    let logicalCores: Int

    static let width: CGFloat = 272

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Divider().overlay(Color.white.opacity(0.08))
            rows
            footer
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: Self.width, alignment: .leading)
        .background(GlassCardBackground(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(gauge == .cpu ? "Top processes by CPU" : "Top processes by memory")
    }

    private var tint: Color { gauge == .cpu ? NotchStyle.cyan : NotchStyle.violet }

    private var header: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(tint.opacity(0.18))
                Image(systemName: gauge == .cpu ? "cpu" : "memorychip")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tint)
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(gauge == .cpu ? "CPU" : "Memory")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 0)
            Text(ProcessUsageMath.formatPercent(gauge == .cpu ? cpuPercent : memoryPercent))
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText(value: gauge == .cpu ? cpuPercent : memoryPercent))
        }
    }

    private var subtitle: String {
        switch gauge {
        case .cpu:
            return "\(logicalCores) cores · system-wide"
        case .memory:
            return
                "\(ProcessUsageMath.formatBytes(usedMemoryBytes)) of \(ProcessUsageMath.formatBytes(physicalMemoryBytes))"
        }
    }

    @ViewBuilder
    private var rows: some View {
        let entries =
            gauge == .cpu
            ? ProcessUsageMath.visibleCPU(report.topCPU, cores: logicalCores)
            : report.topMemory
        if gauge == .cpu && !report.hasCPUBaseline {
            placeholder(icon: "hourglass", text: "Measuring…")
        } else if entries.isEmpty {
            placeholder(
                icon: gauge == .cpu ? "leaf" : "tray",
                text: gauge == .cpu ? "Everything is idle" : "No readable processes")
        } else {
            let maximum = entries.map { value(of: $0) }.max() ?? 1
            VStack(spacing: 5) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    ProcessRowView(
                        entry: entry,
                        valueText: gauge == .cpu
                            ? ProcessUsageMath.formatPercent(
                                ProcessUsageMath.systemShare(ofCorePercent: entry.cpuPercent, cores: logicalCores))
                            : ProcessUsageMath.formatBytes(entry.memoryBytes),
                        fraction: maximum > 0 ? value(of: entry) / maximum : 0,
                        tint: tint,
                        rank: index
                    )
                    // Fade only: sliding rows in and out every refresh, when
                    // the last places swap, drew rows over each other.
                    .transition(.opacity)
                }
            }
            .animation(NotchStyle.content, value: entries.map(\.name))
        }
    }

    private func value(of entry: ProcessUsageEntry) -> Double {
        gauge == .cpu ? entry.cpuPercent : Double(entry.memoryBytes)
    }

    private func placeholder(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint.opacity(0.8))
                .symbolEffect(.pulse, options: .repeating, isActive: icon == "hourglass")
            Text(text)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, minHeight: 60)
    }

    private var footer: some View {
        let hidden = report.inaccessibleCount
        let note = gauge == .cpu ? "Share of all \(logicalCores) cores" : "Physical footprint"
        let processes = "\(report.processCount) processes"
        let suffix = hidden > 0 ? " · \(hidden) system hidden" : ""
        return Text("\(note) · \(processes)\(suffix)")
            .font(.system(size: 9, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.38))
            .lineLimit(1)
            .truncationMode(.tail)
            .help(
                "Processes owned by other users (root daemons, WindowServer…) cannot be inspected without elevated privileges."
            )
    }
}

/// One row: icon, name (+ helper count), proportional bar, value.
struct ProcessRowView: View {
    let entry: ProcessUsageEntry
    let valueText: String
    let fraction: Double
    let tint: Color
    let rank: Int

    var body: some View {
        HStack(spacing: 8) {
            icon
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(entry.name)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.processCount > 1 {
                        Text("×\(entry.processCount)")
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.4))
                            .monospacedDigit()
                    }
                    Spacer(minLength: 4)
                    // No rolling-digit animation: values change every 1.5 s,
                    // and mid-roll the old and new digits showed on top of
                    // each other ("21 0%").
                    Text(valueText)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(rank == 0 ? tint : .white.opacity(0.85))
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.07))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.55), tint], startPoint: .leading, endPoint: .trailing)
                            )
                            .frame(width: max(proxy.size.width * CGFloat(min(max(fraction, 0), 1)), 3))
                            .shadow(color: tint.opacity(0.5), radius: 2)
                    }
                }
                .frame(height: 3)
                .animation(NotchStyle.gauge, value: fraction)
            }
        }
        .frame(height: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.name), \(valueText)")
    }

    @ViewBuilder
    private var icon: some View {
        if let path = entry.bundlePath {
            Image(nsImage: AppIconCache.shared.icon(forBundlePath: path))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.1))
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityHidden(true)
            }
        }
    }
}

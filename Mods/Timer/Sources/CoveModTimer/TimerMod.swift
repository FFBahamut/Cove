import AppKit
import CoveCore
import CoveKit
import CoveModTimerCore
import Observation
import SwiftUI

/// Timer: start a countdown from the menu; it shows as a chip in the open
/// island (click it to stop) and ends with a sound and a banner.
@MainActor
@Observable
public final class TimerMod: CoveMod {
    public let info = ModInfo(
        id: "timer",
        name: "Timer",
        summary: "Countdowns from the menu bar, with a chip in the open island and a banner when time's up.",
        symbol: "timer"
    )

    private(set) var countdown: CountdownTimer?

    @ObservationIgnored private let wakeTimer = MainRunLoopTimer()
    @ObservationIgnored private weak var host: (any ModHost)?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public init() {}

    public func start(host: any ModHost) {
        self.host = host
    }

    public func stop() {
        cancel()
        host = nil
    }

    // MARK: Slots

    public func panelChips(_ context: ModContext) -> AnyView? {
        guard let countdown else { return nil }
        return AnyView(
            TimerChip(countdown: countdown, accent: context.accent) { [weak self] in
                self?.cancel()
            })
    }

    public func menuItems() -> [ModMenuItem] {
        var children = CountdownTimer.presets.map { duration in
            ModMenuItem(CountdownTimer.label(for: duration)) { [weak self] in
                self?.begin(duration)
            }
        }
        if countdown != nil {
            children.append(.separator)
            children.append(ModMenuItem("Stop Timer") { [weak self] in self?.cancel() })
        }
        return [ModMenuItem(countdown != nil ? "Timer (running)" : "Timer", children: children)]
    }

    // MARK: Countdown

    func begin(_ duration: TimeInterval) {
        let timer = CountdownTimer(duration: duration, now: now)
        withAnimation(NotchStyle.content) { countdown = timer }
        wakeTimer.schedule(interval: max(timer.end - now, 0.1), repeats: false, tolerance: 0.05) { [weak self] in
            self?.finish()
        }
    }

    func cancel() {
        wakeTimer.invalidate()
        guard countdown != nil else { return }
        withAnimation(NotchStyle.content) { countdown = nil }
    }

    private func finish() {
        guard let timer = countdown else { return }
        withAnimation(NotchStyle.content) { countdown = nil }
        NSSound(named: "Glass")?.play()
        host?.post(.timerFinished(label: CountdownTimer.label(for: timer.duration)))
    }
}

/// Remaining time; highlighted for the last ten seconds.
struct TimerChip: View {
    let countdown: CountdownTimer
    let accent: Color
    let stop: () -> Void

    var body: some View {
        Button(action: stop) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let left = countdown.remaining(at: ProcessInfo.processInfo.systemUptime)
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                        .font(.system(size: 8, weight: .bold))
                        .accessibilityHidden(true)
                    Text(CountdownTimer.format(left))
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(GlassCapsule(highlighted: left <= 10, tint: accent))
                .accessibilityValue(CountdownTimer.format(left))
            }
        }
        .buttonStyle(PressableButtonStyle())
        .help("Stop the timer")
        .accessibilityLabel("Stop the timer")
        .transition(.scale(scale: 0.8, anchor: .topLeading).combined(with: .opacity))
    }
}

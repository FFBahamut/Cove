import AppKit
import CoveCore
import CoveKit
import CoveModCalendarCore
import Observation
import SwiftUI

/// Calendar: the next event in the coming 12 hours as a chip in the open
/// island; click it to join the call or open Calendar. Off by default:
/// switching it on is when macOS asks for Calendar access.
@MainActor
@Observable
public final class CalendarMod: CoveMod {
    public let info = ModInfo(
        id: "calendar",
        name: "Calendar",
        summary: "Your next event as a chip in the open island. Click it to join the call.",
        symbol: "calendar",
        permissions: [.calendars],
        enabledByDefault: false,
        enabledKey: "Cove.calendar"
    )

    private(set) var upcoming: UpcomingEvent?
    private(set) var note = ""

    @ObservationIgnored private let calendar = CalendarService()
    @ObservationIgnored private var isRunning = false

    public init() {}

    public func start(host: any ModHost) {
        isRunning = true
        calendar.onChange = { [weak self] event in
            withAnimation(NotchStyle.content) { self?.upcoming = event }
        }
        calendar.enable { [weak self] _ in
            self?.updateNote()
        }
        updateNote()
    }

    public func stop() {
        isRunning = false
        calendar.disable()
        calendar.onChange = nil
        upcoming = nil
        updateNote()
    }

    public func panelChips(_ context: ModContext) -> AnyView? {
        guard let event = upcoming else { return nil }
        let calendar = calendar
        return AnyView(
            EventChip(event: event, accent: context.accent) {
                calendar.open(event)
            })
    }

    public func settingsView() -> AnyView? {
        AnyView(CalendarSettingsView(mod: self))
    }

    /// The island opened: re-read so the chip is current.
    public func islandStateChanged(_ state: NotchState, previous: NotchState) {
        if isRunning && state.isExpanded && !previous.isExpanded {
            calendar.refreshIfStale()
        }
    }

    public func refreshPermissions() {
        updateNote()
    }

    private func updateNote() {
        switch CalendarService.authorization {
        case .denied:
            note = "Calendar access is off for Cove (System Settings › Privacy & Security › Calendars)."
        case .unknown:
            note = "macOS asks for access the first time."
        case .granted:
            note = isRunning ? "Shows the next event in the next 12 hours." : ""
        }
    }
}

/// Colour dot, title, "in 12 min", and a camera when there's a call link.
struct EventChip: View {
    let event: UpcomingEvent
    let accent: Color
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            TimelineView(.everyMinute) { context in
                if let countdown = event.countdown(at: context.date) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color(red: event.color.red, green: event.color.green, blue: event.color.blue))
                            .frame(width: 6, height: 6)
                        Text(event.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 130, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(countdown)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .fixedSize()
                        if event.callURL != nil {
                            Image(systemName: "video.fill")
                                .font(.system(size: 8, weight: .bold))
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(GlassCapsule(highlighted: event.isImminent(at: context.date), tint: accent))
                }
            }
        }
        .buttonStyle(PressableButtonStyle())
        .help(event.callURL != nil ? "Join the call" : "Open in Calendar")
        .accessibilityHint(event.callURL != nil ? "Join the call" : "Open in Calendar")
        .transition(.scale(scale: 0.8, anchor: .topLeading).combined(with: .opacity))
    }
}

/// Settings › Mods › Calendar: the access status.
struct CalendarSettingsView: View {
    let mod: CalendarMod

    var body: some View {
        if !mod.note.isEmpty {
            Text(mod.note)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

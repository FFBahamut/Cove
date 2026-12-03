import AppKit
import CoveCore
import CoveKit
import CoveModCalendarCore
import EventKit

/// Next calendar event for the open island's chip. Off until the user turns
/// it on in Settings (that's when macOS asks for Calendar access). Reads the
/// next 12 hours from the local event store, which already holds every
/// account set up in Calendar.app; re-reads when the store changes and once a
/// minute while the island is open (the countdown text itself is computed by
/// the view).
@MainActor
final class CalendarService {
    enum Access: Equatable {
        case unknown
        case granted
        case denied
    }

    /// New next event (or nil).
    var onChange: ((UpcomingEvent?) -> Void)?

    private let store = EKEventStore()
    private(set) var access: Access = .unknown
    private(set) var isEnabled = false
    private(set) var next: UpcomingEvent?
    private var changeObserver: (any NSObjectProtocol)?
    private let refreshTimer = MainRunLoopTimer()

    static var authorization: Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .unknown
        default: return .denied
        }
    }

    /// Turns the chip on (asking for access the first time). `completion`
    /// gets the outcome on the main thread.
    func enable(completion: @escaping @MainActor @Sendable (Access) -> Void) {
        let current = Self.authorization
        guard current == .unknown else {
            access = current
            if current == .granted { start() }
            completion(current)
            return
        }
        store.requestFullAccessToEvents { @Sendable [weak self] granted, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.access = granted ? .granted : .denied
                if granted { self.start() }
                completion(self.access)
            }
        }
    }

    func disable() {
        isEnabled = false
        refreshTimer.invalidate()
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
            self.changeObserver = nil
        }
        publish(nil)
    }

    private func start() {
        guard !isEnabled else { return }
        isEnabled = true
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
        // Moves past ended events even when nothing in the store changes.
        refreshTimer.schedule(interval: 60, tolerance: 10) { [weak self] in
            self?.refresh()
        }
    }

    /// When `refresh` last read the store (system uptime).
    private var lastRefresh: TimeInterval = -.infinity

    /// Opening the island: re-read only if the last read is over 30 s old.
    /// The store query runs on the main thread, and the 60 s timer and the
    /// change notification already keep it current; reading it on every
    /// open made opening and closing quickly stutter.
    func refreshIfStale() {
        guard ProcessInfo.processInfo.systemUptime - lastRefresh > 30 else { return }
        refresh()
    }

    func refresh() {
        lastRefresh = ProcessInfo.processInfo.systemUptime
        guard isEnabled, Self.authorization == .granted else {
            publish(nil)
            return
        }
        let now = Date()
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-6 * 3600),
            end: now.addingTimeInterval(12 * 3600), calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && !Self.declined($0) }
            .map(Self.upcoming(from:))
        publish(UpcomingEvent.next(in: events, now: now))
    }

    private func publish(_ event: UpcomingEvent?) {
        guard event != next else { return }
        next = event
        onChange?(event)
    }

    /// Opens the call link, else Calendar.
    func open(_ event: UpcomingEvent) {
        if let url = event.callURL {
            NSWorkspace.shared.open(url)
            return
        }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private static func declined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    private static func upcoming(from event: EKEvent) -> UpcomingEvent {
        var color = RGBAColor(0.4, 0.7, 1)
        if let cgColor = event.calendar?.cgColor,
            let rgb = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB)
        {
            color = RGBAColor(Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent))
        }
        let link =
            event.url.flatMap { UpcomingEvent.callURL(in: $0.absoluteString) }
            ?? UpcomingEvent.callURL(in: event.location)
            ?? UpcomingEvent.callURL(in: event.notes)
        return UpcomingEvent(
            title: event.title ?? "", start: event.startDate, end: event.endDate,
            color: color, callURL: link)
    }
}

import AppKit
import Observation
import SwiftUI

/// Observable snapshot of permission / feature status for the window.
@MainActor
@Observable
final class PermissionsStatusModel {
    var audioAccessGranted = false
    var accessibilityGranted = false
    var captureStatusLabel = ""
    var captureRunning = false
    var testSignalEnabled = false
    var launchAtLogin: LaunchAtLoginState = .disabled
    var hotKeyRegistered = false
    var mediaRemoteAvailable = false

    @ObservationIgnored var requestAudioAccess: @MainActor () -> Void = {}
    @ObservationIgnored var openAccessibility: @MainActor () -> Void = {}
    @ObservationIgnored var retryCapture: @MainActor () -> Void = {}
    @ObservationIgnored var enableTestSignal: @MainActor () -> Void = {}
    @ObservationIgnored var relaunch: @MainActor () -> Void = {}
    @ObservationIgnored var resetAudioAccess: @MainActor () -> Void = {}
    /// Progress / result of the last permission reset, if any.
    var resetMessage: String?
    @ObservationIgnored var close: @MainActor () -> Void = {}
}

struct PermissionsView: View {
    let status: PermissionsStatusModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(red: 0, green: 0.898, blue: 1))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cove Permissions")
                        .font(.title2.weight(.semibold))
                    Text("Cove keeps running with missing permissions — features degrade gracefully.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            PermissionRow(
                title: CaptureBackend.permissionName,
                detail: CaptureBackend.usesTap
                    ? "Lets the visualizer hear what your Mac plays. Nothing is recorded or stored."
                    : "Required for live system audio (ScreenCaptureKit). No video is recorded or stored.",
                granted: status.audioAccessGranted,
                required: true,
                actionTitle: status.audioAccessGranted ? nil : "Grant Access…",
                action: status.requestAudioAccess
            )

            PermissionRow(
                title: "Accessibility (optional)",
                detail: "Only used as a fallback to send media keys if MediaRemote is unavailable.",
                granted: status.accessibilityGranted,
                required: false,
                actionTitle: status.accessibilityGranted ? nil : "Open Settings…",
                action: status.openAccessibility
            )

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                StatusLine(
                    label: "Audio source",
                    value: status.testSignalEnabled ? "Simulated test signal" : status.captureStatusLabel,
                    ok: status.captureRunning || status.testSignalEnabled)
                StatusLine(
                    label: "Global hotkey ⌥N",
                    value: status.hotKeyRegistered ? "Registered" : "Unavailable (in use by another app)",
                    ok: status.hotKeyRegistered)
                StatusLine(
                    label: "Media controls", value: status.mediaRemoteAvailable ? "MediaRemote" : "Media-key fallback",
                    ok: status.mediaRemoteAvailable || status.accessibilityGranted)
                StatusLine(
                    label: "Launch at login", value: status.launchAtLogin.label,
                    ok: status.launchAtLogin == .enabled)
            }

            if !status.captureRunning && !status.testSignalEnabled {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        CaptureBackend.usesTap
                            ? "Switched on but still no audio? Make sure Cove is on under \"System Audio Recording Only\" in System Settings > Privacy & Security > Screen & System Audio Recording. Reset clears Cove's entry and shows the Allow prompt again."
                            : "Switched on but still no audio? macOS applies a new grant only after a relaunch. If Relaunch doesn't help, the switch in System Settings probably belongs to an older build of Cove (each rebuild gets a new signature). Reset clears it so you can grant this build."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("Reset Permission…") { status.resetAudioAccess() }
                        if let message = status.resetMessage {
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            HStack {
                Button("Use Simulated Signal") { status.enableTestSignal() }
                    .disabled(status.testSignalEnabled)
                Button("Retry Audio") { status.retryCapture() }
                Button("Relaunch") { status.relaunch() }
                Spacer()
                Button("Done") { status.close() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let required: Bool
    let actionTitle: String?
    let action: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(
                systemName: granted
                    ? "checkmark.circle.fill" : (required ? "exclamationmark.triangle.fill" : "minus.circle")
            )
            .font(.system(size: 18))
            .foregroundStyle(granted ? Color.green : (required ? Color.orange : Color.secondary))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let actionTitle {
                Button(actionTitle) { action() }
            } else {
                Text("Granted").foregroundStyle(.green).font(.callout.weight(.medium))
            }
        }
    }
}

private struct StatusLine: View {
    let label: String
    let value: String
    let ok: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(ok ? Color.green : Color.orange).frame(width: 7, height: 7)
            Text(label).font(.callout.weight(.medium))
            Spacer()
            Text(value).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// Hosts `PermissionsView` in a regular titled window. Because Cove is
/// an `LSUIElement` agent, the app is activated explicitly when shown.
@MainActor
final class PermissionsWindowController: NSObject, NSWindowDelegate {
    let status = PermissionsStatusModel()
    private var window: NSWindow?
    private let refreshTimer = MainRunLoopTimer()
    var onRefreshRequested: (() -> Void)?

    func show() {
        onRefreshRequested?()
        if window == nil {
            let hosting = NSHostingView(rootView: PermissionsView(status: status))
            let newWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            newWindow.title = "Cove Permissions"
            newWindow.titlebarAppearsTransparent = true
            newWindow.isReleasedWhenClosed = false
            newWindow.contentView = hosting
            newWindow.setContentSize(hosting.fittingSize)
            newWindow.center()
            newWindow.delegate = self
            window = newWindow
        }
        // Since macOS 14 activation is cooperative: a click in the
        // non-activating overlay doesn't make the frontmost app yield, so
        // activate() can be ignored and the window would open behind it.
        // orderFrontRegardless puts it on top either way.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        // Poll while visible so granting in System Settings is reflected live.
        refreshTimer.schedule(interval: 1.0, tolerance: 0.2) { [weak self] in
            self?.onRefreshRequested?()
        }
    }

    func close() {
        window?.close()
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func windowWillClose(_ notification: Notification) {
        refreshTimer.invalidate()
    }
}

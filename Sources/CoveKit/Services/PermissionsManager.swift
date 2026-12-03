import AppKit
import ApplicationServices
import CoreGraphics

/// Read-only permission probes (none of them prompt) plus helpers that open
/// the right System Settings pane. Cove never crashes or blocks when a
/// permission is missing - features degrade and the UI says why.
@MainActor
enum PermissionsManager {
    enum Pane {
        /// "Screen & System Audio Recording": both lists live on this page.
        case screenRecording
        case accessibility

        var url: URL? {
            switch self {
            case .screenRecording:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            case .accessibility:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            }
        }
    }

    /// The permission system audio needs on this Mac: System Audio
    /// Recording for the Core Audio tap (checked live), or Screen Recording
    /// for ScreenCaptureKit (cached per process, can lag until relaunch).
    static var audioAccessGranted: Bool {
        guard CaptureBackend.usesTap else { return CGPreflightScreenCaptureAccess() }
        // `.unknown`: TCC's lookup isn't available, so the tap asks by
        // itself on start - don't show "No Permission" for that.
        switch SystemAudioPermission.current {
        case .granted, .unknown: return true
        case .denied, .undetermined: return false
        }
    }

    /// Accessibility (optional: only used for the media-key fallback).
    static var accessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    /// Shows macOS's prompt if the user hasn't answered yet; otherwise opens
    /// the Settings page with the switch. `completion` gets whether access is
    /// granted now (Screen Recording: only after a relaunch, so false).
    static func requestAudioAccess(completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard CaptureBackend.usesTap else {
            if !CGRequestScreenCaptureAccess() { open(.screenRecording) }
            completion(false)
            return
        }
        switch SystemAudioPermission.current {
        case .granted:
            completion(true)
        case .undetermined, .unknown:
            Task {
                let granted = await SystemAudioPermission.request()
                completion(granted)
            }
        case .denied:
            open(.screenRecording)
            completion(false)
        }
    }

    static var bundleIdentifier: String { Bundle.main.bundleIdentifier ?? "com.cove.app" }

    /// Removes Cove's entry for the audio permission (`tccutil reset`; no
    /// admin rights needed for an app's own entry), so the next request
    /// prompts for this exact build. `completion` runs on the main actor.
    static func resetAudioAccess(completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", CaptureBackend.tccService, bundleIdentifier]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { @Sendable finished in
            let succeeded = finished.terminationStatus == 0
            Task { @MainActor in completion(succeeded) }
        }
        do {
            try process.run()
        } catch {
            completion(false)
        }
    }

    static func open(_ pane: Pane) {
        guard let url = pane.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// macOS only re-evaluates Screen Recording for a fresh process, so after
    /// granting it the app offers to relaunch itself (no shell subprocess).
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let bundleURL = Bundle.main.bundleURL
        // Explicitly @Sendable: AppKit calls this on a background queue, so it
        // must not inherit main-actor isolation from this context.
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { @Sendable _, error in
            guard error == nil else { return }
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

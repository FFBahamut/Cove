import CoreGraphics
import CoveCore
import Foundation
import Security

/// Step-by-step check of the system-audio chain, written as a plain-text
/// report: how Cove is signed and launched (what macOS ties permissions
/// to), what the permission checks say, and whether each capture backend
/// (Core Audio tap, then ScreenCaptureKit) actually delivers sound.
///
/// Run from the menu (Audio Diagnostics...) or `open -n -W Cove.app --args
/// --diagnose`. Diagnostic code, not the real-time path: it may lock and
/// allocate.
enum CaptureDiagnostics {
    static var reportURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Cove/diagnostics.txt")
    }

    struct Result: Sendable {
        let report: String
        /// One line for the alert.
        let verdict: String
        /// macOS delivered audio and Cove's own capture path received it.
        let captureWorks: Bool
    }

    /// - Parameter appStatus: the running app's capture status, if any.
    static func run(appStatus: String?) async -> Result {
        var lines: [String] = []
        func add(_ line: String) { lines.append(line) }

        let info = Bundle.main.infoDictionary ?? [:]
        add("Cove audio diagnostics, \(Date())")
        add("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(architecture)")
        add(
            "Cove \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        )
        add("Audio source: \(CaptureBackend.displayName)")
        add("")

        add("[1] Identity (macOS ties permissions to this)")
        add("    App: \(Bundle.main.bundleURL.path)")
        add("    Bundle ID: \(Bundle.main.bundleIdentifier ?? "none")")
        let signature = signatureSummary()
        add("    Signature: \(signature.description)")
        let parent = getppid()
        let launchedByLaunchd = parent == 1
        add(
            "    Launched by: \(launchedByLaunchd ? "launchd (Finder / open), good" : "process \(parent), probably a Terminal; macOS then checks the Terminal's permission, not Cove's")"
        )
        add("")

        add("[2] Permissions")
        let systemAudio = SystemAudioPermission.current
        if CaptureBackend.usesTap {
            add("    System Audio Recording: \(systemAudio)")
        }
        let preflight = CGPreflightScreenCaptureAccess()
        add(
            "    Screen Recording: \(preflight ? "granted" : "not granted")\(CaptureBackend.usesTap ? " (only needed as a fallback)" : "")"
        )
        if let appStatus { add("    Cove's capture right now: \(appStatus)") }
        add("")

        add("[3] Output")
        let devices = OutputActivityMonitor.outputDevices()
        let playing = OutputActivityMonitor.isSomethingPlaying()
        add("    \(devices.count) output device(s), default: \(OutputActivityMonitor.defaultOutputUID() ?? "none")")
        add("    Another app playing audio: \(playing ? "yes" : "no")")
        add("")

        var tap = Probe.notRun
        if #available(macOS 14.2, *) {
            add("[4] Core Audio tap (3 s; play something now)")
            tap = await Probe.record(seconds: 3) { ring in
                CoreAudioTapCapture(ring: ring) {}
            }
            tap.describe(into: &lines)
            add("")
        }

        var screen = Probe.notRun
        if !tap.heard {
            add("[5] ScreenCaptureKit (2 s)")
            screen = await Probe.record(seconds: 2) { ring in
                SystemAudioCapture(ring: ring) { _, _ in }
            }
            screen.describe(into: &lines)
            add("")
        }

        let works = tap.heard || screen.heard
        let tapPermissionDenied = tap.status == .permissionDenied || systemAudio == .denied
        let tapReady = tap.status == .running || tap.status == .standby
        let tapRunningWithSamples = tap.status == .running && tap.samples > 0
        let tapFailureReason: String?
        if case .failed(let reason) = tap.status {
            tapFailureReason = reason
        } else {
            tapFailureReason = nil
        }
        let verdict = makeVerdict(
            launchedByLaunchd: launchedByLaunchd,
            tapHeard: tap.heard,
            screenHeard: screen.heard,
            permissionDenied: tapPermissionDenied,
            tapReady: tapReady,
            tapRunningWithSamples: tapRunningWithSamples,
            tapFailureReason: tapFailureReason,
            playing: playing)
        add("Verdict: \(verdict)")
        add("Report: \(reportURL.path)")

        let report = lines.joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(
            at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? report.write(to: reportURL, atomically: true, encoding: .utf8)
        return Result(report: report, verdict: verdict, captureWorks: works && launchedByLaunchd)
    }

    static func makeVerdict(
        launchedByLaunchd: Bool,
        tapHeard: Bool,
        screenHeard: Bool,
        permissionDenied: Bool,
        tapReady: Bool,
        tapRunningWithSamples: Bool,
        tapFailureReason: String?,
        playing: Bool
    ) -> String {
        if !launchedByLaunchd {
            return
                "Launched from a Terminal, so macOS checked the Terminal's permission. Run Diagnostics from Cove's menu instead."
        }
        if tapHeard || screenHeard {
            return
                "Everything works: audio reaches Cove\(tapHeard ? " through the Core Audio tap" : " through ScreenCaptureKit")."
        }
        if permissionDenied {
            return
                "System Audio Recording is off for Cove. Open System Settings > Privacy & Security > Screen & System Audio Recording and switch Cove on under \"System Audio Recording Only\" (or use Reset Permission in Cove's Permissions window)."
        }
        if !playing && tapReady {
            return "Capture is ready, but nothing was playing during the test. Run it again while music plays."
        }
        if tapRunningWithSamples {
            return
                "The tap runs but only hears silence while audio plays. That usually means macOS is withholding access: switch Cove off and on under \"System Audio Recording Only\", then try again."
        }
        if let tapFailureReason {
            return "The Core Audio tap failed (\(tapFailureReason)). Please send this report."
        }
        return "No audio reached Cove. Please send this report."
    }

    // MARK: - Helpers

    private static var architecture: String {
        #if arch(arm64)
            return "arm64"
        #elseif arch(x86_64)
            return "x86_64"
        #else
            return "unknown arch"
        #endif
    }

    private struct Signature {
        let description: String
        let isAdHoc: Bool
    }

    private static func signatureSummary() -> Signature {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
            let dictionary = info as? [String: Any]
        else {
            return Signature(description: "unreadable", isAdHoc: false)
        }
        let flags = (dictionary[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        // kSecCodeSignatureAdhoc
        let adHoc = flags & 0x2 != 0
        let cdhash =
            (dictionary[kSecCodeInfoUnique as String] as? Data)?
            .prefix(8).map { String(format: "%02x", $0) }.joined() ?? "?"
        if adHoc {
            return Signature(
                description:
                    "ad-hoc (cdhash \(cdhash)...). Every rebuild looks like a new app to the permission system.",
                isAdHoc: true)
        }
        var signer = "unknown certificate"
        if let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate],
            let leaf = certificates.first,
            let summary = SecCertificateCopySubjectSummary(leaf) as String?
        {
            signer = summary
        }
        return Signature(description: "\(signer) (stable across rebuilds)", isAdHoc: false)
    }
}

/// Runs one capture backend for a few seconds through a private ring and
/// measures what arrived (after Cove's own downmix and resampling).
private struct Probe {
    var status: AudioCaptureStatus?
    var samples = 0
    var peak: Float = 0

    static let notRun = Probe()

    /// Real sound, not just a running stream (digital silence is exactly 0).
    var heard: Bool { status == .running && peak > 0.0005 }

    static func record(seconds: Double, make: (SPSCRingBuffer) -> any AudioCaptureBackend) async -> Probe {
        let ring = SPSCRingBuffer(minimumCapacity: SystemAudioCapture.sampleRate * 8)
        let capture = make(ring)
        var probe = Probe()
        let status = await capture.start(skipPreflight: true)
        probe.status = status
        guard status == .running else { return probe }
        try? await Task.sleep(for: .seconds(seconds))
        await capture.stop()
        probe.samples = ring.availableToRead + ring.droppedSampleCount
        var chunk = [Float](repeating: 0, count: 4_096)
        while true {
            let read = chunk.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: $0.count) }
            if read == 0 { break }
            for index in 0..<read { probe.peak = max(probe.peak, abs(chunk[index])) }
        }
        return probe
    }

    func describe(into lines: inout [String]) {
        guard let status else { return }
        lines.append("    Start: \(status.label)")
        guard status == .running else { return }
        lines.append("    Samples received (48 kHz mono): \(samples)")
        lines.append("    Peak level: \(String(format: "%.4f", peak))\(heard ? "" : "  (silence)")")
    }
}

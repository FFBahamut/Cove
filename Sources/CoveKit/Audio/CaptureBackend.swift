import CoreAudio
import Darwin
import Foundation

/// Which system-audio source this Mac uses, and what its permission is
/// called in System Settings.
enum CaptureBackend {
    /// Core Audio taps (macOS 14.2+) need only "System Audio Recording";
    /// older systems fall back to ScreenCaptureKit and Screen Recording.
    static var usesTap: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    static var permissionName: String { usesTap ? "System Audio Recording" : "Screen Recording" }

    /// `tccutil` service name for that permission.
    static var tccService: String { usesTap ? "AudioCapture" : "ScreenCapture" }

    static var displayName: String { usesTap ? "Core Audio tap" : "ScreenCaptureKit" }
}

/// The "System Audio Recording" permission (TCC service
/// kTCCServiceAudioCapture) that Core Audio taps need. macOS has no public
/// call to check or request it, so this looks up TCC.framework's two
/// functions at run time. If they can't be found the state is `.unknown`
/// and starting the tap asks by itself.
enum SystemAudioPermission: Sendable, Equatable {
    case granted
    case denied
    case undetermined
    case unknown

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request =
        @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let frameworkPath = "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC"

    private static func function<T>(_ name: String, as type: T.Type) -> T? {
        // dlopen is reference counted and the framework stays loaded; never closed.
        guard let handle = dlopen(frameworkPath, RTLD_NOW), let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    /// Live (not cached): reflects a switch flipped in System Settings
    /// right away.
    static var current: SystemAudioPermission {
        guard let preflight = function("TCCAccessPreflight", as: Preflight.self) else { return .unknown }
        switch preflight("kTCCServiceAudioCapture" as CFString, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .undetermined
        }
    }

    /// Shows macOS's Allow prompt if the user hasn't answered yet; returns
    /// whether access is granted. With the lookup unavailable it returns
    /// true and lets the tap ask.
    static func request() async -> Bool {
        guard let request = function("TCCAccessRequest", as: Request.self) else { return true }
        return await withCheckedContinuation { continuation in
            request("kTCCServiceAudioCapture" as CFString, nil) { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}

/// Tries the tap first and, if it fails for a reason other than
/// permission, ScreenCaptureKit (which only works if Screen Recording was
/// granted). Calls are serialized by the pipeline, like any backend.
final class FallbackCapture: AudioCaptureBackend, @unchecked Sendable {
    private let primary: any AudioCaptureBackend
    private let secondary: any AudioCaptureBackend
    private var active: (any AudioCaptureBackend)?

    init(primary: any AudioCaptureBackend, secondary: any AudioCaptureBackend) {
        self.primary = primary
        self.secondary = secondary
    }

    func start(skipPreflight: Bool, excluding processes: [AudioObjectID]) async -> AudioCaptureStatus {
        if let active { return await active.start(skipPreflight: skipPreflight, excluding: processes) }
        let first = await primary.start(skipPreflight: skipPreflight, excluding: processes)
        if first == .running {
            active = primary
            return first
        }
        guard case .failed = first else { return first }
        let second = await secondary.start(skipPreflight: skipPreflight, excluding: processes)
        if second == .running {
            active = secondary
            return second
        }
        return first
    }

    func stop() async {
        await active?.stop()
        active = nil
    }

    func releaseIfCurrent(_ identity: ObjectIdentifier) async -> Bool {
        guard let active, await active.releaseIfCurrent(identity) else { return false }
        self.active = nil
        return true
    }
}

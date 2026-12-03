import AppKit
import ApplicationServices
import CoveCore
import Foundation

/// Media transport commands.
enum MediaCommand: UInt32, CaseIterable, Sendable {
    // Values are MediaRemote's MRMediaRemoteCommand constants.
    case togglePlayPause = 2
    case nextTrack = 4
    case previousTrack = 5

    /// NX_KEYTYPE_* codes from IOKit/hidsystem/ev_keymap.h.
    var mediaKeyCode: Int {
        switch self {
        case .togglePlayPause: return 16  // NX_KEYTYPE_PLAY
        case .nextTrack: return 17  // NX_KEYTYPE_NEXT
        case .previousTrack: return 18  // NX_KEYTYPE_PREVIOUS
        }
    }
}

/// Lazily resolved bridge to `MRMediaRemoteSendCommand` in the system
/// MediaRemote framework (dlopen/dlsym, so the app still launches and links
/// even if Apple removes or restricts the symbol).
final class MediaRemoteBridge: @unchecked Sendable {
    private typealias SendCommandFunction = @convention(c) (UInt32, UnsafeRawPointer?) -> UInt8

    // Immutable after init -> safe to share.
    private let handle: UnsafeMutableRawPointer?
    private let sendCommand: SendCommandFunction?

    init() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        let handle = dlopen(path, RTLD_LAZY)
        self.handle = handle
        if let handle, let symbol = dlsym(handle, "MRMediaRemoteSendCommand") {
            sendCommand = unsafeBitCast(symbol, to: SendCommandFunction.self)
        } else {
            sendCommand = nil
        }
    }

    deinit {
        if let handle { dlclose(handle) }
    }

    var isAvailable: Bool { sendCommand != nil }

    func send(_ command: MediaCommand) -> Bool {
        guard let sendCommand else { return false }
        return sendCommand(command.rawValue, nil) != 0
    }
}

/// Play/pause/next/previous for whatever app owns "Now Playing".
///
/// Strategy (no AppleScript -> no Automation prompts):
/// 1. MediaRemote `MRMediaRemoteSendCommand` (no permission needed).
/// 2. Fallback: synthesize the hardware media key (NX_SYSDEFINED, subtype 8).
///    Posting HID events requires Accessibility; without it the call is a
///    harmless no-op and the menu's permission panel explains why.
@MainActor
final class MediaController {
    private let bridge = MediaRemoteBridge()

    var usesMediaRemote: Bool { bridge.isAvailable }

    func send(_ command: MediaCommand) {
        if bridge.send(command) { return }
        postMediaKey(command.mediaKeyCode)
    }

    private func postMediaKey(_ keyCode: Int) {
        guard AXIsProcessTrusted() else { return }
        for isKeyDown in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: isKeyDown ? 0xA00 : 0xB00)
            let data1 = (keyCode << 16) | ((isKeyDown ? 0xA : 0xB) << 8)
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

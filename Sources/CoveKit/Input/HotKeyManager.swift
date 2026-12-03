import AppKit
import Carbon.HIToolbox
import CoveCore

/// Global Option-N hot key via Carbon `RegisterEventHotKey`.
///
/// Unlike `NSEvent.addGlobalMonitorForEvents(matching: .keyDown)`, Carbon hot
/// keys need no Accessibility / Input Monitoring permission, and they
/// swallow the key combo so it is not typed into the frontmost app.
@MainActor
final class HotKeyManager {
    var onTrigger: (() -> Void)?

    private let cleanup = MainActorCleanupBag()
    private(set) var isRegistered = false

    /// 'COVE'
    private static let signature: OSType = 0x434F_5645
    private static let hotKeyIdentifier: UInt32 = 1

    /// Registers Option-N. Returns false (and leaves the app fully functional) if
    /// another app already owns the combination.
    @discardableResult
    func register() -> Bool {
        guard !isRegistered else { return true }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            coveHotKeyHandler,
            1,
            &eventType,
            context,
            &handlerRef
        )
        guard installStatus == OSStatus(noErr), let handler = handlerRef else { return false }

        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIdentifier)
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_N),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == OSStatus(noErr), let hotKey = hotKeyRef else {
            RemoveEventHandler(handler)
            return false
        }

        // Carbon refs are opaque handles used only on the main thread.
        let refs = UncheckedSendable((handler: handler, hotKey: hotKey))
        cleanup.add {
            UnregisterEventHotKey(refs.value.hotKey)
            RemoveEventHandler(refs.value.handler)
        }
        isRegistered = true
        return true
    }

    func unregister() {
        cleanup.drain()
        isRegistered = false
    }

    fileprivate func handleHotKey(_ event: EventRef?) {
        guard let event else { return }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == OSStatus(noErr),
            hotKeyID.signature == Self.signature,
            hotKeyID.id == Self.hotKeyIdentifier
        else { return }
        onTrigger?()
    }
}

/// C-convention Carbon callback (a global function so it captures nothing).
/// Carbon dispatches application-target events on the main thread.
private func coveHotKeyHandler(
    _ callRef: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return OSStatus(eventNotHandledErr) }
    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    let unsafeEvent = UncheckedSendable(event)
    MainActor.assumeIsolated {
        manager.handleHotKey(unsafeEvent.value)
    }
    return OSStatus(noErr)
}

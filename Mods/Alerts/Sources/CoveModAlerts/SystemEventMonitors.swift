import AppKit
import AudioToolbox
import CoreAudio
import CoveCore
import CoveKit
import CoveModAlertsCore
import IOKit.ps

// MARK: - Output volume and device

/// Watches the default output device: its volume / mute (for the volume
/// banner) and which device it is (for "AirPods connected"). Event-driven
/// Core Audio listeners on the main queue, no polling, no permission.
@MainActor
final class OutputVolumeMonitor {
    /// New volume (0...1) and mute state.
    var onVolumeChange: ((Float, Bool) -> Void)?
    /// A different device became the default output: its name, and whether
    /// it looks like headphones (Bluetooth, or a headphone data source).
    var onDeviceChange: ((String, Bool) -> Void)?

    private var listener: AudioObjectPropertyListenerBlock?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var lastVolume: Float?
    private var lastMuted: Bool?
    private(set) var isRunning = false

    private static let volumeSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute,
    ]

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let block: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, addresses in
            let selector = addresses.pointee.mSelector
            MainActor.assumeIsolated {
                self?.handle(selector)
            }
        }
        listener = block
        var defaultAddress = Self.address(
            kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, block)
        attach(to: Self.defaultOutputDevice(), announce: false)
    }

    func stop() {
        guard isRunning, let block = listener else { return }
        var defaultAddress = Self.address(
            kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, block)
        detach()
        listener = nil
        isRunning = false
    }

    private func handle(_ selector: AudioObjectPropertySelector) {
        guard isRunning else { return }
        if selector == kAudioHardwarePropertyDefaultOutputDevice {
            attach(to: Self.defaultOutputDevice(), announce: true)
        } else {
            readVolume(report: true)
        }
    }

    private func attach(to newDevice: AudioObjectID, announce: Bool) {
        guard newDevice != device else { return }
        detach()
        device = newDevice
        guard newDevice != kAudioObjectUnknown, let block = listener else { return }
        for selector in Self.volumeSelectors {
            var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
            if AudioObjectHasProperty(newDevice, &address) {
                AudioObjectAddPropertyListenerBlock(newDevice, &address, DispatchQueue.main, block)
            }
        }
        // A new device's volume isn't a "change" the user made.
        readVolume(report: false)
        if announce, let name = Self.name(of: newDevice) {
            onDeviceChange?(name, Self.isHeadphones(newDevice))
        }
    }

    private func detach() {
        guard device != kAudioObjectUnknown, let block = listener else {
            device = AudioObjectID(kAudioObjectUnknown)
            return
        }
        for selector in Self.volumeSelectors {
            var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
            AudioObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
        }
        device = AudioObjectID(kAudioObjectUnknown)
    }

    private func readVolume(report: Bool) {
        guard let volume = SystemVolume.volume() else { return }
        let muted = Self.isMuted(device)
        defer {
            lastVolume = volume
            lastMuted = muted
        }
        guard report, let lastVolume, let lastMuted else { return }
        // Core Audio reports each channel; ignore repeats of the same value.
        guard abs(volume - lastVolume) >= 0.001 || muted != lastMuted else { return }
        onVolumeChange?(volume, muted)
    }

    // MARK: Core Audio reads

    nonisolated private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated static func defaultOutputDevice() -> AudioObjectID {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
                == noErr
        else { return AudioObjectID(kAudioObjectUnknown) }
        return device
    }

    nonisolated static func isMuted(_ device: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &address) else { return false }
        var muted = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr else { return false }
        return muted != 0
    }

    @discardableResult
    nonisolated static func setMuted(_ muted: Bool) -> Bool {
        let device = defaultOutputDevice()
        var address = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        var settable = DarwinBoolean(false)
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &address),
            AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue
        else { return false }
        var value = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    nonisolated static func name(of device: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
        guard device != kAudioObjectUnknown else { return nil }
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &name) { pointer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value = name?.takeRetainedValue() else { return nil }
        let text = value as String
        return text.isEmpty ? nil : text
    }

    nonisolated static func isHeadphones(_ device: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal)
        var transport = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr,
            transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        {
            return true
        }
        // Built-in output with headphones plugged in ('hdpn' data source).
        var sourceAddress = self.address(kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
        var source = UInt32(0)
        var sourceSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(device, &sourceAddress),
            AudioObjectGetPropertyData(device, &sourceAddress, 0, nil, &sourceSize, &source) == noErr
        {
            return source == 0x6864_706E  // 'hdpn'
        }
        return false
    }
}

// MARK: - Display brightness

/// Built-in display brightness through the DisplayServices framework (the
/// one the brightness keys use). It's private, so it's loaded at runtime and
/// everything quietly reports "unavailable" if it's missing; external
/// displays mostly don't support it.
@MainActor
final class DisplayBrightness {
    private typealias GetFunction = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFunction = @convention(c) (UInt32, Float) -> Int32

    private let getter: GetFunction?
    private let setter: SetFunction?

    /// Fires when the brightness moved by itself or from the keys / Control
    /// Center (polled while `startWatching` is on).
    var onChange: ((Float) -> Void)?
    private let pollTimer = MainRunLoopTimer()
    private var lastLevel: Float?
    /// Set right after Cove changed it, so the poll doesn't announce it twice.
    private var ownChangeUntil: TimeInterval = 0

    init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        if let handle = dlopen(path, RTLD_LAZY) {
            getter = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFunction.self) }
            setter = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetFunction.self) }
        } else {
            getter = nil
            setter = nil
        }
    }

    /// The built-in display, else the main one.
    private var display: UInt32 {
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 8)
        if CGGetOnlineDisplayList(8, &displays, &count) == .success {
            for index in 0..<Int(count) where CGDisplayIsBuiltin(displays[index]) != 0 {
                return displays[index]
            }
        }
        return CGMainDisplayID()
    }

    var isAvailable: Bool { level() != nil }

    func level() -> Float? {
        guard let getter else { return nil }
        var value: Float = 0
        guard getter(display, &value) == 0, value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    @discardableResult
    func setLevel(_ value: Float) -> Bool {
        guard let setter, value.isFinite else { return false }
        let clamped = min(max(value, 0), 1)
        guard setter(display, clamped) == 0 else { return false }
        lastLevel = clamped
        ownChangeUntil = ProcessInfo.processInfo.systemUptime + 0.6
        return true
    }

    /// Light polling (3 Hz, a single property read) to notice key presses
    /// when Cove isn't intercepting them. Steps smaller than a key press are
    /// ignored, so auto-brightness drifting doesn't pop the banner.
    func startWatching() {
        guard getter != nil, !pollTimer.isScheduled else { return }
        lastLevel = level()
        pollTimer.schedule(interval: 1.0 / 3, tolerance: 0.08) { [weak self] in
            self?.poll()
        }
    }

    func stopWatching() {
        pollTimer.invalidate()
    }

    private func poll() {
        guard let current = level() else { return }
        defer { lastLevel = current }
        guard let lastLevel, ProcessInfo.processInfo.systemUptime >= ownChangeUntil else { return }
        if abs(current - lastLevel) >= 0.04 {
            onChange?(current)
        }
    }
}

// MARK: - Media keys

/// Optional: takes over the volume and brightness keys so only Cove's banner
/// shows (macOS draws its own overlay for any key it handles itself). Needs
/// Accessibility; without it `start()` returns false and the keys keep
/// working as usual (Cove then just adds its banner next to macOS's).
@MainActor
final class MediaKeyInterceptor {
    /// Return true when the key was handled (the event is then swallowed).
    var onKey: ((MediaKeyPress, _ fine: Bool) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isRunning: Bool { tap != nil }

    /// Starts the event tap (on the main run loop). False if macOS refused
    /// (no Accessibility permission).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1) << 14  // NX_SYSDEFINED
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: mediaKeyTapCallback, userInfo: context)
        else { return false }
        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = runLoopSource
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    /// Called from the C callback (main run loop).
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type.rawValue == 14, let nsEvent = NSEvent(cgEvent: event),
            let press = MediaKeyPress(subtype: Int(nsEvent.subtype.rawValue), data1: nsEvent.data1)
        else { return false }
        let flags = nsEvent.modifierFlags
        let fine = flags.contains(.option) && flags.contains(.shift)
        // Plain Option opens the Sound / Displays settings in macOS: leave it.
        if flags.contains(.option) && !flags.contains(.shift) { return false }
        return onKey?(press, fine) ?? false
    }
}

/// Event-tap callback (C function pointer, no captures). The tap's run-loop
/// source is on the main run loop, so this runs on the main thread.
private func mediaKeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let interceptor = UncheckedSendable(Unmanaged<MediaKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue())
    let unsafeEvent = UncheckedSendable(event)
    let swallow = MainActor.assumeIsolated {
        interceptor.value.handle(type, unsafeEvent.value)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

// MARK: - Battery

enum BatteryInfo {
    /// Charge of the internal battery in percent, nil without one.
    static func percent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in list {
            guard
                let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                let current = description[kIOPSCurrentCapacityKey] as? Int,
                let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            return min(max(Int((Double(current) / Double(maximum) * 100).rounded()), 0), 100)
        }
        return nil
    }
}

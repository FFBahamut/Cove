import AudioToolbox
import CoreAudio
import Foundation

/// Reads / sets the default output device's volume (the same value as the
/// menu-bar volume control) through Core Audio's virtual main volume, which
/// works for single- and multi-channel devices. No permission needed.
/// Returns nil / false for devices without software volume (e.g. some
/// HDMI / USB DACs) - the caller then simply shows no volume chip.
public enum SystemVolume {
    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutputDevice() -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
                == noErr,
            device != kAudioObjectUnknown
        else { return nil }
        return device
    }

    public static func volume() -> Float? {
        guard let device = defaultOutputDevice() else { return nil }
        var address = address(
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, value.isFinite else {
            return nil
        }
        return min(max(value, 0), 1)
    }

    /// Sets the volume (0...1); un-mutes when raising it above zero.
    @discardableResult
    public static func setVolume(_ volume: Float) -> Bool {
        guard volume.isFinite, let device = defaultOutputDevice() else { return false }
        var address = address(
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(device, &address),
            AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue
        else { return false }
        var value = Float32(min(max(volume, 0), 1))
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        guard status == noErr else { return false }
        if value > 0 {
            var muteAddress = self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
            var muted = UInt32(0)
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectHasProperty(device, &muteAddress),
                AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &muted) == noErr, muted != 0
            {
                var unmute = UInt32(0)
                AudioObjectSetPropertyData(device, &muteAddress, 0, nil, size, &unmute)
            }
        }
        return true
    }
}

extension SystemVolume {
    /// Whether the default output is muted (false when it has no mute).
    public static func isMuted() -> Bool {
        guard let device = defaultOutputDevice() else { return false }
        var address = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var muted = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr else { return false }
        return muted != 0
    }

    /// What the volume bar shows: the level, or 0 while muted (nil: this
    /// output has no software volume).
    public static func displayedVolume() -> Float? {
        guard let volume = volume() else { return nil }
        return isMuted() ? 0 : volume
    }

    fileprivate static func defaultDevice() -> AudioObjectID? { defaultOutputDevice() }
    fileprivate static func propertyAddress(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        address(selector, scope: scope)
    }
}

/// Tells the open island when the output volume or mute changes anywhere
/// (volume keys, Control Center, another app), so the volume bar follows
/// in real time. Core Audio listeners on the main queue: nothing runs until
/// something changes, and it's only started while the island is open.
@MainActor
final class VolumeObserver {
    var onChange: (() -> Void)?

    private var listener: AudioObjectPropertyListenerBlock?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private(set) var isRunning = false

    private static let deviceSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute,
    ]

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let block: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, addresses in
            let selector = addresses.pointee.mSelector
            MainActor.assumeIsolated { self?.changed(selector) }
        }
        listener = block
        var defaultAddress = SystemVolume.propertyAddress(
            kAudioHardwarePropertyDefaultOutputDevice,
            scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, block)
        attach(to: SystemVolume.defaultDevice())
    }

    func stop() {
        guard isRunning, let block = listener else { return }
        var defaultAddress = SystemVolume.propertyAddress(
            kAudioHardwarePropertyDefaultOutputDevice,
            scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main, block)
        detach()
        listener = nil
        isRunning = false
    }

    private func changed(_ selector: AudioObjectPropertySelector) {
        guard isRunning else { return }
        if selector == kAudioHardwarePropertyDefaultOutputDevice {
            // Headphones in or out: follow the new device's volume.
            attach(to: SystemVolume.defaultDevice())
        }
        onChange?()
    }

    private func attach(to newDevice: AudioObjectID?) {
        let target = newDevice ?? AudioObjectID(kAudioObjectUnknown)
        guard target != device else { return }
        detach()
        device = target
        guard target != kAudioObjectUnknown, let block = listener else { return }
        for selector in Self.deviceSelectors {
            var address = SystemVolume.propertyAddress(selector, scope: kAudioDevicePropertyScopeOutput)
            if AudioObjectHasProperty(target, &address) {
                AudioObjectAddPropertyListenerBlock(target, &address, DispatchQueue.main, block)
            }
        }
    }

    private func detach() {
        guard device != kAudioObjectUnknown, let block = listener else {
            device = AudioObjectID(kAudioObjectUnknown)
            return
        }
        for selector in Self.deviceSelectors {
            var address = SystemVolume.propertyAddress(selector, scope: kAudioDevicePropertyScopeOutput)
            AudioObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
        }
        device = AudioObjectID(kAudioObjectUnknown)
    }
}

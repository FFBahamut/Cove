import CoreAudio
import CoveCore
import Foundation

/// Event-driven "is anything playing?" signal from Core Audio, used to park
/// and wake the capture stream (`CaptureStandbyPolicy`).
///
/// macOS 14.2+: watches `kAudioProcessPropertyIsRunningOutput` on every
/// audio process except Cove itself. That matters because the Core Audio
/// tap runs the output device too, so "is a device running" would always
/// say yes while Cove listens. Older systems watch
/// `kAudioDevicePropertyDeviceIsRunningSomewhere` on every output device.
/// Either way the list itself is watched for new processes / hot-plugged
/// devices. No polling: listeners fire on the main queue only when something
/// changes. Needs no permission.
///
/// Reports `nil` (unknown -> never standby) if no device answers.
@MainActor
final class OutputActivityMonitor {
    /// Fires on the main thread when the aggregate state changes.
    var onChange: ((Bool?) -> Void)?
    private(set) var isAnyOutputRunning: Bool?
    /// Every other app's audio process with whether it's playing (14.2+;
    /// always empty before). Drives "React to" and the source icon.
    var onSourcesChange: (([AudioSource]) -> Void)?
    private(set) var sources: [AudioSource] = []

    private var watchedObjects: [AudioObjectID] = []
    private var listener: AudioObjectPropertyListenerBlock?
    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        // Explicitly @Sendable (no inferred isolation); always invoked on the
        // main queue we register with, so assumeIsolated holds.
        let block: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        listener = block
        var listAddress = Self.address(Self.listSelector)
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &listAddress, DispatchQueue.main, block)
        refresh()
    }

    /// What's watched: audio processes (14.2+) or output devices.
    private static var listSelector: AudioObjectPropertySelector {
        if #available(macOS 14.2, *) { return kAudioHardwarePropertyProcessObjectList }
        return kAudioHardwarePropertyDevices
    }

    private static var runningSelector: AudioObjectPropertySelector {
        if #available(macOS 14.2, *) { return kAudioProcessPropertyIsRunningOutput }
        return kAudioDevicePropertyDeviceIsRunningSomewhere
    }

    private static func watchedList() -> [AudioObjectID] {
        if #available(macOS 14.2, *) { return otherAudioProcesses() }
        return outputDevices()
    }

    func stop() {
        guard isRunning, let block = listener else { return }
        var listAddress = Self.address(Self.listSelector)
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &listAddress, DispatchQueue.main, block)
        unwatch(watchedObjects, block: block)
        watchedObjects = []
        listener = nil
        isRunning = false
        isAnyOutputRunning = nil
        if !sources.isEmpty {
            sources = []
            onSourcesChange?([])
        }
    }

    /// Re-reads the list (re-subscribing if it changed) and the aggregate
    /// running state.
    private func refresh() {
        guard isRunning, let block = listener else { return }
        let objects = Self.watchedList()
        if objects != watchedObjects {
            unwatch(watchedObjects.filter { !objects.contains($0) }, block: block)
            for object in objects where !watchedObjects.contains(object) {
                var address = Self.address(Self.runningSelector)
                AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block)
            }
            watchedObjects = objects
        }
        var known = false
        var running = false
        var flags: [AudioObjectID: Bool] = [:]
        for object in objects {
            if let value = Self.readFlag(Self.runningSelector, of: object) {
                known = true
                running = running || value
                flags[object] = value
            }
        }
        if #available(macOS 14.2, *) {
            let current = objects.map { object in
                AudioSource(
                    objectID: object, pid: Self.processID(object) ?? 0,
                    rawBundleID: Self.bundleID(of: object) ?? "", isRunningOutput: flags[object] ?? false)
            }
            if current != sources {
                sources = current
                onSourcesChange?(current)
            }
        }
        let state: Bool? = known ? running : nil
        guard state != isAnyOutputRunning else { return }
        isAnyOutputRunning = state
        onChange?(state)
    }

    private func unwatch(_ objects: [AudioObjectID], block: @escaping AudioObjectPropertyListenerBlock) {
        for object in objects {
            var address = Self.address(Self.runningSelector)
            // Fails harmlessly for objects that have already disappeared.
            AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
        }
    }

    // MARK: Core Audio queries (pure reads, usable from any thread)

    nonisolated private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// All devices with at least one output stream, sorted (stable compare).
    nonisolated static func outputDevices() -> [AudioObjectID] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var devices = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == 0 else { return [] }
        let returned = min(Int(size) / MemoryLayout<AudioObjectID>.size, count)
        return devices.prefix(returned).filter(hasOutputStreams).sorted()
    }

    nonisolated private static func hasOutputStreams(_ device: AudioObjectID) -> Bool {
        var address = Self.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == 0 && size > 0
    }

    nonisolated static func isRunningSomewhere(_ device: AudioObjectID) -> Bool? {
        readFlag(kAudioDevicePropertyDeviceIsRunningSomewhere, of: device)
    }

    nonisolated private static func readFlag(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> Bool?
    {
        var address = Self.address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == 0 else { return nil }
        return value != 0
    }

    /// Audio process objects of every app except Cove, sorted.
    @available(macOS 14.2, *)
    nonisolated static func otherAudioProcesses() -> [AudioObjectID] {
        var address = Self.address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var processes = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == 0 else { return [] }
        let returned = min(Int(size) / MemoryLayout<AudioObjectID>.size, count)
        let me = getpid()
        return processes.prefix(returned).filter { processID($0) != me }.sorted()
    }

    @available(macOS 14.2, *)
    nonisolated private static func processID(_ process: AudioObjectID) -> pid_t? {
        var address = Self.address(kAudioProcessPropertyPID)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &pid) == 0 else { return nil }
        return pid
    }

    /// Bundle identifier of the app behind an audio process ("" for some
    /// daemons).
    @available(macOS 14.2, *)
    nonisolated private static func bundleID(of process: AudioObjectID) -> String? {
        var address = Self.address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(process, &address, 0, nil, &size, pointer)
        }
        guard status == 0, let value else { return nil }
        // The property returns a retained string.
        return value.takeRetainedValue() as String
    }

    /// UID of the default output device (where music plays), if any.
    nonisolated static func defaultOutputUID() -> String? {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == 0,
            device != AudioObjectID(kAudioObjectUnknown)
        else { return nil }
        var uidAddress = Self.address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, &uid) == 0, let uid else { return nil }
        // The property returns a retained string.
        return uid.takeRetainedValue() as String
    }

    /// Whether any app other than Cove is playing audio right now (14.2+),
    /// or any output device is running (older systems).
    nonisolated static func isSomethingPlaying() -> Bool {
        if #available(macOS 14.2, *) {
            return otherAudioProcesses().contains { readFlag(kAudioProcessPropertyIsRunningOutput, of: $0) == true }
        }
        return outputDevices().contains { isRunningSomewhere($0) == true }
    }
}

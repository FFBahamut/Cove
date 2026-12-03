import CoveCore
import Foundation
import IOKit.ps

/// Tracks AC/battery and Low Power Mode and maps them to a `PowerProfile`
/// (lower frame-rate caps). Event-driven: an IOKit power-source run-loop
/// source plus `NSProcessInfoPowerStateDidChange` - no polling.
@MainActor
final class PowerStateMonitor {
    var onChange: ((PowerProfile) -> Void)?
    /// The charger was plugged in (false) or pulled (true). Not called for
    /// the first reading at start.
    var onPowerSourceChange: ((_ onBattery: Bool) -> Void)?
    private(set) var profile: PowerProfile = .normal
    private(set) var onBattery: Bool?

    private var runLoopSource: CFRunLoopSource?
    private var lowPowerObserver: (any NSObjectProtocol)?

    /// IOKit's `kIOPMBatteryPowerKey` (a C string macro in IOPSKeys.h).
    private static let batteryPowerValue = "Battery Power"

    func start() {
        guard runLoopSource == nil, lowPowerObserver == nil else { return }
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // The callback is a C function pointer (no captures): the monitor is
        // passed as an unretained context pointer. `stop()` removes the
        // source before the monitor can go away.
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource(powerSourcesChanged, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }
        refresh()
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            CFRunLoopSourceInvalidate(source)
            runLoopSource = nil
        }
        if let observer = lowPowerObserver {
            NotificationCenter.default.removeObserver(observer)
            lowPowerObserver = nil
        }
        onBattery = nil
    }

    fileprivate func refresh() {
        let battery = Self.isOnBattery()
        if let previous = onBattery, previous != battery {
            onBattery = battery
            onPowerSourceChange?(battery)
        } else {
            onBattery = battery
        }
        let next = PowerProfile(
            onBattery: battery,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        guard next != profile else { return }
        profile = next
        onChange?(next)
    }

    static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return false }
        return (type as String) == batteryPowerValue
    }
}

/// IOKit power-source callback (a plain C function pointer: no captures, no
/// actor isolation). The run-loop source is attached to the main run loop,
/// so it always fires on the main thread.
private func powerSourcesChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let monitor = Unmanaged<PowerStateMonitor>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated {
        monitor.refresh()
    }
}

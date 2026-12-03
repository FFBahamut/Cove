import AppKit
import CoveCore
import CoveKit
import CoveModAlertsCore
import Observation
import SwiftUI

/// The Alerts options, persisted under the keys they had before the split.
@MainActor
@Observable
final class AlertsSettings {
    var volumeBanners = true { didSet { save() } }
    var takeOverMediaKeys = false { didSet { save() } }
    var powerBanners = true { didSet { save() } }
    var deviceBanners = true { didSet { save() } }

    /// Status line under the media-key switch (not persisted).
    var mediaKeysNote = ""

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var loading = false

    private enum Key {
        static let volumeBanners = "Cove.volumeBanners"
        static let takeOverMediaKeys = "Cove.takeOverMediaKeys"
        static let powerBanners = "Cove.powerBanners"
        static let deviceBanners = "Cove.deviceBanners"
    }

    func load(from defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            Key.volumeBanners: true, Key.takeOverMediaKeys: false, Key.powerBanners: true, Key.deviceBanners: true,
        ])
        loading = true
        volumeBanners = defaults.bool(forKey: Key.volumeBanners)
        takeOverMediaKeys = defaults.bool(forKey: Key.takeOverMediaKeys)
        powerBanners = defaults.bool(forKey: Key.powerBanners)
        deviceBanners = defaults.bool(forKey: Key.deviceBanners)
        loading = false
    }

    private func save() {
        guard !loading else { return }
        let defaults = UserDefaults.standard
        defaults.set(volumeBanners, forKey: Key.volumeBanners)
        defaults.set(takeOverMediaKeys, forKey: Key.takeOverMediaKeys)
        defaults.set(powerBanners, forKey: Key.powerBanners)
        defaults.set(deviceBanners, forKey: Key.deviceBanners)
        onChange?()
    }
}

/// Alerts: short banners in the closed island for volume, brightness, the
/// charger and audio outputs, and (with Accessibility) taking over the
/// volume and brightness keys so macOS's own overlay stays away.
@MainActor
public final class AlertsMod: CoveMod {
    public let info = ModInfo(
        id: "alerts",
        name: "Alerts",
        summary: "Volume, brightness, charger and headphone banners in the closed island.",
        symbol: "bell.badge",
        permissions: [.accessibility]
    )

    let settings = AlertsSettings()
    private let volume = OutputVolumeMonitor()
    private let brightness = DisplayBrightness()
    private let mediaKeys = MediaKeyInterceptor()
    private weak var host: (any ModHost)?
    /// Display sleep / wake observers (the brightness read pauses while
    /// the screens are off: nobody presses brightness keys then).
    private var screenObservers: [NSObjectProtocol] = []
    private var screensAsleep = false

    public init() {}

    public func start(host: any ModHost) {
        self.host = host
        settings.load()
        settings.onChange = { [weak self] in self?.apply() }
        volume.onVolumeChange = { [weak self] level, muted in
            guard let self, self.settings.volumeBanners else { return }
            self.host?.post(.volume(level: level, muted: muted))
        }
        volume.onDeviceChange = { [weak self] name, headphones in
            guard let self, self.settings.deviceBanners else { return }
            self.host?.post(.audioDevice(name: name, isHeadphones: headphones))
        }
        brightness.onChange = { [weak self] level in
            guard let self, self.settings.volumeBanners else { return }
            self.host?.post(.brightness(level: level))
        }
        mediaKeys.onKey = { [weak self] press, fine in
            self?.handleMediaKey(press, fine: fine) ?? false
        }
        let center = NSWorkspace.shared.notificationCenter
        screenObservers = [
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) {
                @Sendable [weak self] _ in
                MainActor.assumeIsolated { self?.setScreensAsleep(true) }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) {
                @Sendable [weak self] _ in
                MainActor.assumeIsolated { self?.setScreensAsleep(false) }
            },
        ]
        apply()
    }

    private func setScreensAsleep(_ asleep: Bool) {
        guard asleep != screensAsleep else { return }
        screensAsleep = asleep
        updateMediaKeys()
    }

    public func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in screenObservers { center.removeObserver(observer) }
        screenObservers = []
        screensAsleep = false
        settings.onChange = nil
        volume.stop()
        brightness.stopWatching()
        mediaKeys.stop()
        volume.onVolumeChange = nil
        volume.onDeviceChange = nil
        brightness.onChange = nil
        mediaKeys.onKey = nil
        host = nil
    }

    public func settingsView() -> AnyView? {
        AnyView(AlertsSettingsView(settings: settings))
    }

    public func powerSourceChanged(onBattery: Bool) {
        guard settings.powerBanners else { return }
        let percent = BatteryInfo.percent()
        host?.post(onBattery ? .onBattery(percent: percent) : .charging(percent: percent))
    }

    /// Picks the key tap up once Accessibility is granted.
    public func refreshPermissions() {
        if settings.takeOverMediaKeys && settings.volumeBanners && !mediaKeys.isRunning && AXIsProcessTrusted() {
            updateMediaKeys()
        }
    }

    private func apply() {
        // The output listener is event-driven and cheap, but there's no
        // reason to run it with both banners off.
        if settings.volumeBanners || settings.deviceBanners { volume.start() } else { volume.stop() }
        updateMediaKeys()
    }

    private func updateMediaKeys() {
        if settings.takeOverMediaKeys && settings.volumeBanners {
            if mediaKeys.start() {
                settings.mediaKeysNote = "Cove handles the volume and brightness keys."
            } else {
                settings.mediaKeysNote =
                    "Needs Accessibility (System Settings › Privacy & Security). Until then macOS keeps its own overlay."
            }
        } else {
            mediaKeys.stop()
            settings.mediaKeysNote =
                settings.volumeBanners
                ? "macOS still shows its own overlay too; turn this on to show only Cove's."
                : ""
        }
        // Without the key tap, brightness changes are noticed by a light
        // 3 Hz read of the built-in display's level, while the screens are on.
        if settings.volumeBanners && !mediaKeys.isRunning && brightness.isAvailable && !screensAsleep {
            brightness.startWatching()
        } else {
            brightness.stopWatching()
        }
    }

    private func handleMediaKey(_ press: MediaKeyPress, fine: Bool) -> Bool {
        switch press.key {
        case .volumeUp, .volumeDown:
            guard let current = SystemVolume.volume() else { return false }  // no software volume: let macOS have it
            if press.isDown {
                let up = press.key == .volumeUp
                let next = MediaKeyPress.level(after: current, up: up, fine: fine)
                SystemVolume.setVolume(next)
                if up && OutputVolumeMonitor.isMuted(OutputVolumeMonitor.defaultOutputDevice()) {
                    OutputVolumeMonitor.setMuted(false)
                }
                // Also at the ends of the range, where nothing changes and
                // the listener stays quiet.
                if settings.volumeBanners {
                    host?.post(
                        .volume(
                            level: next, muted: OutputVolumeMonitor.isMuted(OutputVolumeMonitor.defaultOutputDevice())))
                }
            }
            return true
        case .mute:
            if press.isDown && !press.isRepeat {
                let device = OutputVolumeMonitor.defaultOutputDevice()
                let muted = !OutputVolumeMonitor.isMuted(device)
                guard OutputVolumeMonitor.setMuted(muted) else { return false }
                if settings.volumeBanners { host?.post(.volume(level: SystemVolume.volume() ?? 0, muted: muted)) }
            }
            return true
        case .brightnessUp, .brightnessDown:
            guard let current = brightness.level() else { return false }  // external display: pass through
            if press.isDown {
                let next = MediaKeyPress.level(after: current, up: press.key == .brightnessUp, fine: fine)
                guard brightness.setLevel(next) else { return false }
                if settings.volumeBanners { host?.post(.brightness(level: next)) }
            }
            return true
        }
    }
}

/// Settings › Mods › Alerts.
struct AlertsSettingsView: View {
    let settings: AlertsSettings

    var body: some View {
        let bindings = Bindable(settings)
        Group {
            Toggle("Volume and brightness", isOn: bindings.volumeBanners)
            Toggle("Take over the volume and brightness keys", isOn: bindings.takeOverMediaKeys)
                .disabled(!settings.volumeBanners)
            if !settings.mediaKeysNote.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(settings.mediaKeysNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if settings.takeOverMediaKeys && !AXIsProcessTrusted() {
                        Spacer()
                        Button("Open Settings") {
                            if let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                            {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
            Toggle("Charger connected / on battery", isOn: bindings.powerBanners)
            Toggle("Headphones and other outputs", isOn: bindings.deviceBanners)
        }
    }
}

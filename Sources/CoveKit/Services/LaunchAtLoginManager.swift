import Foundation
import ServiceManagement

// Open at Login through SMAppService, and its state for the menu and Settings.
enum LaunchAtLoginState: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable

    var label: String {
        switch self {
        case .enabled: return "On"
        case .disabled: return "Off"
        case .requiresApproval: return "Needs approval in System Settings › Login Items"
        case .unavailable: return "Unavailable (run from an .app bundle)"
        }
    }
}

/// Launch-at-login through `SMAppService.mainApp` (macOS 13+). Requires the
/// app to run from a real bundle (`Cove.app`), not `swift run`.
@MainActor
enum LaunchAtLoginManager {
    static var isBundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    static var state: LaunchAtLoginState {
        guard isBundled else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .disabled
        }
    }

    /// Toggles registration. Returns an error message on failure.
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> String? {
        guard isBundled else { return LaunchAtLoginState.unavailable.label }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

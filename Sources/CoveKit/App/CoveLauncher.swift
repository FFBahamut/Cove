import AppKit

/// Public entry point used by the `Cove` executable's `main.swift`.
@MainActor
public enum CoveLauncher {
    /// Boots `NSApplication` as a menu-bar agent (no Dock icon, no main
    /// window) and runs the main event loop until the app terminates.
    /// `mods`: the mods built into this copy (see `main.swift`).
    public static func run(mods: [any CoveMod] = []) {
        // `Cove --self-test`: headless GPU check (verify.sh / CI), no UI.
        if CommandLine.arguments.contains("--self-test") {
            let result = MetalVisualizerSelfTest.run()
            print(result.report)
            print(result.passed ? "SELF-TEST PASSED" : "SELF-TEST FAILED")
            exit(result.passed ? 0 : 1)
        }
        // `open -n -W Cove.app --args --diagnose`: the audio-chain report
        // (CaptureDiagnostics), printed and saved, then exit. Launch it with
        // `open` so macOS checks Cove's own permission, not the Terminal's.
        if CommandLine.arguments.contains("--diagnose") {
            Task {
                let result = await CaptureDiagnostics.run(appStatus: nil)
                print(result.report, terminator: "")
                exit(result.captureWorks ? 0 : 1)
            }
            NSApplication.shared.setActivationPolicy(.accessory)
            NSApplication.shared.run()
        }
        let application = NSApplication.shared
        let coordinator = AppCoordinator(mods: mods)
        application.delegate = coordinator  // `delegate` is weak...
        application.setActivationPolicy(.accessory)  // LSUIElement also set in Info.plist
        withExtendedLifetime(coordinator) {  // ...so keep it alive here.
            application.run()
        }
    }
}

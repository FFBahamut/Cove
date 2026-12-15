import Testing

@testable import CoveKit

// Tests for CaptureDiagnostics verdict text logic (no live audio required).
extension CoveSuite {
    struct CaptureDiagnosticsTests {
        @Test func testSilentTapReadyWhenNothingIsPlayingWithZeroSamples() {
            let expected =
                "Capture is ready, but nothing was playing during the test. Run it again while music plays."
            #expect(
                CaptureDiagnostics.makeVerdict(
                    launchedByLaunchd: true, tapHeard: false, screenHeard: false,
                    permissionDenied: false, tapReady: true, tapRunningWithSamples: false,
                    tapFailureReason: nil, playing: false) == expected)
            #expect(
                CaptureDiagnostics.makeVerdict(
                    launchedByLaunchd: true, tapHeard: false, screenHeard: false,
                    permissionDenied: false, tapReady: true, tapRunningWithSamples: true,
                    tapFailureReason: nil, playing: false) == expected)
        }

        @Test func testRealFailuresKeepReportPrompt() {
            let failed = CaptureDiagnostics.makeVerdict(
                launchedByLaunchd: true, tapHeard: false, screenHeard: false,
                permissionDenied: false, tapReady: false, tapRunningWithSamples: false,
                tapFailureReason: "device gone", playing: true)
            #expect(failed == "The Core Audio tap failed (device gone). Please send this report.")

            let noAudioWhilePlaying = CaptureDiagnostics.makeVerdict(
                launchedByLaunchd: true, tapHeard: false, screenHeard: false,
                permissionDenied: false, tapReady: true, tapRunningWithSamples: false,
                tapFailureReason: nil, playing: true)
            #expect(noAudioWhilePlaying == "No audio reached Cove. Please send this report.")
        }

        @Test func testWorkingAndPermissionCases() {
            let working = CaptureDiagnostics.makeVerdict(
                launchedByLaunchd: true, tapHeard: true, screenHeard: false,
                permissionDenied: false, tapReady: true, tapRunningWithSamples: true,
                tapFailureReason: nil, playing: true)
            #expect(working == "Everything works: audio reaches Cove through the Core Audio tap.")

            let denied = CaptureDiagnostics.makeVerdict(
                launchedByLaunchd: true, tapHeard: false, screenHeard: false,
                permissionDenied: true, tapReady: false, tapRunningWithSamples: false,
                tapFailureReason: nil, playing: false)
            #expect(denied.contains("System Audio Recording is off for Cove"))
        }
    }
}

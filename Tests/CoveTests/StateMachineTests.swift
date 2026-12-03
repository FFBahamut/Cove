import Foundation
import Testing

@testable import CoveCore

// Tests for the island state machine: priorities, transitions and timing.
extension CoveSuite {
    struct StateMachineTests {
        private let timing = NotchStateMachine.Timing()
        /// Guards against binary floating-point rounding (e.g. 6.1 + 0.6 - 6.1 < 0.6).
        private let eps = 1e-6

        private func machine() -> NotchStateMachine {
            NotchStateMachine(timing: timing)
        }

        // MARK: - Pure resolution (priority table)

        @Test func testResolvePriorityTable() {
            typealias M = NotchStateMachine
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: false, drag: false, hotkeyPinned: false, shelfPinned: false,
                    shelfHasItems: false), .dormant)
            XCTAssertEqual(
                M.resolve(
                    audio: true, hover: false, drag: false, hotkeyPinned: false, shelfPinned: false,
                    shelfHasItems: false), .ambientPulse)
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: false, drag: false, hotkeyPinned: false, shelfPinned: false,
                    shelfHasItems: true), .ambientPulse,
                "staged items keep a subtle ambient indicator")
            XCTAssertEqual(
                M.resolve(
                    audio: true, hover: true, drag: false, hotkeyPinned: false, shelfPinned: false, shelfHasItems: false
                ), .hoverTelemetry)
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: false, drag: false, hotkeyPinned: true, shelfPinned: false,
                    shelfHasItems: false), .hoverTelemetry)
            XCTAssertEqual(
                M.resolve(
                    audio: true, hover: true, drag: true, hotkeyPinned: true, shelfPinned: false, shelfHasItems: false),
                .activeShelf)
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: false, drag: false, hotkeyPinned: false, shelfPinned: true,
                    shelfHasItems: false), .activeShelf)
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: true, drag: false, hotkeyPinned: false, shelfPinned: false, shelfHasItems: true
                ), .activeShelf,
                "hovering with staged items reveals them")
        }

        @Test func testResolveShelfHiddenByUser() {
            typealias M = NotchStateMachine
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: true, drag: false, hotkeyPinned: false, shelfPinned: false,
                    shelfHasItems: true, shelfHiddenByUser: true), .hoverTelemetry)
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: false, drag: false, hotkeyPinned: true, shelfPinned: false,
                    shelfHasItems: true, shelfHiddenByUser: true), .hoverTelemetry)
            // An explicit pin or a live drag always wins over the hidden flag.
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: true, drag: true, hotkeyPinned: false, shelfPinned: false,
                    shelfHasItems: true, shelfHiddenByUser: true), .activeShelf)
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: false, drag: false, hotkeyPinned: false, shelfPinned: true,
                    shelfHasItems: true, shelfHiddenByUser: true), .activeShelf)
            // Without hover the hidden flag does not change the collapsed state.
            XCTAssertEqual(
                M.resolve(
                    audio: false, hover: false, drag: false, hotkeyPinned: false, shelfPinned: false,
                    shelfHasItems: true, shelfHiddenByUser: true), .ambientPulse)
        }

        @Test func testStateOrderingAndExpansion() {
            XCTAssertLessThan(NotchState.dormant, .ambientPulse)
            XCTAssertLessThan(NotchState.ambientPulse, .hoverTelemetry)
            XCTAssertLessThan(NotchState.hoverTelemetry, .activeShelf)
            XCTAssertFalse(NotchState.dormant.isExpanded)
            XCTAssertFalse(NotchState.ambientPulse.isExpanded)
            XCTAssertTrue(NotchState.hoverTelemetry.isExpanded)
            XCTAssertTrue(NotchState.activeShelf.isExpanded)
            XCTAssertEqual(Set(NotchState.allCases.map(\.description)).count, 4)
        }

        // MARK: - Transitions with debounce

        @Test func testInitialStateIsDormant() {
            var sm = machine()
            XCTAssertEqual(sm.state, .dormant)
            XCTAssertEqual(sm.update(NotchInputs(), now: 0), .dormant)
            XCTAssertNil(sm.nextDeadline)
        }

        @Test func testDormantToAmbientRequiresSustainedAudio() {
            var sm = machine()
            var inputs = NotchInputs(audioActive: true)
            XCTAssertEqual(sm.update(inputs, now: 10), .dormant, "rise delay not yet elapsed")
            XCTAssertEqual(sm.nextDeadline ?? -1, 10 + timing.audioRiseDelay, accuracy: 1e-9)
            XCTAssertEqual(sm.tick(now: 10 + timing.audioRiseDelay / 2), .dormant)
            XCTAssertEqual(sm.tick(now: 10 + timing.audioRiseDelay + eps), .ambientPulse)
            XCTAssertTrue(sm.isAudioLatched)
            XCTAssertNil(sm.nextDeadline)

            // Silence: stays ambient through short gaps, collapses after fall delay.
            inputs.audioActive = false
            let silenceStart = 11.0
            XCTAssertEqual(sm.update(inputs, now: silenceStart), .ambientPulse)
            XCTAssertEqual(sm.nextDeadline ?? -1, silenceStart + timing.audioFallDelay, accuracy: 1e-9)
            XCTAssertEqual(sm.tick(now: silenceStart + timing.audioFallDelay - 0.01), .ambientPulse)
            XCTAssertEqual(sm.tick(now: silenceStart + timing.audioFallDelay + eps), .dormant)
        }

        @Test func testAudioBlipShorterThanRiseDelayIsIgnored() {
            var sm = machine()
            XCTAssertEqual(sm.update(NotchInputs(audioActive: true), now: 0), .dormant)
            XCTAssertEqual(sm.update(NotchInputs(audioActive: false), now: 0.05), .dormant)
            XCTAssertNil(sm.nextDeadline, "pending rise must be cancelled")
            XCTAssertEqual(sm.tick(now: 5), .dormant)
        }

        @Test func testAudioHysteresisBridgesGapsBetweenTracks() {
            var sm = machine()
            sm.update(NotchInputs(audioActive: true), now: 0)
            XCTAssertEqual(sm.tick(now: 1), .ambientPulse)
            // Rapidly flickering RMS around the threshold must not flicker the UI.
            var t = 1.0
            for i in 0..<200 {
                t += 0.05
                let state = sm.update(NotchInputs(audioActive: i % 3 != 0), now: t)
                XCTAssertEqual(state, .ambientPulse, "flicker at t=\(t)")
            }
            // A 1 s gap (< 1.6 s fall delay) keeps the pulse alive.
            sm.update(NotchInputs(audioActive: false), now: t)
            XCTAssertEqual(sm.tick(now: t + 1.0), .ambientPulse)
            sm.update(NotchInputs(audioActive: true), now: t + 1.0)
            XCTAssertEqual(sm.tick(now: t + 3.0), .ambientPulse)
        }

        @Test func testHoverExpandsAndCollapsesWithGracePeriod() {
            var sm = machine()
            var inputs = NotchInputs(pointerInside: true)
            XCTAssertEqual(sm.update(inputs, now: 0), .dormant, "dwell required")
            XCTAssertEqual(sm.tick(now: timing.hoverRiseDelay), .hoverTelemetry)

            inputs.pointerInside = false
            XCTAssertEqual(sm.update(inputs, now: 1), .hoverTelemetry, "grace period")
            XCTAssertEqual(sm.tick(now: 1 + timing.hoverFallDelay - 0.01), .hoverTelemetry)
            XCTAssertEqual(sm.tick(now: 1 + timing.hoverFallDelay + eps), .dormant)
        }

        @Test func testFlyThroughCursorDoesNotExpand() {
            var sm = machine()
            sm.update(NotchInputs(pointerInside: true), now: 0)
            XCTAssertEqual(sm.update(NotchInputs(pointerInside: false), now: timing.hoverRiseDelay / 3), .dormant)
            XCTAssertEqual(sm.tick(now: 1), .dormant)
        }

        @Test func testReenteringDuringGraceKeepsExpanded() {
            var sm = machine()
            sm.update(NotchInputs(pointerInside: true), now: 0)
            sm.tick(now: 0.1)
            XCTAssertEqual(sm.state, .hoverTelemetry)
            sm.update(NotchInputs(pointerInside: false), now: 1)
            sm.update(NotchInputs(pointerInside: true), now: 1.2)
            XCTAssertNil(sm.nextDeadline)
            XCTAssertEqual(sm.tick(now: 10), .hoverTelemetry)
        }

        @Test func testHoverFromAmbientReturnsToAmbient() {
            var sm = machine()
            sm.update(NotchInputs(audioActive: true), now: 0)
            XCTAssertEqual(sm.tick(now: 0.2), .ambientPulse)
            sm.update(NotchInputs(audioActive: true, pointerInside: true), now: 1)
            XCTAssertEqual(sm.tick(now: 1.1), .hoverTelemetry)
            sm.update(NotchInputs(audioActive: true, pointerInside: false), now: 2)
            XCTAssertEqual(sm.tick(now: 2 + timing.hoverFallDelay + eps), .ambientPulse)
        }

        @Test func testHotkeyPinIsImmediateAndSticky() {
            var sm = machine()
            XCTAssertEqual(sm.update(NotchInputs(hotkeyPinned: true), now: 0), .hoverTelemetry, "⌥N has no dwell")
            XCTAssertEqual(sm.tick(now: 100), .hoverTelemetry)
            XCTAssertEqual(sm.update(NotchInputs(hotkeyPinned: false), now: 101), .dormant)
        }

        @Test func testDragNearTopOpensShelfImmediatelyAndLingers() {
            var sm = machine()
            XCTAssertEqual(
                sm.update(NotchInputs(dragSessionNearTop: true), now: 0), .activeShelf, "no rise delay for drags")
            XCTAssertTrue(sm.isDragLatched)
            // Drag moves from the top edge onto the tray.
            XCTAssertEqual(sm.update(NotchInputs(dragInsideShelf: true), now: 0.3), .activeShelf)
            // Drag leaves: tray lingers for dragFallDelay so a wobbly drop still lands.
            XCTAssertEqual(sm.update(NotchInputs(), now: 1), .activeShelf)
            XCTAssertEqual(sm.nextDeadline ?? -1, 1 + timing.dragFallDelay, accuracy: 1e-9)
            XCTAssertEqual(sm.tick(now: 1 + timing.dragFallDelay - 0.01), .activeShelf)
            XCTAssertEqual(sm.tick(now: 1 + timing.dragFallDelay + eps), .dormant)
        }

        @Test func testShelfPinToggle() {
            var sm = machine()
            XCTAssertEqual(sm.update(NotchInputs(shelfPinned: true), now: 0), .activeShelf)
            XCTAssertEqual(sm.tick(now: 50), .activeShelf)
            XCTAssertEqual(sm.update(NotchInputs(shelfPinned: false), now: 51), .dormant)
        }

        @Test func testShelfWithItemsAndHover() {
            var sm = machine()
            var inputs = NotchInputs(shelfHasItems: true)
            XCTAssertEqual(sm.update(inputs, now: 0), .ambientPulse)
            inputs.pointerInside = true
            sm.update(inputs, now: 1)
            XCTAssertEqual(sm.tick(now: 1.1), .activeShelf)
            inputs.shelfHasItems = false
            XCTAssertEqual(sm.update(inputs, now: 2), .hoverTelemetry, "clearing the shelf drops back to telemetry")
        }

        @Test func testShelfHiddenByUserShowsTelemetryWhileHovering() {
            var sm = machine()
            var inputs = NotchInputs(pointerInside: true, shelfHasItems: true)
            sm.update(inputs, now: 0)
            XCTAssertEqual(sm.tick(now: 0.1), .activeShelf)

            // User collapses the tray via the pill button.
            inputs.shelfHiddenByUser = true
            XCTAssertEqual(sm.update(inputs, now: 1), .hoverTelemetry)
            XCTAssertEqual(sm.tick(now: 5), .hoverTelemetry, "must stay hidden while hovering")

            // A new drag still opens the shelf despite the hidden flag.
            inputs.dragSessionNearTop = true
            XCTAssertEqual(sm.update(inputs, now: 6), .activeShelf)
            inputs.dragSessionNearTop = false
            sm.update(inputs, now: 6.1)
            XCTAssertEqual(sm.tick(now: 6.1 + timing.dragFallDelay + eps), .hoverTelemetry)

            // Pointer leaves -> collapses to ambient (items staged); the host then
            // resets the flag, so the next hover reveals the shelf again.
            inputs.pointerInside = false
            sm.update(inputs, now: 8)
            XCTAssertEqual(sm.tick(now: 8 + timing.hoverFallDelay + eps), .ambientPulse)
            inputs.shelfHiddenByUser = false
            inputs.pointerInside = true
            sm.update(inputs, now: 9)
            XCTAssertEqual(sm.tick(now: 9.1), .activeShelf)
        }

        @Test func testFullLifecycleThroughAllFourStates() {
            var sm = machine()
            var inputs = NotchInputs()
            var visited: [NotchState] = [sm.state]
            func record(_ state: NotchState) {
                if visited.last != state { visited.append(state) }
            }

            inputs.audioActive = true
            sm.update(inputs, now: 0)
            record(sm.tick(now: 0.2))  // ambient
            inputs.pointerInside = true
            sm.update(inputs, now: 1)
            record(sm.tick(now: 1.1))  // hover
            inputs.dragSessionNearTop = true
            record(sm.update(inputs, now: 2))  // shelf
            inputs.dragSessionNearTop = false
            inputs.pointerInside = false
            sm.update(inputs, now: 3)
            record(sm.tick(now: 3.7))  // ambient
            inputs.audioActive = false
            sm.update(inputs, now: 4)
            record(sm.tick(now: 5.7))  // dormant

            XCTAssertEqual(visited, [.dormant, .ambientPulse, .hoverTelemetry, .activeShelf, .ambientPulse, .dormant])
        }

        @Test func testNextDeadlineIsEarliestPending() {
            var sm = machine()
            sm.update(NotchInputs(audioActive: true, pointerInside: true), now: 0)
            XCTAssertEqual(sm.nextDeadline ?? -1, timing.hoverRiseDelay, accuracy: 1e-9)
            sm.tick(now: timing.hoverRiseDelay)
            XCTAssertEqual(sm.nextDeadline ?? -1, timing.audioRiseDelay, accuracy: 1e-9)
            sm.tick(now: timing.audioRiseDelay)
            XCTAssertNil(sm.nextDeadline)
        }

        @Test func testTimeGoingBackwardsDoesNotCommitEarly() {
            var sm = machine()
            sm.update(NotchInputs(audioActive: true), now: 100)
            XCTAssertEqual(sm.tick(now: 50), .dormant)
            XCTAssertEqual(sm.tick(now: 100 + timing.audioRiseDelay + eps), .ambientPulse)
        }

        // MARK: - Debouncer

        @Test func testDebouncerAsymmetricDelays() {
            var d = Debouncer()
            XCTAssertFalse(d.update(raw: true, now: 0, riseDelay: 1, fallDelay: 3))
            XCTAssertEqual(d.deadline(riseDelay: 1, fallDelay: 3), 1)
            XCTAssertTrue(d.update(raw: true, now: 1, riseDelay: 1, fallDelay: 3))
            XCTAssertTrue(d.update(raw: false, now: 2, riseDelay: 1, fallDelay: 3))
            XCTAssertEqual(d.deadline(riseDelay: 1, fallDelay: 3), 5)
            XCTAssertTrue(d.update(raw: false, now: 4.9, riseDelay: 1, fallDelay: 3))
            XCTAssertFalse(d.update(raw: false, now: 5, riseDelay: 1, fallDelay: 3))
            XCTAssertNil(d.deadline(riseDelay: 1, fallDelay: 3))
        }

        @Test func testDebouncerZeroAndNegativeDelaysCommitImmediately() {
            var d = Debouncer()
            XCTAssertTrue(d.update(raw: true, now: 0, riseDelay: 0, fallDelay: 0))
            XCTAssertFalse(d.update(raw: false, now: 0, riseDelay: -1, fallDelay: -1))
        }
    }
}

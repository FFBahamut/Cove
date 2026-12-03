import Foundation
import Testing

@testable import CoveCore

/// Every user-facing setting that reaches CoveCore, in all pairs of values
/// (a generated covering array), each row played through a whole session:
/// capture starts, music plays, the island opens with ⌥N and closes, the
/// music stops, and the app is left alone for five and a half minutes. Then
/// each setting is flipped 200 times while capture starts and stops under it.
///
/// What "fine" means at the end, every time: the island is back to dormant
/// with no timer pending, the renderer is at 0 fps (nothing drawn, the CPU
/// idle), capture is in standby, and the idle island is hidden exactly when
/// its delay says so.
///
/// The app's own wiring (AppCoordinator, AppKit, Core Audio) isn't built on
/// every platform, so this drives the same CoveCore types the coordinator
/// drives, the way it drives them (see `renderDemand` and `isIdle` below,
/// which copy AppCoordinator).
extension CoveSuite {
    struct SettingsCombinationTests {
        // MARK: The settings

        enum Setting: Int, CaseIterable {
            case capsuleContent, panelLayout, panelContent, lyrics, trackHasLyrics, islandStyle, placement
            case visualizerStyle, visualizerTheme, islandBackground, hideWhenIdle, reactTo
            case calmAtNight, saveBattery, power, display, pulseStrength, shelfMod, hour
            case capsuleProgress, trackTitles, renderer, islandSize

            var levels: Int {
                switch self {
                case .capsuleContent: return CapsuleContent.allCases.count
                case .panelLayout: return PanelLayout.allCases.count
                case .panelContent: return PanelContent.allCases.count
                case .islandStyle: return IslandStyle.allCases.count
                case .placement: return IslandPlacement.presets.count
                case .visualizerStyle: return VisualizerStyle.allCases.count
                case .visualizerTheme: return VisualizerTheme.allCases.count
                case .islandBackground: return IslandBackground.allCases.count
                case .hideWhenIdle: return IdleHideTimer.choices.count
                case .reactTo: return AudioReactMode.allCases.count
                case .power: return PowerProfile.allCases.count
                case .display: return DisplayPreference.allCases.count
                case .pulseStrength: return BeatPulse.strengths.count
                case .islandSize: return OpenIslandSize.allCases.count
                case .lyrics, .trackHasLyrics, .calmAtNight, .saveBattery, .shelfMod, .hour,
                    .capsuleProgress, .trackTitles, .renderer:
                    return 2
                }
            }

            /// The settings from before the open-island size. The table and
            /// the differential harness draw from these, so their rows and
            /// random streams are the same as older versions' and traces
            /// can be compared line by line; the size is added afterwards.
            static let legacyCases = allCases.filter { $0 != .islandSize }

        }

        /// One combination: a level per setting.
        struct Config: CustomStringConvertible {
            var levels: [Int]

            subscript(_ setting: Setting) -> Int {
                get { levels[setting.rawValue] }
                set { levels[setting.rawValue] = newValue }
            }

            var capsule: CapsuleContent { CapsuleContent.allCases[self[.capsuleContent]] }
            var panelContent: PanelContent { PanelContent.allCases[self[.panelContent]] }
            var lyrics: Bool { self[.lyrics] == 1 }
            var trackHasLyrics: Bool { self[.trackHasLyrics] == 1 }
            var style: IslandStyle { IslandStyle.allCases[self[.islandStyle]] }
            var placement: IslandPlacement { IslandPlacement.presets[self[.placement]] }
            var idleDelay: TimeInterval? { IdleHideTimer.choices[self[.hideWhenIdle]] }
            var power: PowerProfile { PowerProfile.allCases[self[.power]] }
            var gentle: GentlePolicy {
                GentlePolicy(calmAtNight: self[.calmAtNight] == 1, saveBattery: self[.saveBattery] == 1)
            }
            var hour: Int { self[.hour] == 1 ? 23 : 14 }
            var acceptsDrops: Bool { self[.shelfMod] == 1 }
            var islandSize: OpenIslandSize { OpenIslandSize.allCases[self[.islandSize]] }

            var description: String {
                Setting.allCases.map { "\($0)=\(self[$0])" }.joined(separator: " ")
            }
        }

        // MARK: Pairwise table

        /// A covering array: every value of every setting meets every value
        /// of every other setting in at least one row. Greedy (AETG-style)
        /// with a fixed seed, so the table is the same on every run.
        static var pairwiseRows: [Config] { pairwiseTable.rows }
        /// How many rows the table had before the open-island size was
        /// added (those come first, unchanged apart from the size).
        static var legacyRowCount: Int { pairwiseTable.legacyCount }

        static let pairwiseTable: (rows: [Config], legacyCount: Int) = {
            let settings = Setting.legacyCases
            var uncovered = Set<Int>()
            func pairKey(_ a: Setting, _ va: Int, _ b: Setting, _ vb: Int) -> Int {
                let (x, vx, y, vy) = a.rawValue < b.rawValue ? (a, va, b, vb) : (b, vb, a, va)
                return ((x.rawValue * 32 + vx) * 32 + y.rawValue) * 32 + vy
            }
            for (i, a) in settings.enumerated() {
                for b in settings[(i + 1)...] {
                    for va in 0..<a.levels { for vb in 0..<b.levels { uncovered.insert(pairKey(a, va, b, vb)) } }
                }
            }
            var random = SeededRandom(seed: Harness.stressSeed(0xC0FE))
            var rows: [Config] = []
            while !uncovered.isEmpty {
                var best: (row: [Int], gain: Int)?
                for _ in 0..<24 {
                    var row = [Int](repeating: -1, count: settings.count)
                    for setting in settings.shuffled(using: &random) {
                        var bestValue = 0
                        var bestGain = -1
                        for value in (0..<setting.levels).shuffled(using: &random) {
                            var gain = 0
                            for other in settings where row[other.rawValue] >= 0 {
                                if uncovered.contains(pairKey(setting, value, other, row[other.rawValue])) { gain += 1 }
                            }
                            if gain > bestGain {
                                bestGain = gain
                                bestValue = value
                            }
                        }
                        row[setting.rawValue] = bestValue
                    }
                    var gain = 0
                    for (i, a) in settings.enumerated() {
                        for b in settings[(i + 1)...]
                        where uncovered.contains(pairKey(a, row[a.rawValue], b, row[b.rawValue])) {
                            gain += 1
                        }
                    }
                    if gain > (best?.gain ?? -1) { best = (row, gain) }
                }
                guard let chosen = best, chosen.gain > 0 else { break }
                for (i, a) in settings.enumerated() {
                    for b in settings[(i + 1)...] {
                        uncovered.remove(pairKey(a, chosen.row[a.rawValue], b, chosen.row[b.rawValue]))
                    }
                }
                rows.append(Config(levels: chosen.row))
            }
            // The open-island size: alternating down the table, then a copy
            // of a row for any value of any setting not yet met with each size.
            var full = rows.enumerated().map { index, row in Config(levels: row.levels + [index % 2]) }
            for setting in settings {
                for value in 0..<setting.levels {
                    for size in 0..<Setting.islandSize.levels
                    where !full.contains(where: { $0[setting] == value && $0[.islandSize] == size }) {
                        guard var copy = full.first(where: { $0[setting] == value }) else { continue }
                        copy[.islandSize] = size
                        full.append(copy)
                    }
                }
            }
            return (full, rows.count)
        }()

        // MARK: The session, driven like AppCoordinator drives it

        struct Rig {
            var config: Config
            var session = NotchSession()
            var standby = CaptureStandbyPolicy()
            var pacer = RenderPacer()
            var idleHide = IdleHideTimer(delay: nil)
            var now: TimeInterval = 50_000
            var audioActive = false
            var outputRunning = false
            var capturing = true
            var timerFirings = 0
            var storm = false

            init(_ config: Config) {
                self.config = config
                session.setLayout(NotchGeometry.layout(for: InteractionScenarioTests.notched()), now: now)
                apply(config)
            }

            /// AppCoordinator.renderDemand(for:).
            static func renderDemand(for state: NotchState) -> RenderDemand {
                switch state {
                case .dormant: return .none
                case .ambientPulse: return .ambient
                case .hoverTelemetry, .activeShelf: return .full
                }
            }

            /// AppCoordinator.isIdle (no banner in these runs).
            var isIdle: Bool { session.isOverlayVisible && session.state == .dormant }

            var floating: Bool { config.style == .floating }

            /// What the island would show for this configuration right now.
            var capsuleShown: CapsuleContent {
                config.capsule.resolved(
                    floating: floating, vertical: config.placement.isSideDocked,
                    hasLyrics: config.lyrics && config.trackHasLyrics)
            }

            var panelShown: PanelContent {
                config.panelContent.resolved(hasLyrics: config.lyrics && config.trackHasLyrics)
            }

            mutating func apply(_ new: Config) {
                config = new
                session.setIslandStyle(new.style, now: now)
                session.setPlacement(new.placement, now: now)
                session.setOpenIslandSize(new.islandSize, now: now)
                session.setAcceptsDrops(new.acceptsDrops, now: now)
                session.setActivityLength(capsuleShown.activityLength, now: now)
                idleHide.setDelay(new.idleDelay, idle: isIdle, now: now)
                pacer.power = new.gentle.effectiveProfile(new.power)
                frame()
            }

            /// One display frame: the pacer, standby and idle hide see the
            /// current state.
            mutating func frame() {
                pacer.update(
                    demand: Self.renderDemand(for: session.state), audioActive: audioActive,
                    peakValue: audioActive ? 0.3 : 0, now: now)
                if capturing {
                    standby.update(outputRunning: outputRunning, audioActive: audioActive, now: now)
                }
                idleHide.update(idle: isIdle, now: now)
            }

            /// Moves the clock, firing the session timer at each deadline
            /// like the coordinator's one-shot timer, and drawing frames.
            mutating func advance(_ seconds: TimeInterval, step: TimeInterval = 0.25) {
                let target = now + seconds
                var firings = 0
                while now < target {
                    let next = min(now + step, target)
                    while let deadline = session.nextDeadline, deadline <= next {
                        firings += 1
                        if firings > 1_000 {
                            storm = true
                            break
                        }
                        now = max(now, deadline)
                        session.tick(now: now)
                    }
                    if storm { break }
                    now = next
                    frame()
                }
                timerFirings += firings
            }

            mutating func setAudio(_ on: Bool) {
                audioActive = on
                session.setAudioActive(on, now: now)
                frame()
            }

            mutating func setOutput(_ running: Bool) {
                outputRunning = running
                frame()
            }

            /// Capture (re)started: history forgotten, as the coordinator does.
            mutating func startCapture() {
                capturing = true
                standby.reset()
                frame()
            }

            mutating func stopCapture() {
                capturing = false
                audioActive = false
                session.setAudioActive(false, now: now)
                frame()
            }

            mutating func hotkey() {
                session.toggleHotkeyPin(now: now)
                frame()
            }

            mutating func overlay(_ visible: Bool) {
                session.setOverlayVisible(visible, now: now)
                frame()
            }

            /// The tray button / "Show Shelf": like AppCoordinator, it shows
            /// a hidden island first.
            mutating func shelfButton() {
                if !session.isOverlayVisible { session.setOverlayVisible(true, now: now) }
                session.toggleShelfPinned(now: now)
                frame()
            }

            /// Stops everything and waits long enough for every timer
            /// (the longest idle delay is 5 minutes).
            mutating func settle() {
                if !session.isOverlayVisible { overlay(true) }
                if session.inputs.hotkeyPinned { hotkey() }
                if !capturing { startCapture() }
                setAudio(false)
                setOutput(false)
                advance(330)
            }

            /// Problems with the settled state; empty when it's right.
            func settledProblems() -> [String] {
                var problems: [String] = []
                if storm { problems.append("timer storm (a deadline that never commits)") }
                if session.state != .dormant { problems.append("stuck in \(session.state)") }
                if let deadline = session.nextDeadline { problems.append("session timer still pending at \(deadline)") }
                if pacer.rate != 0 { problems.append("still rendering at \(pacer.rate) fps") }
                if standby.decision != .standby { problems.append("capture never went to standby") }
                if standby.standbyDeadline != nil { problems.append("standby timer still pending") }
                if idleHide.isHidden != (config.idleDelay != nil) {
                    problems.append("idle hide \(idleHide.isHidden) with delay \(String(describing: config.idleDelay))")
                }
                if session.inputs.audioActive { problems.append("audio still marked active") }
                return problems
            }
        }

        /// The full scenario for one configuration.
        static func playThrough(_ config: Config) -> [String] {
            var rig = Rig(config)
            var problems: [String] = []
            rig.startCapture()
            rig.setOutput(true)
            rig.setAudio(true)
            rig.advance(3)
            if rig.session.state != .ambientPulse { problems.append("playing but \(rig.session.state)") }
            let ambientCap = RenderPacer.cap(for: .ambient, power: rig.pacer.power)
            if rig.pacer.rate != ambientCap {
                problems.append("ambient at \(rig.pacer.rate) fps, expected \(ambientCap)")
            }
            rig.hotkey()
            rig.advance(1)
            if !rig.session.state.isExpanded { problems.append("⌥N didn't open (\(rig.session.state))") }
            if let layout = rig.session.layout {
                // Open, either size, anywhere: on screen, never above its top.
                let rect = rig.session.metrics.contentRect(for: rig.session.state, in: layout)
                let screen = layout.screenFrame
                if rect.minX < screen.minX - 1e-6 || rect.maxX > screen.maxX + 1e-6
                    || rect.minY < screen.minY - 1e-6 || rect.maxY > screen.maxY + 1e-6
                {
                    problems.append("open island \(rect) leaves the screen \(screen)")
                }
                if config.style == .floating, rect.maxY > NotchMetrics.placementArea(in: layout).maxY + 1e-6 {
                    problems.append("floating island under the menu bar")
                }
                if rig.session.metrics.openSize != config.islandSize {
                    problems.append("open size \(rig.session.metrics.openSize), asked \(config.islandSize)")
                }
            }
            let fullCap = RenderPacer.cap(for: .full, power: rig.pacer.power)
            if rig.pacer.rate != fullCap { problems.append("open at \(rig.pacer.rate) fps, expected \(fullCap)") }
            rig.hotkey()
            rig.advance(1)
            if rig.session.state != .ambientPulse { problems.append("⌥N didn't close (\(rig.session.state))") }
            // Whatever is picked, the island never shows lyrics it can't have.
            if rig.capsuleShown.showsLyrics && !(config.lyrics && config.trackHasLyrics) {
                problems.append("capsule shows lyrics without any")
            }
            if rig.panelShown.showsLyrics && !(config.lyrics && config.trackHasLyrics) {
                problems.append("panel shows lyrics without any")
            }
            let motion = config.gentle.motionScale(hour: config.hour)
            let intensity = config.gentle.intensity(hour: config.hour)
            if !(0...1).contains(motion) || !(0...1).contains(intensity) {
                problems.append("gentle values out of range: \(motion) \(intensity)")
            }
            rig.settle()
            return problems + rig.settledProblems()
        }

        // MARK: Tests

        @Test func testThePairwiseTableCoversEveryPair() {
            let rows = Self.pairwiseRows
            let settings = Setting.allCases
            var missing = 0
            for (i, a) in settings.enumerated() {
                for b in settings[(i + 1)...] {
                    for va in 0..<a.levels {
                        for vb in 0..<b.levels where !rows.contains(where: { $0[a] == va && $0[b] == vb }) {
                            missing += 1
                        }
                    }
                }
            }
            XCTAssertEqual(missing, 0, "pairs not covered")
            XCTAssertGreaterThan(rows.count, 0)
            XCTAssertLessThan(rows.count, 200, "table should stay small")
            print("[settings] \(settings.count) settings, \(rows.count) pairwise rows")
        }

        @Test func testEveryPairwiseRowPlaysAndSettles() {
            var failures = 0
            for (index, config) in Self.pairwiseRows.enumerated() {
                let problems = Self.playThrough(config)
                if !problems.isEmpty {
                    failures += 1
                    XCTFail("row \(index): \(problems.joined(separator: "; "))\n  \(config)")
                    if failures > 5 { break }
                }
            }
            XCTAssertEqual(failures, 0)
        }

        /// Each setting flipped 200 times while capture starts and stops,
        /// audio comes and goes, ⌥N is pressed and the island is hidden and
        /// shown, all a few milliseconds apart. Then it must settle.
        @Test func testRapidFlipsWhileCaptureStartsAndStops() {
            let base = Self.pairwiseRows[0]
            var random = SeededRandom(seed: Harness.stressSeed(0xF11F))
            for setting in Setting.allCases {
                var rig = Rig(base)
                rig.startCapture()
                for flip in 0..<200 {
                    var next = rig.config
                    next[setting] = setting.levels > 2 ? Int.random(in: 0..<setting.levels, using: &random) : flip % 2
                    rig.apply(next)
                    if flip % 3 == 0 { rig.setAudio(!rig.audioActive) }
                    if flip % 4 == 0 { rig.setOutput(!rig.outputRunning) }
                    if flip % 5 == 0 { rig.capturing ? rig.stopCapture() : rig.startCapture() }
                    if flip % 7 == 0 { rig.startCapture() }  // a start on top of a start
                    if flip % 11 == 0 { rig.hotkey() }
                    if flip % 13 == 0 { rig.overlay(!rig.session.isOverlayVisible) }
                    rig.advance(Double(flip % 4 + 1) * 0.004, step: 0.004)
                    if rig.storm { break }
                    if rig.pacer.rate > RenderPacer.fullRate {
                        XCTFail("\(setting): \(rig.pacer.rate) fps")
                        break
                    }
                }
                rig.settle()
                let problems = rig.settledProblems()
                XCTAssertTrue(problems.isEmpty, "\(setting) after 200 flips: \(problems.joined(separator: "; "))")
            }
        }

        /// Start/stop in random order, with repeats and overlaps, 500 times:
        /// capture start/stop, the output device coming and going, the
        /// island hidden/shown, ⌥N, the shelf pin, drops switched on/off.
        @Test func testStartStopStressInRandomOrder() {
            var random = SeededRandom(seed: Harness.stressSeed(0x5EED))
            for round in 0..<4 {
                var rig = Rig(Self.pairwiseRows[round % Self.pairwiseRows.count])
                for _ in 0..<500 {
                    switch Int.random(in: 0..<9, using: &random) {
                    case 0: rig.startCapture()
                    case 1: rig.stopCapture()
                    case 2: rig.setAudio(true)
                    case 3: rig.setAudio(false)
                    case 4: rig.setOutput(Bool.random(using: &random))
                    case 5: rig.overlay(Bool.random(using: &random))
                    case 6: rig.hotkey()
                    case 7: rig.shelfButton()
                    default:
                        rig.session.setAcceptsDrops(Bool.random(using: &random), now: rig.now)
                        rig.frame()
                    }
                    rig.advance(Double(Int.random(in: 0...20, using: &random)) * 0.01, step: 0.01)
                    XCTAssertFalse(rig.storm, "timer storm")
                    if !rig.session.isOverlayVisible {
                        XCTAssertEqual(rig.session.state, .dormant, "hidden island must be dormant")
                    }
                    XCTAssertTrue(rig.pacer.rate >= 0 && rig.pacer.rate <= RenderPacer.fullRate)
                    if rig.storm { break }
                }
                // A shelf the user pinned stays open on purpose; one press of
                // the tray button has to close it.
                rig.settle()
                if rig.session.state == .activeShelf {
                    rig.shelfButton()
                    rig.advance(330)
                }
                let problems = rig.settledProblems()
                XCTAssertTrue(problems.isEmpty, "round \(round): \(problems.joined(separator: "; "))")
            }
        }
    }
}

/// Small deterministic generator (SplitMix64) so failures reproduce.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

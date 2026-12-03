import Foundation
import Testing

@testable import CoveCore

/// Behaviour that must not change, pinned to what the 2.3.8 baseline
/// (tag cove-baseline) does: saved-settings values and their fallbacks, a
/// fixed session through the state machine, the render-rate caps, idle-hide
/// timing, and the visualizer's output for fixed audio.
///
/// The tables were recorded from the generators below on the baseline. If
/// one of these fails, behaviour changed; that's a bug unless the change was
/// meant, and then the table is re-recorded on purpose: run these tests with
/// `COVE_GOLDEN_RECORD=<dir>` (each writes its actual table to
/// `<dir>/<name>.txt`), then `Cove-Harness/rerecord_goldens.py <dir> <this file>`.
extension CoveSuite {
    struct GoldenBehaviorTests {
        // MARK: Generators (each golden table is produced by one of these)

        typealias Settings = CoveSuite.SettingsCombinationTests
        typealias Rig = Settings.Rig

        /// Every persisted enum: its raw values (what's on disk) and what a
        /// missing, empty or unknown value turns into.
        static func persistedValues() -> [String] {
            func line<T: RawRepresentable & CaseIterable>(_ name: String, _ type: T.Type, _ decode: (String?) -> T)
                -> String
            where T.RawValue == String {
                let raws = T.allCases.map(\.rawValue)
                let roundTrip = raws.allSatisfy { decode($0).rawValue == $0 }
                return "\(name) [\(raws.joined(separator: ","))] default=\(decode(nil).rawValue)"
                    + " empty=\(decode("").rawValue) unknown=\(decode("Bars").rawValue) roundTrip=\(roundTrip)"
            }
            return [
                line("CapsuleContent", CapsuleContent.self, CapsuleContent.init(persisted:)),
                line("PanelLayout", PanelLayout.self, PanelLayout.init(persisted:)),
                line("PanelContent", PanelContent.self, PanelContent.init(persisted:)),
                line("OpenIslandSize", OpenIslandSize.self, { OpenIslandSize(persisted: $0) }),
                line("LyricLayout", LyricLayout.self, LyricLayout.init(persisted:)),
                line("LyricAlignment", LyricAlignment.self, LyricAlignment.init(persisted:)),
                line("LyricTextSize", LyricTextSize.self, LyricTextSize.init(persisted:)),
                line("LyricSweep", LyricSweep.self, LyricSweep.init(persisted:)),
                line("AudioReactMode", AudioReactMode.self, AudioReactMode.init(persisted:)),
                line("DisplayPreference", DisplayPreference.self, DisplayPreference.init(persisted:)),
                line("VisualizerStyle", VisualizerStyle.self, VisualizerStyle.init(persisted:)),
                line("VisualizerTheme", VisualizerTheme.self, VisualizerTheme.init(persisted:)),
                line("IslandStyle", IslandStyle.self, IslandStyle.init(persisted:)),
                line("IslandBackground", IslandBackground.self, IslandBackground.init(persisted:)),
                "IslandPlacement default=\(IslandPlacement(persisted: nil).persistedValue)"
                    + " garbage=\(IslandPlacement(persisted: "top left nan 3").persistedValue)"
                    + " presets=[\(IslandPlacement.presets.map(\.persistedValue).joined(separator: "|"))]",
                "IdleHideTimer default=\(IdleHideTimer.defaultDelay) choices=\(IdleHideTimer.choices.map { $0.map { "\($0)" } ?? "never" })"
                    + " persisted0=\(String(describing: IdleHideTimer(persisted: 0).delay))"
                    + " persisted-3=\(String(describing: IdleHideTimer(persisted: -3).delay))"
                    + " persisted99999=\(String(describing: IdleHideTimer(persisted: 99_999).delay))"
                    + " persistedNaN=\(String(describing: IdleHideTimer(persisted: .nan).delay))",
                "BeatPulse strengths=\(BeatPulse.strengths)",
                "LyricsTiming range=\(LyricsTiming.range) step=\(LyricsTiming.step)"
                    + " clamped(9)=\(LyricsTiming.clamped(9)) clamped(-9)=\(LyricsTiming.clamped(-9))"
                    + " clamped(0.33)=\(LyricsTiming.clamped(0.33)) clamped(nan)=\(LyricsTiming.clamped(.nan))",
            ]
        }

        /// A fixed session through the state machine, the pacer, capture standby
        /// and idle hide: the state after every step.
        static func stateMachineRun() -> [String] {
            var config = Settings.pairwiseRows[0]
            for setting in Settings.Setting.allCases { config[setting] = 0 }
            config[.lyrics] = 1
            config[.trackHasLyrics] = 1
            config[.shelfMod] = 1
            config[.hideWhenIdle] = 2  // 5 s
            var rig = Rig(config)
            let start = rig.now
            var lines: [String] = []
            func record(_ label: String) {
                let deadline = rig.session.nextDeadline.map { String(format: "%.3f", $0 - start) } ?? "-"
                lines.append(
                    String(format: "%8.3f ", rig.now - start) + label + " | \(rig.session.state)"
                        + " rate=\(rig.pacer.rate) standby=\(rig.standby.decision == .standby ? 1 : 0)"
                        + " hidden=\(rig.idleHide.isHidden ? 1 : 0) deadline=\(deadline)")
            }
            guard let layout = rig.session.layout else { return ["no layout"] }
            let notch = CGPoint(x: layout.notchRect.midX, y: layout.notchRect.midY)
            let away = CGPoint(x: layout.notchRect.midX, y: layout.notchRect.minY - 400)
            record("start")
            rig.advance(6)
            record("idle 6 s")
            rig.setOutput(true)
            record("output on")
            rig.setAudio(true)
            record("audio on")
            rig.advance(3)
            record("play 3 s")
            rig.session.pointerMoved(to: notch, now: rig.now)
            rig.frame()
            record("pointer on island")
            rig.advance(0.1)
            record("+0.1 s")
            rig.advance(1)
            record("+1 s")
            rig.session.pointerMoved(to: away, now: rig.now)
            rig.frame()
            record("pointer away")
            rig.advance(0.2)
            record("+0.2 s")
            rig.advance(1)
            record("+1 s")
            rig.hotkey()
            record("hotkey")
            rig.advance(1)
            record("+1 s")
            rig.hotkey()
            record("hotkey")
            rig.advance(1)
            record("+1 s")
            rig.shelfButton()
            record("tray")
            rig.advance(1)
            record("+1 s")
            rig.shelfButton()
            record("tray")
            rig.advance(1)
            record("+1 s")
            rig.session.setShelfHasItems(true, now: rig.now)
            rig.frame()
            record("shelf has items")
            rig.hotkey()
            record("hotkey")
            rig.advance(1)
            record("+1 s")
            rig.hotkey()
            record("hotkey")
            rig.advance(1)
            record("+1 s")
            rig.overlay(false)
            record("hide island")
            rig.advance(1)
            record("+1 s")
            rig.overlay(true)
            record("show island")
            rig.advance(1)
            record("+1 s")
            rig.setAudio(false)
            record("audio off")
            rig.advance(4)
            record("+4 s")
            rig.advance(2)
            record("+2 s")
            rig.advance(20)
            record("+20 s")
            rig.stopCapture()
            record("capture stop")
            rig.advance(30)
            record("+30 s")
            rig.startCapture()
            record("capture start")
            rig.setAudio(true)
            record("audio on")
            rig.advance(2)
            record("+2 s")
            rig.setAudio(false)
            rig.setOutput(false)
            record("audio + output off")
            rig.advance(330)
            record("+330 s")
            return lines
        }

        /// Render-rate caps for every demand and power profile, the idle drop,
        /// and what the gentle settings do to the profile and the motion.
        static func renderRates() -> [String] {
            var lines: [String] = []
            let demands: [(String, RenderDemand)] = [("none", .none), ("ambient", .ambient), ("full", .full)]
            for power in PowerProfile.allCases {
                let caps = demands.map { "\($0.0)=\(RenderPacer.cap(for: $0.1, power: power))" }
                lines.append("cap \(power) " + caps.joined(separator: " "))
            }
            lines.append(
                "cap default " + demands.map { "\($0.0)=\(RenderPacer.cap(for: $0.1))" }.joined(separator: " "))
            for power in PowerProfile.allCases {
                var pacer = RenderPacer()
                pacer.power = power
                var steps: [String] = []
                let script: [(Double, RenderDemand, Bool, Float)] = [
                    (0, .full, true, 0.6), (0.5, .full, true, 0.6), (1.0, .full, false, 0.6), (1.5, .full, false, 0.01),
                    (2.0, .full, false, 0), (2.7, .full, false, 0), (3.3, .full, false, 0), (4.0, .ambient, true, 0.4),
                    (4.5, .ambient, false, 0), (6.0, .ambient, false, 0), (7.0, .none, true, 0.5),
                ]
                for (time, demand, audio, peak) in script {
                    let rate = pacer.update(demand: demand, audioActive: audio, peakValue: peak, now: time)
                    steps.append("\(time):\(rate)/\(String(format: "%.4f", pacer.analysisInterval))")
                }
                lines.append("pace \(power) " + steps.joined(separator: " "))
            }
            for calm in [false, true] {
                for battery in [false, true] {
                    let policy = GentlePolicy(calmAtNight: calm, saveBattery: battery)
                    let profiles = PowerProfile.allCases.map { "\($0)->\(policy.effectiveProfile($0))" }
                    let motion = [0, 6, 7, 12, 21, 22, 23].map {
                        "\($0):\(String(format: "%.3f", policy.motionScale(hour: $0)))/\(String(format: "%.3f", policy.intensity(hour: $0)))"
                    }
                    lines.append(
                        "gentle calm=\(calm) battery=\(battery) " + profiles.joined(separator: " ") + " "
                            + motion.joined(separator: " "))
                }
            }
            return lines
        }

        /// When the idle island hides and comes back, for every delay.
        static func idleHideTimes() -> [String] {
            var lines: [String] = []
            for delay in IdleHideTimer.choices {
                var timer = IdleHideTimer(delay: delay)
                var events: [String] = []
                var hidden = timer.isHidden
                var time = 0.0
                func step(idle: Bool, to end: Double) {
                    while time < end - 1e-9 {
                        time += 0.05
                        _ = timer.update(idle: idle, now: time)
                        if timer.isHidden != hidden {
                            hidden = timer.isHidden
                            events.append(String(format: "%@@%.2f", hidden ? "hide" : "show", time))
                        }
                    }
                }
                step(idle: true, to: 400)
                step(idle: false, to: 401)
                step(idle: true, to: 410)
                timer.setDelay(3, idle: true, now: time)
                if timer.isHidden != hidden {
                    hidden = timer.isHidden
                    events.append(String(format: "setDelay3:%@@%.2f", hidden ? "hide" : "show", time))
                }
                step(idle: true, to: 420)
                timer.setDelay(nil, idle: true, now: time)
                if timer.isHidden != hidden {
                    hidden = timer.isHidden
                    events.append(String(format: "setDelayNever:%@@%.2f", hidden ? "hide" : "show", time))
                }
                step(idle: true, to: 425)
                lines.append(
                    "delay \(delay.map { "\($0)" } ?? "never"): "
                        + (events.isEmpty ? "never hides" : events.joined(separator: " ")))
            }
            return lines
        }

        /// The visualizer for fixed audio: per signal, how many frames were
        /// drawn and woke the gate, and the average screen values.
        static func visualizerSummary() throws -> [String] {
            var lines: [String] = []
            for signal in SyntheticSignal.allCases {
                let run = try PipelineSimulation.run(signal)
                var visualizing = 0
                var active = 0
                var level = 0.0
                var beat = 0.0
                var barSums = [Double](repeating: 0, count: 40)
                var compactSum = 0.0
                var peakSum = 0.0
                var maxBar = 0.0
                for line in run.lines {
                    let fields = line.split(separator: " ")
                    if fields[1] == "V" { visualizing += 1 }
                    if fields[2] == "A" { active += 1 }
                    level += Double(fields[4]) ?? 0
                    beat += Double(fields[5]) ?? 0
                    // fields: 0 frame,1 mode,2 gate,3 rate,4 level,5 beat, 6..<46 bands, 46..<86 bars,
                    // then compact, ambient, peaks, vertex count, checksum.
                    for i in 0..<40 {
                        let value = Double(fields[46 + i]) ?? 0
                        barSums[i] += value
                        maxBar = max(maxBar, value)
                    }
                    let compactCount = VisualizerGeometry.compactBarCount
                    for i in 0..<compactCount { compactSum += Double(fields[86 + i]) ?? 0 }
                    for i in 0..<40 { peakSum += Double(fields[86 + compactCount + 4 + i]) ?? 0 }
                }
                let frames = Double(run.lines.count)
                let bands = barSums.prefix(20).map { String(format: "%.3f", $0 / frames) }.joined(separator: ",")
                lines.append(
                    "\(signal.rawValue) frames=\(run.lines.count) drawn=\(visualizing) active=\(active)"
                        + String(
                            format: " level=%.4f beat=%.4f compact=%.4f peaks=%.4f max=%.4f", level / frames,
                            beat / frames,
                            compactSum / frames / Double(VisualizerGeometry.compactBarCount), peakSum / frames / 40,
                            maxBar)
                        + " bars=[\(bands)]")
            }
            return lines
        }

        // MARK: Tests

        private static func record(_ actual: [String], _ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["COVE_GOLDEN_RECORD"], !dir.isEmpty else { return }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? (actual.joined(separator: "\n") + "\n").write(
                toFile: dir + "/" + name + ".txt", atomically: true, encoding: .utf8)
        }

        private static func compare(_ actual: [String], _ expected: [String], _ name: String) {
            record(actual, name)
            XCTAssertEqual(actual.count, expected.count, "\(name): \(actual.count) lines, expected \(expected.count)")
            for (index, (got, want)) in zip(actual, expected).enumerated() where got != want {
                XCTFail("\(name) line \(index):\n  got      \(got)\n  expected \(want)")
            }
        }

        @Test func testSavedSettingValuesAndFallbacks() {
            Self.compare(Self.persistedValues(), Self.goldenPersisted, "goldenPersisted")
        }

        @Test func testStateMachineForAFixedSession() {
            Self.compare(Self.stateMachineRun(), Self.goldenStateMachine, "goldenStateMachine")
        }

        @Test func testRenderRateCapsAndGentleModes() {
            Self.compare(Self.renderRates(), Self.goldenRenderRates, "goldenRenderRates")
        }

        @Test func testIdleHideTiming() {
            Self.compare(Self.idleHideTimes(), Self.goldenIdleHide, "goldenIdleHide")
        }

        /// Counts may move by a few frames and averages by 0.01: the Mac's
        /// FFT (vDSP) and the portable one round differently. Anything
        /// larger is a change in what's drawn.
        @Test func testVisualizerOutputForFixedAudio() throws {
            let actual = try Self.visualizerSummary()
            Self.record(actual, "goldenVisualizer")
            XCTAssertEqual(actual.count, Self.goldenVisualizer.count)
            func numbers(_ line: String) -> [Double] {
                line.replacingOccurrences(of: "[", with: " ").replacingOccurrences(of: "]", with: " ")
                    .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "=" })
                    .compactMap { Double($0) }
            }
            for (got, want) in zip(actual, Self.goldenVisualizer) {
                XCTAssertEqual(got.split(separator: " ").first, want.split(separator: " ").first)
                let a = numbers(got)
                let b = numbers(want)
                XCTAssertEqual(a.count, b.count, "\(want.prefix(12)): different shape")
                for (index, (x, y)) in zip(a, b).enumerated() {
                    let tolerance = index < 3 ? 3.0 : 0.01  // frames, drawn, active
                    if abs(x - y) > tolerance {
                        XCTFail(
                            "\(want.prefix(12)) value \(index): \(x), expected \(y)\n  got      \(got)\n  expected \(want)"
                        )
                        break
                    }
                }
            }
        }

        /// The bar layouts every frame goes through, on awkward input: a bar
        /// count of 1, odd counts, more groups than bands, NaN, infinities,
        /// negatives and values over 1. Expected values follow the baseline
        /// code line for line (exact; these only copy, clamp or zero values).
        @Test func testBarLayoutEdgeCases() {
            let bands: [Float] = [0.25, .nan, 0.75, .infinity, 0.5, 1.75, -1, 0.125, 0.375, 0.0625, -.infinity]
            func symmetric(_ source: [Float], _ count: Int) -> [Float] {
                var out = [Float](repeating: 9, count: count)
                source.withUnsafeBufferPointer { src in
                    out.withUnsafeMutableBufferPointer { SpectrumMath.fillSymmetric(bands: src, into: $0) }
                }
                return out
            }
            func groups(_ source: [Float], _ count: Int) -> [Float] {
                var out = [Float](repeating: 9, count: count)
                source.withUnsafeBufferPointer { src in
                    out.withUnsafeMutableBufferPointer { SpectrumMath.fillGroups(bands: src, into: $0) }
                }
                return out
            }
            let symmetricCases: [(bars: Int, symmetric: [Float])] = [
                (bars: 1, symmetric: [1]),
                (bars: 2, symmetric: [1, 1]),
                (bars: 3, symmetric: [1, 1, 1]),
                (bars: 4, symmetric: [1, 0.75, 0.75, 1]),
                (bars: 5, symmetric: [1, 0.75, 0.75, 1, 1]),
                (bars: 8, symmetric: [0.375, 1, 0.75, 0.25, 0.25, 0.75, 1, 0.375]),
                (
                    bars: 16,
                    symmetric: [
                        0.0625, 0.375, 0.125, 1, 0.5, 0.75, 0, 0.25, 0.25, 0, 0.75, 0.5, 1, 0.125, 0.375, 0.0625,
                    ]
                ),
                (
                    bars: 40,
                    symmetric: [
                        0, 0.0625, 0.0625, 0.375, 0.375, 0.125, 0.125, 0, 0, 1, 0.5, 0.5, 0, 0, 0.75, 0.75, 0, 0, 0.25,
                        0.25, 0.25, 0.25, 0, 0, 0.75, 0.75, 0, 0, 0.5, 0.5, 1, 0, 0, 0.125, 0.125, 0.375, 0.375, 0.0625,
                        0.0625, 0,
                    ]
                ),
            ]
            for item in symmetricCases {
                XCTAssertEqual(symmetric(bands, item.bars), item.symmetric, "fillSymmetric into \(item.bars)")
            }
            let groupCases: [(groups: Int, values: [Float])] = [
                (groups: 1, values: [1]),
                (groups: 3, values: [0.75, 1, 0.375]),
                (groups: 4, values: [0.25, 0.75, 1, 0.375]),
                (groups: 8, values: [0.25, 0, 0.75, 0.5, 1, 0.125, 0.375, 0.0625]),
                (groups: 11, values: [0.25, 0, 0.75, 0, 0.5, 1, 0, 0.125, 0.375, 0.0625, 0]),
                (groups: 12, values: [0.25, 0.25, 0, 0.75, 0, 0.5, 1, 0, 0.125, 0.375, 0.0625, 0]),
            ]
            for item in groupCases {
                XCTAssertEqual(groups(bands, item.groups), item.values, "fillGroups into \(item.groups)")
            }
            XCTAssertEqual(symmetric([0.5, 0.25], 5), [0.25, 0.5, 0.5, 0.25, 0.25])
            XCTAssertEqual(groups([0.5, 0.25], 5), [0.5, 0.5, 0.5, 0.25, 0.25])
            XCTAssertEqual(symmetric([], 4), [0, 0, 0, 0])
            XCTAssertEqual(groups([], 3), [0, 0, 0])
            XCTAssertEqual(symmetric(bands, 0), [])
        }

        // MARK: Golden tables (recorded on cove-baseline)

        static let goldenPersisted: [String] = [
            "CapsuleContent [albumVisualizer,visualizer,lyrics,albumLyrics] default=albumVisualizer empty=albumVisualizer unknown=albumVisualizer roundTrip=true",
            "PanelLayout [immersive,classic] default=immersive empty=immersive unknown=immersive roundTrip=true",
            "PanelContent [lyricsVisualizer,lyrics,visualizer] default=lyricsVisualizer empty=lyricsVisualizer unknown=lyricsVisualizer roundTrip=true",
            // Added with the large island (new installs get large).
            "OpenIslandSize [standard,large] default=large empty=large unknown=large roundTrip=true",
            "LyricLayout [lineAndNext,scrolling] default=lineAndNext empty=lineAndNext unknown=lineAndNext roundTrip=true",
            "LyricAlignment [automatic,left,centre] default=automatic empty=automatic unknown=automatic roundTrip=true",
            "LyricTextSize [smaller,standard,larger] default=standard empty=standard unknown=standard roundTrip=true",
            "LyricSweep [smooth,wordByWord] default=smooth empty=smooth unknown=smooth roundTrip=true",
            "AudioReactMode [musicOnly,anyAudio] default=anyAudio empty=anyAudio unknown=anyAudio roundTrip=true",
            "DisplayPreference [automatic,main,followMouse] default=automatic empty=automatic unknown=automatic roundTrip=true",
            "VisualizerStyle [bars,mirror,wave,led] default=bars empty=bars unknown=bars roundTrip=true",
            "VisualizerTheme [aurora,sunset,neon,ocean,ember,prism,mono,albumArt] default=aurora empty=aurora unknown=aurora roundTrip=true",
            "IslandStyle [floating,attached] default=floating empty=floating unknown=floating roundTrip=true",
            "IslandBackground [midnight,glass,metallic,chrome,graphite,aurora,album] default=midnight empty=midnight unknown=midnight roundTrip=true",
            "IslandPlacement default=top center 0.5 1.0 garbage=top center 0.5 1.0 presets=[top left 0.0 1.0|top center 0.5 1.0|top right 1.0 1.0|top left 0.0 0.62|top right 1.0 0.62|bottom left 0.0 0.0|bottom center 0.5 0.0|bottom right 1.0 0.0]",
            "IdleHideTimer default=5.0 choices=[\"never\", \"3.0\", \"5.0\", \"10.0\", \"30.0\", \"60.0\", \"300.0\"] persisted0=nil persisted-3=nil persisted99999=Optional(3600.0) persistedNaN=nil",
            "BeatPulse strengths=[0.0, 0.5, 1.0, 1.6]",
            "LyricsTiming range=-2.0...2.0 step=0.1 clamped(9)=2.0 clamped(-9)=-2.0 clamped(0.33)=0.30000000000000004 clamped(nan)=0.0",
        ]

        static let goldenStateMachine: [String] = [
            "   0.000 start | Dormant rate=0.0 standby=0 hidden=0 deadline=-",
            "   6.000 idle 6 s | Dormant rate=0.0 standby=0 hidden=1 deadline=-",
            "   6.000 output on | Dormant rate=0.0 standby=0 hidden=1 deadline=-",
            "   6.000 audio on | Dormant rate=0.0 standby=0 hidden=1 deadline=6.120",
            "   9.000 play 3 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "   9.000 pointer on island | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "   9.100 +0.1 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  10.100 +1 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  10.100 pointer away | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  10.300 +0.2 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  11.300 +1 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  11.300 hotkey | Hover Telemetry rate=60.0 standby=0 hidden=0 deadline=-",
            "  12.300 +1 s | Hover Telemetry rate=60.0 standby=0 hidden=0 deadline=-",
            "  12.300 hotkey | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  13.300 +1 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  13.300 tray | Active Drop Shelf rate=60.0 standby=0 hidden=0 deadline=-",
            "  14.300 +1 s | Active Drop Shelf rate=60.0 standby=0 hidden=0 deadline=-",
            "  14.300 tray | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  15.300 +1 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  15.300 shelf has items | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  15.300 hotkey | Active Drop Shelf rate=60.0 standby=0 hidden=0 deadline=-",
            "  16.300 +1 s | Active Drop Shelf rate=60.0 standby=0 hidden=0 deadline=-",
            "  16.300 hotkey | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  17.300 +1 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  17.300 hide island | Dormant rate=0.0 standby=0 hidden=0 deadline=-",
            "  18.300 +1 s | Dormant rate=0.0 standby=0 hidden=0 deadline=-",
            "  18.300 show island | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=18.420",
            "  19.300 +1 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  19.300 audio off | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=20.900",
            "  23.300 +4 s | Ambient Pulse rate=0.0 standby=0 hidden=0 deadline=-",
            "  25.300 +2 s | Ambient Pulse rate=0.0 standby=0 hidden=0 deadline=-",
            "  45.300 +20 s | Ambient Pulse rate=0.0 standby=0 hidden=0 deadline=-",
            "  45.300 capture stop | Ambient Pulse rate=0.0 standby=0 hidden=0 deadline=-",
            "  75.300 +30 s | Ambient Pulse rate=0.0 standby=0 hidden=0 deadline=-",
            "  75.300 capture start | Ambient Pulse rate=0.0 standby=0 hidden=0 deadline=-",
            "  75.300 audio on | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=75.420",
            "  77.300 +2 s | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=-",
            "  77.300 audio + output off | Ambient Pulse rate=30.0 standby=0 hidden=0 deadline=78.900",
            " 407.300 +330 s | Ambient Pulse rate=0.0 standby=1 hidden=0 deadline=-",
        ]

        static let goldenRenderRates: [String] = [
            "cap normal none=0.0 ambient=30.0 full=60.0",
            "cap battery none=0.0 ambient=20.0 full=40.0",
            "cap lowPower none=0.0 ambient=15.0 full=30.0",
            "cap default none=0.0 ambient=30.0 full=60.0",
            "pace normal 0.0:60.0/0.0167 0.5:60.0/0.0167 1.0:60.0/0.0167 1.5:60.0/0.0167 2.0:60.0/0.0167 2.7:60.0/0.0167 3.3:0.0/0.1250 4.0:30.0/0.0333 4.5:30.0/0.0333 6.0:0.0/0.1250 7.0:0.0/0.1250",
            "pace battery 0.0:40.0/0.0250 0.5:40.0/0.0250 1.0:40.0/0.0250 1.5:40.0/0.0250 2.0:40.0/0.0250 2.7:40.0/0.0250 3.3:0.0/0.1250 4.0:20.0/0.0500 4.5:20.0/0.0500 6.0:0.0/0.1250 7.0:0.0/0.1250",
            "pace lowPower 0.0:30.0/0.0333 0.5:30.0/0.0333 1.0:30.0/0.0333 1.5:30.0/0.0333 2.0:30.0/0.0333 2.7:30.0/0.0333 3.3:0.0/0.1250 4.0:15.0/0.0667 4.5:15.0/0.0667 6.0:0.0/0.1250 7.0:0.0/0.1250",
            "gentle calm=false battery=false normal->normal battery->battery lowPower->lowPower 0:1.000/1.000 6:1.000/1.000 7:1.000/1.000 12:1.000/1.000 21:1.000/1.000 22:1.000/1.000 23:1.000/1.000",
            "gentle calm=false battery=true normal->normal battery->lowPower lowPower->lowPower 0:1.000/1.000 6:1.000/1.000 7:1.000/1.000 12:1.000/1.000 21:1.000/1.000 22:1.000/1.000 23:1.000/1.000",
            "gentle calm=true battery=false normal->normal battery->battery lowPower->lowPower 0:0.350/0.720 6:0.350/0.720 7:1.000/1.000 12:1.000/1.000 21:1.000/1.000 22:0.350/0.720 23:0.350/0.720",
            "gentle calm=true battery=true normal->normal battery->lowPower lowPower->lowPower 0:0.350/0.720 6:0.350/0.720 7:1.000/1.000 12:1.000/1.000 21:1.000/1.000 22:0.350/0.720 23:0.350/0.720",
        ]

        static let goldenIdleHide: [String] = [
            "delay never: hide@413.00 setDelayNever:show@420.00",
            "delay 3.0: hide@3.10 show@400.05 hide@404.05 setDelayNever:show@420.00",
            "delay 5.0: hide@5.10 show@400.05 hide@406.05 setDelayNever:show@420.00",
            "delay 10.0: hide@10.05 show@400.05 setDelay3:hide@410.00 setDelayNever:show@420.00",
            "delay 30.0: hide@30.05 show@400.05 setDelay3:hide@410.00 setDelayNever:show@420.00",
            "delay 60.0: hide@60.10 show@400.05 setDelay3:hide@410.00 setDelayNever:show@420.00",
            "delay 300.0: hide@300.05 show@400.05 setDelay3:hide@410.00 setDelayNever:show@420.00",
        ]

        static let goldenVisualizer: [String] = [
            "silence frames=79 drawn=72 active=0 level=0.0000 beat=0.0000 compact=0.0000 peaks=0.0000 max=0.0000 bars=[0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000,0.000]",
            "sweep frames=240 drawn=240 active=234 level=0.3530 beat=0.0640 compact=0.2288 peaks=0.3755 max=1.0000 bars=[0.041,0.084,0.102,0.108,0.112,0.123,0.124,0.138,0.158,0.165,0.209,0.254,0.288,0.380,0.446,0.456,0.426,0.405,0.373,0.361]",
            "noise frames=180 drawn=180 active=174 level=0.1729 beat=0.3254 compact=0.2995 peaks=0.5219 max=1.0000 bars=[0.658,0.631,0.601,0.577,0.554,0.529,0.495,0.470,0.433,0.400,0.383,0.339,0.309,0.289,0.269,0.249,0.230,0.214,0.199,0.154]",
            "beats frames=240 drawn=240 active=234 level=0.1020 beat=0.2788 compact=0.3323 peaks=0.6627 max=1.0000 bars=[0.244,0.233,0.225,0.209,0.195,0.189,0.180,0.153,0.154,0.131,0.136,0.567,0.767,0.711,0.451,0.556,0.621,0.645,0.653,0.620]",
            "suddenStop frames=538 drawn=528 active=450 level=0.0574 beat=0.1611 compact=0.1856 peaks=0.4027 max=1.0000 bars=[0.136,0.132,0.124,0.118,0.108,0.103,0.099,0.087,0.088,0.074,0.076,0.318,0.435,0.401,0.250,0.308,0.345,0.358,0.363,0.344]",
        ]
    }
}

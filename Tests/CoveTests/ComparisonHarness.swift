import Foundation
import Testing

@testable import CoveCore

/// Shared pieces for comparing two versions of Cove: the same scripted
/// session, the same synthetic audio, the same soak and the same
/// benchmarks, run on each version, with the results written to
/// `$COVE_HARNESS_OUT` so `Tests/Harness/compare.py` can line them up.
///
/// Without `COVE_HARNESS_OUT` these run as ordinary (short) tests.
///
/// Environment:
///   COVE_HARNESS_OUT    folder for traces, frames, soak and benchmark results
///   COVE_SEEDS          comma-separated seeds for the differential scenario
///   COVE_SOAK_SECONDS   soak length (default 3)
///   COVE_BENCH_REPS     repetitions per benchmark (default 1)
enum Harness {
    static let environment = ProcessInfo.processInfo.environment

    static var outputFolder: URL? {
        guard let path = environment["COVE_HARNESS_OUT"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func write(_ name: String, _ text: String) {
        guard let folder = outputFolder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    static func number(_ key: String, default fallback: Double) -> Double {
        environment[key].flatMap(Double.init) ?? fallback
    }

    /// Seeds from `COVE_SEEDS` ("1,2,0x2A"), or the given ones.
    static func seeds(default fallback: [UInt64]) -> [UInt64] {
        guard let raw = environment["COVE_SEEDS"], !raw.isEmpty else { return fallback }
        let parsed = raw.split(separator: ",").compactMap { part -> UInt64? in
            let text = part.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("0x") { return UInt64(text.dropFirst(2), radix: 16) }
            return UInt64(text)
        }
        return parsed.isEmpty ? fallback : parsed
    }

    /// `COVE_STRESS_SEED` mixed into a test's own seed, so one variable
    /// gives every stress test a different, reproducible stream. Unset, the
    /// test keeps its usual seed.
    static func stressSeed(_ usual: UInt64) -> UInt64 {
        guard let raw = environment["COVE_STRESS_SEED"], let extra = UInt64(raw) else { return usual }
        return usual ^ (extra &* 0x9E37_79B9_7F4A_7C15)
    }

    static func residentBytes() -> Int {
        #if os(Linux)
            if let text = try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8) {
                let fields = text.split(separator: " ")
                if fields.count > 1, let pages = Int(fields[1]) { return pages * Int(sysconf(Int32(_SC_PAGESIZE))) }
            }
            return 0
        #else
            return Int(ProcessMemory.physicalFootprintBytes() ?? 0)
        #endif
    }

    /// CPU time used by this process so far, in seconds.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        #if os(Linux)
            getrusage(__rusage_who_t(RUSAGE_SELF.rawValue), &usage)
        #else
            getrusage(RUSAGE_SELF, &usage)
        #endif
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        return user + system
    }

    static var underSanitizer: Bool {
        guard let handle = dlopen(nil, RTLD_NOW) else { return false }
        return dlsym(handle, "__asan_init") != nil || dlsym(handle, "__tsan_init") != nil
    }

    static func format(_ value: Float) -> String { String(format: "%.6f", Double(value)) }
    static func format(_ value: Double) -> String { String(format: "%.6f", value) }
}

// MARK: - Synthetic audio

/// Fixed test signals, sample-exact on every run (no wall clock, seeded noise).
enum SyntheticSignal: String, CaseIterable {
    case silence, sweep, noise, beats, suddenStop

    static let sampleRate = 48_000.0
    static let samplesPerFrame = 800  // one 60 Hz frame

    var frameCount: Int {
        switch self {
        case .silence: return 120
        case .sweep: return 240
        case .noise: return 180
        case .beats: return 240
        // 5 s of music, then 5 s of nothing: the gate waits 2.5 s and the
        // pacer 1.2 s more before drawing stops.
        case .suddenStop: return 600
        }
    }

    /// Samples for frame `frame`, or nil when the capture delivers nothing
    /// (ScreenCaptureKit goes quiet after a hard stop).
    func samples(frame: Int, noise: inout SignalNoise) -> [Float]? {
        let count = Self.samplesPerFrame
        var out = [Float](repeating: 0, count: count)
        let start = frame * count
        func time(_ i: Int) -> Double { Double(start + i) / Self.sampleRate }
        switch self {
        case .silence:
            return out
        case .sweep:
            // Log sweep 30 Hz -> 15 kHz over the whole signal.
            let duration = Double(frameCount * count) / Self.sampleRate
            let ratio = log(15_000.0 / 30.0)
            for i in 0..<count {
                let t = time(i)
                let phase = 2 * Double.pi * 30 * duration / ratio * (exp(t / duration * ratio) - 1)
                out[i] = Float(0.5 * sin(phase))
            }
            return out
        case .noise:
            for i in 0..<count { out[i] = 0.3 * noise.next() }
            return out
        case .beats:
            return Self.beatPattern(frame: frame, count: count, noise: &noise)
        case .suddenStop:
            if frame < frameCount / 2 { return Self.beatPattern(frame: frame, count: count, noise: &noise) }
            return nil
        }
    }

    /// A kick every half second (decaying 55 Hz), a hat on the off-beat,
    /// and a quiet 440 Hz tone underneath.
    private static func beatPattern(frame: Int, count: Int, noise: inout SignalNoise) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        let start = frame * count
        for i in 0..<count {
            let t = Double(start + i) / sampleRate
            let sinceKick = t.truncatingRemainder(dividingBy: 0.5)
            let kick = exp(-sinceKick * 18) * sin(2 * Double.pi * 55 * sinceKick)
            let sinceHat = (t + 0.25).truncatingRemainder(dividingBy: 0.5)
            let hat = sinceHat < 0.03 ? Double(noise.next()) * 0.25 * (1 - sinceHat / 0.03) : 0
            let tone = 0.08 * sin(2 * Double.pi * 440 * t)
            out[i] = Float(0.8 * kick + hat + tone)
        }
        return out
    }
}

/// Small seeded noise source (xorshift), values in [-1, 1].
struct SignalNoise {
    var state: UInt64
    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(state % 2_000_001) / 1_000_000 - 1
    }
}

// MARK: - The audio path, as the app runs it

/// The app's per-tick audio work, built from the same CoveCore pieces in
/// the same order: `AudioPipeline.tick()` (ring -> analyzer -> beat ->
/// activity gate -> pacer) and `SpectrumFrame.update` (symmetric bars,
/// groups, capsule and panel dynamics, peaks), then the Metal renderer's
/// CPU side (`VisualizerMeshBuilder`).
/// Heap calls per production call inside one tick, when the test runs with
/// `LD_PRELOAD=liballoccount.so` (Cove-Harness/alloccount, Linux). Without
/// it every mark is a no-op. The counter is per thread, so nothing else in
/// the process is counted.
enum AllocationProbe {
    typealias Reader = @convention(c) () -> UInt64
    static let reader: Reader? = {
        #if os(Linux)
            guard let symbol = dlsym(nil, "cove_thread_allocs") else { return nil }
            return unsafeBitCast(symbol, to: Reader.self)
        #else
            return nil
        #endif
    }()
    nonisolated(unsafe) static var enabled = false
    nonisolated(unsafe) static var counts: [String: UInt64] = [:]
    nonisolated(unsafe) private static var last: UInt64 = 0

    /// Starts a tick: nothing before this is counted.
    static func begin() {
        guard enabled, let reader else { return }
        last = reader()
    }

    /// Charges the heap calls since the previous mark to `label`.
    static func mark(_ label: StaticString) {
        guard enabled, let reader else { return }
        let now = reader()
        let delta = now - last
        if delta > 0 {
            enabled = false  // the dictionary update itself may allocate
            counts[label.description, default: 0] += delta
            enabled = true
        }
        last = reader()
    }
}

struct PipelineSimulation {
    static let barCount = 40

    let ring = SPSCRingBuffer(minimumCapacity: 48_000)
    let analyzer: SpectrumAnalyzer
    var detector = BeatDetector()
    // Same parameters as AudioPipeline.activityGate.
    var gate = ActivityGate(onLevel: 0.0035, offLevel: 0.0021, riseDelay: 0.1, fallDelay: 2.5)
    var pacer = RenderPacer()
    var barDynamics = LevelDynamics(count: PipelineSimulation.barCount, tuning: .panel)
    var compactDynamics = LevelDynamics(count: VisualizerGeometry.compactBarCount, tuning: .capsule)
    var barsRaw = [Float](repeating: 0, count: PipelineSimulation.barCount)
    var compactRaw = [Float](repeating: 0, count: VisualizerGeometry.compactBarCount)
    var bars = [Float](repeating: 0, count: PipelineSimulation.barCount)
    var compact = [Float](repeating: 0, count: VisualizerGeometry.compactBarCount)
    var ambient = [Float](repeating: 0, count: 4)
    var peaks = [Float](repeating: 0, count: PipelineSimulation.barCount)
    var holds = [Float](repeating: 0, count: PipelineSimulation.barCount)
    var velocities = [Float](repeating: 0, count: PipelineSimulation.barCount)
    var beat: Float = 0
    var level: Float = 0
    var maxValue: Float = 0
    var visualizing = false
    var ticksWithoutSamples = 0
    var mesh = VisualizerMeshBuilder()
    var blender = PaletteBlender(palette: VisualizerTheme.aurora.palette)
    var demand: RenderDemand = .full
    var style: VisualizerStyle = .bars

    init() throws {
        analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration())
    }

    /// What the capture callback does: samples into the ring.
    func capture(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { _ = ring.write($0) }
    }

    /// One tick at `now`, `elapsed` seconds after the last.
    mutating func tick(now: TimeInterval, elapsed: TimeInterval) {
        AllocationProbe.begin()
        let received = analyzer.pull(from: ring)
        if received == 0 {
            ticksWithoutSamples += 1
            if Double(ticksWithoutSamples) * max(elapsed, 1.0 / 60) >= 0.1 {
                analyzer.pushSilence(count: analyzer.configuration.fftSize)
            }
        } else {
            ticksWithoutSamples = 0
        }
        AllocationProbe.mark("SpectrumAnalyzer.pull/pushSilence")
        if visualizing {
            analyzer.analyze(deltaTime: Float(elapsed))
            level = analyzer.rms
            AllocationProbe.mark("SpectrumAnalyzer.analyze")
            _ = detector.process(amplitudes: analyzer.bandAmplitudes, deltaTime: elapsed, now: now)
            AllocationProbe.mark("BeatDetector.process")
            updateFrame(bands: analyzer.bands, level: level, deltaTime: Float(elapsed))
            AllocationProbe.mark("SpectrumFrame.update (SpectrumMath + LevelDynamics)")
            let pulse = detector.pulse
            beat = pulse.isFinite ? min(max(pulse, 0), 1) : 0
        } else {
            level = analyzer.measureLevel()
            AllocationProbe.mark("SpectrumAnalyzer.measureLevel")
        }
        _ = gate.update(level: level, now: now)
        AllocationProbe.mark("ActivityGate.update")
        let rate = pacer.update(demand: demand, audioActive: gate.isActive, peakValue: maxValue, now: now)
        AllocationProbe.mark("RenderPacer.update")
        let nowVisualizing = rate > 0
        if !nowVisualizing && visualizing {
            detector.reset()
            beat = 0
        }
        visualizing = nowVisualizing
        if visualizing {
            let palette = blender.advance(deltaTime: elapsed)
            AllocationProbe.mark("PaletteBlender.advance")
            mesh.build(
                style: style, values: bars, peaks: peaks, size: CGSize(width: 290, height: 46),
                beat: beat, palette: palette)
            AllocationProbe.mark("VisualizerMeshBuilder.build")
        }
    }

    /// `SpectrumFrame.update`.
    private mutating func updateFrame(bands: [Float], level: Float, deltaTime: Float) {
        bands.withUnsafeBufferPointer { source in
            barsRaw.withUnsafeMutableBufferPointer { SpectrumMath.fillSymmetric(bands: source, into: $0) }
            ambient.withUnsafeMutableBufferPointer { SpectrumMath.fillGroups(bands: source, into: $0) }
            compactRaw.withUnsafeMutableBufferPointer { SpectrumMath.fillSymmetric(bands: source, into: $0) }
        }
        compactRaw.withUnsafeBufferPointer { compactDynamics.process($0, beat: beat, deltaTime: deltaTime) }
        for i in compact.indices { compact[i] = compactDynamics.output[i] }
        barsRaw.withUnsafeBufferPointer { barDynamics.process($0, beat: beat, deltaTime: deltaTime) }
        for i in bars.indices { bars[i] = barDynamics.output[i] }
        bars.withUnsafeBufferPointer { values in
            peaks.withUnsafeMutableBufferPointer { p in
                holds.withUnsafeMutableBufferPointer { h in
                    velocities.withUnsafeMutableBufferPointer { v in
                        SpectrumMath.updatePeaks(
                            values: values, peaks: p, holds: h, velocities: v, deltaTime: deltaTime)
                    }
                }
            }
        }
        var largest: Float = 0
        for value in bars where value > largest { largest = value }
        for value in peaks where value > largest { largest = value }
        maxValue = largest
    }

    var meshChecksum: Double {
        var sum = 0.0
        for (i, value) in mesh.vertices.enumerated() { sum += Double(value) * Double(i % 7 + 1) }
        return sum
    }

    /// One line per frame: everything the screen would show.
    func frameLine(_ frame: Int) -> String {
        var parts = [
            "\(frame)", visualizing ? "V" : "P", gate.isActive ? "A" : "-",
            Harness.format(pacer.rate), Harness.format(level), Harness.format(beat),
        ]
        parts.append(contentsOf: analyzer.bands.map(Harness.format))
        parts.append(contentsOf: bars.map(Harness.format))
        parts.append(contentsOf: compact.map(Harness.format))
        parts.append(contentsOf: ambient.map(Harness.format))
        parts.append(contentsOf: peaks.map(Harness.format))
        parts.append("\(mesh.vertexCount)")
        parts.append(String(format: "%.4f", meshChecksum))
        return parts.joined(separator: " ")
    }

    /// Runs a whole signal, returning its frame lines and the time spent in
    /// the app's code (signal synthesis excluded).
    /// `probeFrom`: count heap calls (AllocationProbe) from that frame on,
    /// so one-time setup in the first frames isn't charged.
    static func run(
        _ signal: SyntheticSignal, style: VisualizerStyle = .bars,
        probeFrom: Int? = nil
    ) throws -> (lines: [String], nanoseconds: UInt64) {
        // Audio arrives like the capture callback delivers it: one 1/60 s
        // chunk (800 samples) at a time. Ticks run on AudioPipeline's
        // schedule: the next one `pacer.analysisInterval` after the last
        // (1/60 s while drawing, 0.125 s while probing), and each pulls
        // whatever piled up in the ring since. One output line per tick.
        var sim = try PipelineSimulation()
        sim.style = style
        var noise = SignalNoise(state: 0xC0FE_0001)
        var lines: [String] = []
        lines.reserveCapacity(signal.frameCount)
        var spent: UInt64 = 0
        let chunk = 1.0 / 60
        let end = Double(signal.frameCount) * chunk
        var chunkIndex = 0
        var tickTime = 0.0
        var lastTick = -chunk
        var tick = 0
        while tickTime < end - 1e-9 {
            AllocationProbe.enabled = probeFrom.map { tick >= $0 } ?? false
            while chunkIndex < signal.frameCount, Double(chunkIndex) * chunk <= tickTime + 1e-9 {
                let wasEnabled = AllocationProbe.enabled
                AllocationProbe.enabled = false  // the generator itself allocates
                let samples = signal.samples(frame: chunkIndex, noise: &noise)
                AllocationProbe.enabled = wasEnabled
                let start = DispatchTime.now().uptimeNanoseconds
                AllocationProbe.begin()
                if let samples { sim.capture(samples) }
                AllocationProbe.mark("SPSCRingBuffer.write (capture callback)")
                spent += DispatchTime.now().uptimeNanoseconds - start
                chunkIndex += 1
            }
            let start = DispatchTime.now().uptimeNanoseconds
            sim.tick(now: 1_000 + tickTime, elapsed: min(max(tickTime - lastTick, 0), 0.25))
            spent += DispatchTime.now().uptimeNanoseconds - start
            AllocationProbe.enabled = false
            lines.append(sim.frameLine(tick))
            lastTick = tickTime
            tickTime += sim.pacer.analysisInterval
            tick += 1
        }
        return (lines, spent)
    }
}

// MARK: - The checks

extension CoveSuite {
    @Suite(.serialized)
    struct ComparisonHarnessTests {
        typealias Settings = CoveSuite.SettingsCombinationTests
        typealias Rig = Settings.Rig

        // MARK: Differential scenario

        /// A seeded run of 2 000 operations: show/hide, ⌥N, capture
        /// start/stop, output on/off, setting flips, shelf add/remove/prune,
        /// the tray button, the Shelf mod switched on and off. Returns every
        /// operation with the state after it, every state change in between,
        /// and the final state.
        static func differentialTrace(seed: UInt64, operations: Int = 2_000) -> [String] {
            var random = SeededRandom(seed: seed)
            var rig = Rig(Settings.pairwiseRows[Int(seed % UInt64(Settings.legacyRowCount))])
            let start = rig.now
            let pool = (0..<40).map { URL(fileURLWithPath: "/cove-differential/file-\($0).txt") }
            var existing = Set(pool)
            var shelf = ShelfModel()
            var trace = ["seed \(seed)"]
            var lastState = rig.session.state

            func snapshot() -> String {
                let state = rig.session.state
                return "\(state) vis=\(rig.session.isOverlayVisible ? 1 : 0) rate=\(Harness.format(rig.pacer.rate))"
                    + " standby=\(rig.standby.decision == .standby ? 1 : 0) hidden=\(rig.idleHide.isHidden ? 1 : 0)"
                    + " audio=\(rig.audioActive ? 1 : 0) out=\(rig.outputRunning ? 1 : 0) cap=\(rig.capturing ? 1 : 0)"
                    + " pin=\(rig.session.inputs.shelfPinned ? 1 : 0) hot=\(rig.session.inputs.hotkeyPinned ? 1 : 0)"
                    + " drops=\(rig.config.acceptsDrops ? 1 : 0) shelf=\(shelf.count)"
            }

            func time() -> String { String(format: "%.3f", rig.now - start) }

            func advance(_ seconds: TimeInterval) {
                var left = seconds
                while left > 1e-9 {
                    let step = min(0.05, left)
                    rig.advance(step, step: step)
                    left -= step
                    if rig.session.state != lastState {
                        trace.append("  t=\(time()) \(lastState) -> \(rig.session.state)")
                        lastState = rig.session.state
                    }
                    if rig.storm {
                        trace.append("  STORM")
                        return
                    }
                }
            }

            for index in 0..<operations {
                let roll = Int.random(in: 0..<100, using: &random)
                let label: String
                switch roll {
                case 0..<8:
                    rig.overlay(!rig.session.isOverlayVisible)
                    label = "overlay"
                case 8..<16:
                    rig.hotkey()
                    label = "hotkey"
                case 16..<22:
                    rig.startCapture()
                    label = "captureStart"
                case 22..<28:
                    rig.stopCapture()
                    label = "captureStop"
                case 28..<36:
                    let on = Bool.random(using: &random)
                    rig.setOutput(on)
                    label = "output \(on)"
                case 36..<48:
                    let on = Bool.random(using: &random)
                    rig.setAudio(on)
                    label = "audio \(on)"
                case 48..<64:
                    let setting = Settings.Setting.legacyCases.randomElement(using: &random)!
                    let level = Int.random(in: 0..<setting.levels, using: &random)
                    var next = rig.config
                    next[setting] = level
                    rig.apply(next)
                    if setting == .shelfMod, next.acceptsDrops {
                        rig.session.setShelfHasItems(shelf.count > 0, now: rig.now)
                    }
                    label = "set \(setting)=\(level)"
                case 64..<74:
                    let count = Int.random(in: 1...5, using: &random)
                    let picks = (0..<count).map { _ in pool.randomElement(using: &random)! }
                    let added = shelf.add(picks, accepting: rig.config.acceptsDrops)
                    rig.session.setShelfHasItems(shelf.count > 0, now: rig.now)
                    rig.frame()
                    label = "shelfAdd \(count) +\(added)"
                case 74..<80:
                    let index = shelf.count > 0 ? Int.random(in: 0..<shelf.count, using: &random) : -1
                    shelf.remove(at: index)
                    rig.session.setShelfHasItems(shelf.count > 0, now: rig.now)
                    rig.frame()
                    label = "shelfRemove \(index)"
                case 80..<84:
                    for url in pool where Int.random(in: 0..<8, using: &random) == 0 { existing.remove(url) }
                    if Int.random(in: 0..<3, using: &random) == 0 { existing = Set(pool) }
                    let removed = shelf.prune(existing: existing)
                    rig.session.setShelfHasItems(shelf.count > 0, now: rig.now)
                    rig.frame()
                    label = "shelfPrune -\(removed)"
                case 84..<90:
                    rig.shelfButton()
                    label = "tray"
                case 90..<95:
                    var next = rig.config
                    next[.shelfMod] = next.acceptsDrops ? 0 : 1
                    rig.apply(next)
                    if next.acceptsDrops { rig.session.setShelfHasItems(shelf.count > 0, now: rig.now) }
                    label = "mod shelf \(next.acceptsDrops ? "on" : "off")"
                default:
                    label = "wait"
                }
                if rig.session.state != lastState {
                    trace.append("  t=\(time()) \(lastState) -> \(rig.session.state)")
                    lastState = rig.session.state
                }
                trace.append("\(index) t=\(time()) \(label) | \(snapshot())")
                let wait =
                    roll >= 95
                    ? Double(Int.random(in: 1...120, using: &random))
                    : Double(Int.random(in: 0...10, using: &random)) * 0.05
                advance(wait)
                if rig.storm { break }
            }
            trace.append("final t=\(time()) | \(snapshot()) timerFirings=\(rig.timerFirings)")
            return trace
        }

        @Test func testDifferentialScenarioIsDeterministicAndSettles() {
            let seeds = Harness.seeds(default: [1, 2, 3])
            var log: [String] = []
            for seed in seeds {
                let trace = Self.differentialTrace(seed: seed)
                XCTAssertEqual(trace, Self.differentialTrace(seed: seed), "seed \(seed): same seed, different run")
                XCTAssertFalse(trace.contains("  STORM"), "seed \(seed): timer storm")
                XCTAssertTrue(trace.last?.hasPrefix("final") == true, "seed \(seed): stopped early")
                Harness.write("trace-\(seed).txt", trace.joined(separator: "\n") + "\n")
                log.append(
                    "seed \(seed): \(trace.count) lines, \(trace.filter { $0.contains(" -> ") }.count) transitions")
            }
            Harness.write("seeds.txt", log.joined(separator: "\n") + "\n")
            print("[differential] " + log.joined(separator: "; "))
        }

        // MARK: Simulation

        @Test func testSyntheticAudioThroughThePipeline() throws {
            var timing: [String] = []
            for signal in SyntheticSignal.allCases {
                let first = try PipelineSimulation.run(signal)
                let second = try PipelineSimulation.run(signal)
                XCTAssertEqual(first.lines, second.lines, "\(signal): not deterministic")
                Harness.write("sim-\(signal.rawValue).txt", first.lines.joined(separator: "\n") + "\n")
                // Best of several runs: the least disturbed by the machine.
                var best = min(first.nanoseconds, second.nanoseconds)
                let runs = Harness.outputFolder == nil ? 0 : 5
                for _ in 0..<runs { best = min(best, try PipelineSimulation.run(signal).nanoseconds) }
                timing.append("\(signal.rawValue) \(best)")
                // Sanity on what each signal must do.
                let last = first.lines.last ?? ""
                switch signal {
                case .silence:
                    XCTAssertTrue(
                        first.lines.allSatisfy { $0.split(separator: " ")[2] == "-" }, "silence woke the gate")
                case .suddenStop:
                    XCTAssertTrue(
                        last.split(separator: " ")[1] == "P",
                        "still visualizing after the music stopped: \(last.prefix(60))")
                default:
                    XCTAssertTrue(
                        first.lines.contains { $0.split(separator: " ")[2] == "A" }, "\(signal) never woke the gate")
                }
            }
            for style in VisualizerStyle.allCases {
                let run = try PipelineSimulation.run(.beats, style: style)
                Harness.write("sim-style-\(style.rawValue).txt", run.lines.joined(separator: "\n") + "\n")
            }
            Harness.write("sim-timing.txt", timing.joined(separator: "\n") + "\n")
        }

        // MARK: Soak

        /// Simulated playback with random settings flips for
        /// `COVE_SOAK_SECONDS` of wall time (3 s by default). Memory sampled
        /// in ten windows must stay within 5 % of the first window after
        /// warm-up, and CPU per frame must not climb.
        @Test func testSoakWithRandomFlips() throws {
            let seconds = Harness.number("COVE_SOAK_SECONDS", default: 3)
            var sim = try PipelineSimulation()
            var rig = Rig(Settings.pairwiseRows[0])
            var random = SeededRandom(seed: Harness.stressSeed(0x50AC))
            var noise = SignalNoise(state: 0x50AC)
            let windows = 10
            let windowLength = seconds / Double(windows)
            var memory: [Int] = []
            var cpuPerFrame: [Double] = []
            var frame = 0
            var signal = SyntheticSignal.beats
            var signalFrame = 0
            let dt = 1.0 / 60
            let wallStart = DispatchTime.now().uptimeNanoseconds
            // Warm-up so one-time allocations don't count as growth.
            for _ in 0..<600 {
                if let s = signal.samples(frame: signalFrame, noise: &noise) { sim.capture(s) }
                sim.tick(now: Double(frame) * dt, elapsed: dt)
                frame += 1
                signalFrame = (signalFrame + 1) % signal.frameCount
            }
            for window in 0..<windows {
                let cpuStart = Harness.cpuSeconds()
                let framesStart = frame
                let windowEnd = wallStart + UInt64((Double(window + 1) * windowLength) * 1e9)
                while DispatchTime.now().uptimeNanoseconds < windowEnd {
                    for _ in 0..<60 {
                        if let s = signal.samples(frame: signalFrame, noise: &noise) { sim.capture(s) }
                        sim.tick(now: Double(frame) * dt, elapsed: dt)
                        frame += 1
                        signalFrame += 1
                        if signalFrame >= signal.frameCount {
                            signalFrame = 0
                            signal = SyntheticSignal.allCases.randomElement(using: &random)!
                        }
                    }
                    // A settings flip, a style change, the island opening or closing.
                    let setting = Settings.Setting.legacyCases.randomElement(using: &random)!
                    var next = rig.config
                    next[setting] = Int.random(in: 0..<setting.levels, using: &random)
                    rig.apply(next)
                    if Int.random(in: 0..<4, using: &random) == 0 { rig.hotkey() }
                    rig.setAudio(sim.gate.isActive)
                    rig.advance(1, step: 0.25)
                    sim.style = VisualizerStyle.allCases.randomElement(using: &random)!
                    sim.demand =
                        Rig.renderDemand(for: rig.session.state) == .none
                        ? .ambient : Rig.renderDemand(for: rig.session.state)
                    if Int.random(in: 0..<10, using: &random) == 0 {
                        sim.blender.retarget(VisualizerTheme.allCases.randomElement(using: &random)!.palette)
                    }
                    XCTAssertFalse(rig.storm, "timer storm")
                }
                let frames = max(frame - framesStart, 1)
                cpuPerFrame.append((Harness.cpuSeconds() - cpuStart) / Double(frames))
                memory.append(Harness.residentBytes())
            }
            let base = Double(memory[0])
            let peak = Double(memory.max() ?? 0)
            let growth = base > 0 ? (peak - base) / base : 0
            let early = cpuPerFrame.prefix(3).reduce(0, +) / 3
            let late = cpuPerFrame.suffix(3).reduce(0, +) / 3
            var report = [
                "seconds \(seconds)", "frames \(frame)", "growth \(String(format: "%.4f", growth))",
                "cpu_early_us \(String(format: "%.3f", early * 1e6))",
                "cpu_late_us \(String(format: "%.3f", late * 1e6))",
            ]
            report.append("memory " + memory.map(String.init).joined(separator: " "))
            report.append("cpu_us " + cpuPerFrame.map { String(format: "%.3f", $0 * 1e6) }.joined(separator: " "))
            Harness.write("soak.txt", report.joined(separator: "\n") + "\n")
            print("[soak] " + report.prefix(5).joined(separator: ", "))
            if !Harness.underSanitizer {
                XCTAssertLessThan(growth, 0.05, "memory grew \(growth * 100) %")
                // Short runs are dominated by noise; the CPU trend is judged on real soaks.
                if seconds >= 60 { XCTAssertLessThan(late, early * 1.15 + 2e-6, "CPU per frame climbed") }
            }
        }

        // MARK: Benchmarks

        /// FFT, ring buffer and render pacing, each `COVE_BENCH_REPS` times.
        /// Results (ns per repetition) go to bench.txt. The shelf prune
        /// benchmark is in CoveModShelfTests, next to the real store.
        /// Heap calls per frame on the audio -> visualizer path, by production
        /// call. Only measures under LD_PRELOAD=liballoccount.so (Linux);
        /// otherwise it records that it didn't run. The capture write (the
        /// audio callback's only job) must never allocate.
        @Test func testPerFrameAllocations() throws {
            guard AllocationProbe.reader != nil else {
                Harness.write("alloc.txt", "not measured (run with LD_PRELOAD=liballoccount.so)\n")
                return
            }
            var lines: [String] = []
            let warmUp = 60
            for signal in SyntheticSignal.allCases {
                for style in VisualizerStyle.allCases {
                    AllocationProbe.counts = [:]
                    let run = try PipelineSimulation.run(signal, style: style, probeFrom: warmUp)
                    let frames = run.lines.count - warmUp
                    let total = AllocationProbe.counts.values.reduce(0, +)
                    let detail = AllocationProbe.counts.sorted { $0.key < $1.key }
                        .map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                    lines.append(
                        "\(signal.rawValue) \(style.rawValue) frames=\(frames) allocs=\(total)"
                            + String(format: " per_frame=%.2f", Double(total) / Double(max(frames, 1)))
                            + (detail.isEmpty ? "" : " | " + detail))
                    XCTAssertNil(
                        AllocationProbe.counts["SPSCRingBuffer.write (capture callback)"],
                        "the capture write allocated (\(signal), \(style))")
                }
            }
            Harness.write("alloc.txt", lines.joined(separator: "\n") + "\n")
        }

        @Test func testHotPathBenchmarks() throws {
            let reps = max(Int(Harness.number("COVE_BENCH_REPS", default: 1)), 1)
            var lines: [String] = []
            func bench(_ name: String, _ body: () -> Void) {
                var samples: [UInt64] = []
                for _ in 0..<reps {
                    let start = DispatchTime.now().uptimeNanoseconds
                    body()
                    samples.append(DispatchTime.now().uptimeNanoseconds - start)
                }
                lines.append("\(name) " + samples.map(String.init).joined(separator: " "))
            }

            let analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration())
            var noise = SignalNoise(state: 99)
            let chunk = (0..<800).map { _ in 0.3 * noise.next() }
            bench("fft") {
                for _ in 0..<1_000 {
                    chunk.withUnsafeBufferPointer { analyzer.push($0) }
                    analyzer.analyze()
                }
                XCTAssertEqual(analyzer.bands.count, 40)
            }

            let ring = SPSCRingBuffer(minimumCapacity: 16_384)
            var scratch = [Float](repeating: 0, count: 512)
            let block = [Float](repeating: 0.25, count: 512)
            bench("ring") {
                var moved = 0
                for _ in 0..<20_000 {
                    moved += block.withUnsafeBufferPointer { ring.write($0) }
                    moved += scratch.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: 512) }
                }
                XCTAssertEqual(moved, 20_000 * 1_024)
            }

            bench("pacer") {
                var pacer = RenderPacer()
                var total = 0.0
                for i in 0..<200_000 {
                    let demand: RenderDemand = i % 3 == 0 ? .full : (i % 3 == 1 ? .ambient : .none)
                    total += pacer.update(
                        demand: demand, audioActive: i % 5 != 0, peakValue: Float(i % 10) / 10,
                        now: Double(i) / 60)
                }
                XCTAssertGreaterThan(total, 0)
            }

            Harness.write("bench.txt", lines.joined(separator: "\n") + "\n")
            for line in lines { print("[bench] \(line.prefix(120))") }
        }
    }
}

/// The shelf the way the island sees it: only whether it holds anything
/// reaches the session. The Shelf mod's store is in its own module, which
/// CoveTests can't import, so this keeps its rules that matter here
/// (capacity, one entry per file, prune what's gone). The real store gets
/// its own differential trace and benchmark in CoveModShelfTests.
struct ShelfModel {
    private(set) var items: [URL] = []
    let capacity: Int

    init(capacity: Int = 24) { self.capacity = capacity }

    var count: Int { items.count }

    mutating func add(_ urls: [URL], accepting: Bool) -> Int {
        guard accepting else { return 0 }
        var added = 0
        for url in urls where items.count < capacity && !items.contains(url) {
            items.append(url)
            added += 1
        }
        return added
    }

    mutating func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
    }

    mutating func prune(existing: Set<URL>) -> Int {
        let before = items.count
        items.removeAll { !existing.contains($0) }
        return before - items.count
    }
}

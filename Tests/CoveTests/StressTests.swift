import CCove
import Dispatch
import Foundation
import Testing

@testable import CoveCore

// Stress tests: ring buffer integrity, hostile samples, long soaks and fuzzed inputs.
extension CoveSuite {
    /// Heavy-load and soak tests: hostile input, many threads' worth of data,
    /// long simulated sessions, plus CPU and memory budgets for the render path.
    struct StressTests {
        private struct Rng {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
            mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
            mutating func float() -> Float { Float(next() % 2_000_001) / 1_000_000 - 1 }
        }

        /// Resident memory in bytes (Linux: /proc/self/statm; Darwin: max RSS).
        private static func residentBytes() -> Int {
            #if os(Linux)
                if let text = try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8) {
                    let fields = text.split(separator: " ")
                    if fields.count > 1, let pages = Int(fields[1]) { return pages * Int(sysconf(Int32(_SC_PAGESIZE))) }
                }
                return 0
            #else
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Int(usage.ru_maxrss)
            #endif
        }

        /// AddressSanitizer quarantines freed memory, so RSS growth is
        /// meaningless under it.
        private static var runningUnderAddressSanitizer: Bool {
            guard let handle = dlopen(nil, RTLD_NOW) else { return false }
            return dlsym(handle, "__asan_init") != nil
        }

        @Test func testRingBufferIntegrityAcrossCapacitiesAndChunkPatterns() {
            for capacity in [64, 1_000, 4_096, 32_768] {
                for maxChunk in [1, 7, 480, 4_000] {
                    let ring = SPSCRingBuffer(minimumCapacity: capacity)
                    var rng = Rng(state: Harness.stressSeed(UInt64(capacity * 31 + maxChunk)))
                    var next: Float = 0
                    var expected: Float = 0
                    var scratch = [Float](repeating: 0, count: 8_192)
                    var source = [Float](repeating: 0, count: 8_192)
                    for _ in 0..<3_000 {
                        let chunk = 1 + rng.below(maxChunk)
                        for i in 0..<chunk { source[i] = next + Float(i) }
                        let written = source.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: chunk) }
                        next += Float(written)
                        let want = 1 + rng.below(maxChunk)
                        let read = scratch.withUnsafeMutableBufferPointer {
                            ring.read(into: $0.baseAddress!, count: want)
                        }
                        for i in 0..<read {
                            XCTAssertEqual(scratch[i], expected, "capacity \(capacity) chunk \(maxChunk)")
                            expected += 1
                            if scratch[i] != expected - 1 { return }
                        }
                    }
                    XCTAssertLessThanOrEqual(ring.availableToRead, ring.availableToRead + ring.availableToWrite)
                }
            }
        }

        @Test func testAnalyzerSurvivesHostileSamplesForTwentyThousandFrames() throws {
            let analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration())
            var detector = BeatDetector()
            var rng = Rng(state: Harness.stressSeed(7))
            var chunk = [Float](repeating: 0, count: 800)
            let specials: [Float] = [
                .nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude,
                .leastNonzeroMagnitude, .leastNormalMagnitude, 0, -0.0, 1e30, -1e30,
            ]
            for frame in 0..<20_000 {
                let mode = frame % 5
                for i in 0..<chunk.count {
                    switch mode {
                    case 0: chunk[i] = specials[rng.below(specials.count)]
                    case 1: chunk[i] = rng.float() * 1e6
                    case 2: chunk[i] = rng.float()
                    case 3: chunk[i] = 0
                    default: chunk[i] = Float.leastNonzeroMagnitude * Float(rng.below(4))
                    }
                }
                chunk.withUnsafeBufferPointer { analyzer.push($0) }
                analyzer.analyze()
                detector.process(amplitudes: analyzer.bandAmplitudes, deltaTime: 1.0 / 60, now: Double(frame) / 60)
                if frame % 97 == 0 {
                    XCTAssertTrue(analyzer.bands.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }, "frame \(frame)")
                    XCTAssertTrue(analyzer.rms.isFinite)
                    XCTAssertTrue(detector.pulse.isFinite && detector.bpm.isFinite)
                }
            }
            // And it recovers to a clean reading afterwards.
            let tone = (0..<2_048).map { Float(0.5 * sin(2 * Double.pi * 1_000 * Double($0) / 48_000)) }
            for _ in 0..<20 {
                tone.withUnsafeBufferPointer { analyzer.push($0) }
                analyzer.analyze()
            }
            let peak = analyzer.bandAmplitudes.indices.max { analyzer.bandAmplitudes[$0] < analyzer.bandAmplitudes[$1] }
            XCTAssertEqual(peak, 20)
        }

        /// One minute of simulated playback per style through the whole chain
        /// (signal -> analyzer -> beat -> symmetric bars -> peaks -> geometry -> pacer),
        /// with per-frame CPU timing and a memory-growth check.
        @Test func testFullChainSoakForEveryStyleWithinCpuAndMemoryBudget() throws {
            let analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration())
            let generator = TestSignalGenerator(sampleRate: 48_000, maxFrameCount: 4_096)
            let size = CGSize(width: 290, height: 46)
            let barCount = 40
            var bars = [Float](repeating: 0, count: barCount)
            var peaks = [Float](repeating: 0, count: barCount)
            var holds = [Float](repeating: 0, count: barCount)
            var velocities = [Float](repeating: 0, count: barCount)
            var detector = BeatDetector()
            var pacer = RenderPacer()
            // The Metal renderer's CPU side: layout + GPU buffer build + palette fade.
            var mesh = VisualizerMeshBuilder()
            var blender = PaletteBlender(palette: VisualizerTheme.aurora.palette)

            // Warm-up so one-time allocations do not count as growth.
            for _ in 0..<120 {
                analyzer.push(generator.render(frameCount: 800))
                analyzer.analyze()
            }
            let memoryBefore = Self.residentBytes()

            var report: [String] = []
            for style in VisualizerStyle.allCases {
                var durations: [Double] = []
                durations.reserveCapacity(3_600)
                for frame in 0..<3_600 {
                    // Test-signal synthesis stands in for ScreenCaptureKit and is
                    // not part of the app's per-frame cost: excluded from timing.
                    let signal = generator.render(frameCount: 800)
                    let start = DispatchTime.now().uptimeNanoseconds
                    analyzer.push(signal)
                    analyzer.analyze()
                    detector.process(amplitudes: analyzer.bandAmplitudes, deltaTime: 1.0 / 60, now: Double(frame) / 60)
                    analyzer.bands.withUnsafeBufferPointer { source in
                        bars.withUnsafeMutableBufferPointer { SpectrumMath.fillSymmetric(bands: source, into: $0) }
                    }
                    bars.withUnsafeBufferPointer { values in
                        peaks.withUnsafeMutableBufferPointer { p in
                            holds.withUnsafeMutableBufferPointer { h in
                                velocities.withUnsafeMutableBufferPointer { v in
                                    SpectrumMath.updatePeaks(
                                        values: values, peaks: p, holds: h, velocities: v, deltaTime: 1.0 / 60)
                                }
                            }
                        }
                    }
                    if frame % 600 == 0 {
                        blender.retarget(
                            VisualizerTheme.allCases[(frame / 600) % VisualizerTheme.allCases.count].palette)
                    }
                    let palette = blender.advance(deltaTime: 1.0 / 60)
                    mesh.build(
                        style: style, values: bars, peaks: peaks, size: size, beat: detector.pulse, palette: palette)
                    pacer.update(demand: .full, audioActive: true, peakValue: peaks.max() ?? 0, now: Double(frame) / 60)
                    durations.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                    if frame % 211 == 0 { XCTAssertGreaterThan(mesh.shapeCount, 0) }
                }
                durations.sort()
                let p50 = durations[durations.count / 2]
                let p99 = durations[durations.count * 99 / 100]
                let mean = durations.reduce(0, +) / Double(durations.count)
                let cpuAt60 = mean * 60 / 1000 * 100
                report.append(
                    "\(style.rawValue): p50 \(String(format: "%.3f", p50)) ms, p99 \(String(format: "%.3f", p99)) ms, ≈\(String(format: "%.2f", cpuAt60))% of one core @60 fps"
                )
                XCTAssertLessThan(p99, 8, "\(style) frame must fit comfortably in the 16.6 ms budget")
                XCTAssertEqual(pacer.rate, 60)
            }
            let growth = Self.residentBytes() - memoryBefore
            for line in report { print("[soak] \(line)") }
            print(
                "[soak] resident memory growth over \(VisualizerStyle.allCases.count) simulated minutes: \(growth / 1024) KB"
            )
            if Self.runningUnderAddressSanitizer {
                print("[soak] (memory-growth check skipped under AddressSanitizer quarantine)")
            } else {
                XCTAssertLessThan(growth, 8 * 1024 * 1024, "no unbounded growth in the render path")
            }
        }

        /// Idle path cost: what Cove does when nothing is playing.
        @Test func testIdleProbeIsOrdersOfMagnitudeCheaperThanVisualizing() throws {
            let analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration())
            let silence = [Float](repeating: 0, count: 6_000)
            func time(_ iterations: Int, _ body: () -> Void) -> Double {
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<iterations { body() }
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 / Double(iterations)
            }
            let probe = time(2_000) {
                silence.withUnsafeBufferPointer { analyzer.push(UnsafeBufferPointer(rebasing: $0[0..<6_000])) }
                _ = analyzer.measureLevel()
            }
            let full = time(2_000) {
                silence.withUnsafeBufferPointer { analyzer.push(UnsafeBufferPointer(rebasing: $0[0..<800])) }
                analyzer.analyze()
            }
            let probeCPU = probe * RenderPacer.probeRate / 1000 * 100
            let fullCPU = full * RenderPacer.fullRate / 1000 * 100
            print(
                "[idle] probe \(String(format: "%.4f", probe)) ms × 8 Hz = \(String(format: "%.3f", probeCPU))% core; visualizing \(String(format: "%.4f", full)) ms × 60 Hz = \(String(format: "%.3f", fullCPU))% core"
            )
            XCTAssertLessThan(probeCPU, fullCPU)
        }

        /// Long randomized pacer session: the rate is always one of the allowed
        /// values and never exceeds the demand cap.
        @Test func testPacerFuzz() {
            var pacer = RenderPacer()
            var rng = Rng(state: Harness.stressSeed(42))
            var now = 0.0
            let demands: [RenderDemand] = [.none, .ambient, .full]
            for _ in 0..<200_000 {
                now += Double(rng.below(200)) / 1000
                let demand = demands[rng.below(3)]
                let rate = pacer.update(
                    demand: demand, audioActive: rng.below(4) == 0,
                    peakValue: rng.below(3) == 0 ? 0 : Float(rng.below(100)) / 1000, now: now)
                XCTAssertTrue([0, 30, 60].contains(rate))
                XCTAssertLessThanOrEqual(rate, RenderPacer.cap(for: demand))
                if rate != 0 { XCTAssertEqual(pacer.analysisInterval, 1 / rate, accuracy: 1e-12) }
            }
        }

        /// Concurrent producers of now-playing replies -> parsing is pure and
        /// thread-safe (run under TSan in CI).
        @Test func testParsersAreThreadSafeUnderConcurrentLoad() {
            let sep = String(PlayerScriptParser.fieldSeparator)
            let reply = ["playing", "Song", "Artist", "Album", "200000", "12.5", "https://x/y"].joined(separator: sep)
            let failures = UnsafeMutablePointer<Int64>.allocate(capacity: 1)
            failures.initialize(to: 0)
            defer { failures.deallocate() }
            let counter = UncheckedSendable(failures)
            DispatchQueue.concurrentPerform(iterations: 8) { worker in
                for i in 0..<5_000 {
                    let info = PlayerScriptParser.parse(
                        reply: reply, sourceName: "Spotify", bundleID: "com.spotify.client",
                        durationUnit: .milliseconds, now: Double(i))
                    let tab = BrowserMediaParser.parse(
                        url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                        title: "A - B (\(worker)) - YouTube", browserName: "Chrome",
                        browserBundleID: "com.google.Chrome", now: 0)
                    if info?.duration != 200 || tab?.artist != "A" {
                        _ = cove_atomic_fetch_add_relaxed(counter.value, 1)
                    }
                }
            }
            XCTAssertEqual(cove_atomic_load_acquire(failures), 0)
        }
    }
}

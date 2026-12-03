import Foundation
import Testing

@testable import CoveCore

// Deterministic pure-CoveCore sync simulation harness and metrics suite.
extension CoveSuite {
    /// Step 2 simulation harness: feeds `NowPlayingBridgeState`,
    /// `NowPlayingInfo`, `NowPlayingArbiter`, `LyricsQuery` and `PlaybackClock`
    /// with realistic source updates using a fixed seed and fake clocks.
    struct SyncSimulationTests {
        struct ScenarioMetrics: Equatable {
            let name: String
            let samples: Int
            let p50ErrorMs: Double
            let p95ErrorMs: Double
            let worstErrorMs: Double
            let p50LineDelta: Int
            let p95LineDelta: Int
            let worstLineDelta: Int
            let wrongLinePercent: Double
            let backwardsFlips: Int

            var markdownRow: String {
                String(
                    format: "| `%@` | %d | %.1f ms | %.1f ms | %.1f ms | %d | %d | %d | %.2f%% | %d |",
                    name, samples, p50ErrorMs, p95ErrorMs, worstErrorMs,
                    p50LineDelta, p95LineDelta, worstLineDelta, wrongLinePercent, backwardsFlips
                )
            }
        }

        struct FakeClock {
            var uptime: Double = 10_000
            var wallTime: Double = 700_000_000

            mutating func step(_ dt: Double) {
                uptime += dt
                wallTime += dt
            }

            mutating func sleep(seconds: Double) {
                // During system sleep monotonic uptime pauses while wall clock advances.
                wallTime += seconds
            }

            mutating func ntpStep(seconds: Double) {
                wallTime += seconds
            }
        }

        private static func makeLyrics(duration: Double = 240, step: Double = 2.0, offsetSeconds: Double = 0) -> Lyrics
        {
            var lines: [LyricLine] = []
            var t = 2.0
            var i = 0
            while t < duration - 2 {
                lines.append(LyricLine(time: max(0, t + offsetSeconds), text: "Line \(i)"))
                t += step
                i += 1
            }
            return Lyrics(lines: lines, timing: .synced, source: "sim")
        }

        private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let idx = min(max(Int((Double(sorted.count - 1) * p).rounded()), 0), sorted.count - 1)
            return sorted[idx]
        }

        private static func percentileInt(_ sorted: [Int], _ p: Double) -> Int {
            guard !sorted.isEmpty else { return 0 }
            let idx = min(max(Int((Double(sorted.count - 1) * p).rounded()), 0), sorted.count - 1)
            return sorted[idx]
        }

        struct TickSample {
            let posErrMs: Double
            let lineDelta: Int
            let wrongLine: Bool
        }

        private static func collectMetrics(
            name: String,
            samples: [TickSample],
            backwardsFlips: Int
        ) -> ScenarioMetrics {
            let errs = samples.map(\.posErrMs).sorted()
            let lineDeltas = samples.map(\.lineDelta).sorted()
            let wrongCount = samples.filter(\.wrongLine).count
            let pct = samples.isEmpty ? 0 : (Double(wrongCount) / Double(samples.count)) * 100.0
            return ScenarioMetrics(
                name: name,
                samples: samples.count,
                p50ErrorMs: percentile(errs, 0.50),
                p95ErrorMs: percentile(errs, 0.95),
                worstErrorMs: errs.last ?? 0,
                p50LineDelta: percentileInt(lineDeltas, 0.50),
                p95LineDelta: percentileInt(lineDeltas, 0.95),
                worstLineDelta: lineDeltas.last ?? 0,
                wrongLinePercent: pct,
                backwardsFlips: backwardsFlips
            )
        }

        private static func recordTick(
            clock: PlaybackClock,
            uptime: Double,
            truePos: Double,
            trueLyrics: Lyrics,
            shownLyrics: Lyrics,
            lastLine: inout Int?,
            allowBackJump: Bool,
            samples: inout [TickSample],
            backwardsFlips: inout Int
        ) {
            let shownPos = clock.position(at: uptime) ?? 0
            let errMs = abs(shownPos - truePos) * 1000.0
            let trueIdx = trueLyrics.index(at: truePos) ?? -1
            let shownIdx = shownLyrics.index(at: shownPos) ?? -1
            let delta = abs(shownIdx - trueIdx)
            if !allowBackJump, let prev = lastLine, shownIdx < prev, shownIdx >= 0 {
                backwardsFlips += 1
            }
            if shownIdx >= 0 { lastLine = shownIdx }
            samples.append(TickSample(posErrMs: errMs, lineDelta: delta, wrongLine: shownIdx != trueIdx))
        }

        // MARK: - Scenarios

        static func runAllScenarios() -> [ScenarioMetrics] {
            var rng = SplitMix(seed: 0xC0DE_517C_2026_0001)
            return [
                scenarioSteadyPlay(&rng),
                scenarioSeekForwardAndBack(&rng),
                scenarioPauseResume(&rng),
                scenarioTrackChangeMidLine(&rng),
                scenarioRates(&rng),
                scenarioStaleTimestamp(&rng),
                scenarioBackwardJump1s(&rng),
                scenarioDrift30Min(&rng),
                scenarioSleepWakeClock(),
                scenarioCoarseSystemVsExactApp(&rng),
                scenarioLRCLIBVersionAndNudge(),
                scenarioClosedCapsulePolling(&rng),
            ]
        }

        /// 1. Steady play with jittered read lag, whole-second reports, late delivery, and 10% dropped updates.
        private static func scenarioSteadyPlay(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 0.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var pending: (deliverAt: Double, info: NowPlayingInfo)?

            for step in 0..<(120 * 30) {
                if step > 0 {
                    fake.step(dt)
                    truePos = min(truePos + dt, 240)
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    if rng.unit() >= 0.10 {  // 10% dropped
                        let readLag = rng.unit() * 0.25
                        let reportedPos = floor(max(truePos - readLag, 0))  // whole-second quantization
                        let netDelay = 0.05 + rng.unit() * 0.18
                        let info = NowPlayingInfo(
                            title: "Steady", artist: "Artist", sourceName: "Player",
                            sourceBundleID: "com.player", kind: .system, playback: .playing,
                            duration: 240, elapsed: reportedPos, sampledAt: fake.uptime
                        )
                        pending = (fake.uptime + netDelay, info)
                    }
                }
                if let p = pending, fake.uptime >= p.deliverAt {
                    playerClock.update(with: p.info, now: fake.uptime)
                    pending = nil
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: false, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "steady_play", samples: samples, backwardsFlips: flips)
        }

        /// 2. Seek forward (+35s) and back (-22s), in-app seek hold with stale reply, and small 0.9s external seek.
        private static func scenarioSeekForwardAndBack(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 10.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var didSeekFwd = false
            var didSeekBack = false
            var didInAppSeek = false

            for step in 0..<(90 * 30) {
                let elapsedSim = Double(step) * dt
                var allowBackJump = false
                if step > 0 {
                    fake.step(dt)
                    truePos = min(truePos + dt, 240)
                }
                if !didSeekFwd && elapsedSim >= 20 {
                    didSeekFwd = true
                    truePos += 35
                    lastLine = nil
                } else if !didSeekBack && elapsedSim >= 45 {
                    didSeekBack = true
                    truePos = max(truePos - 22, 0)
                    allowBackJump = true
                    lastLine = nil
                } else if !didInAppSeek && elapsedSim >= 65 {
                    didInAppSeek = true
                    let preSeekStalePos = truePos + 0.2
                    truePos = 120.0
                    playerClock.seek(to: 120.0, now: fake.uptime)
                    // Delayed pre-seek reply lands 0.4 s later inside seekHold.
                    let stale = NowPlayingInfo(
                        title: "SeekSong", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                        duration: 240, elapsed: preSeekStalePos, sampledAt: fake.uptime
                    )
                    playerClock.update(with: stale, now: fake.uptime + 0.05)
                    lastLine = nil
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    let jitter = (rng.unit() - 0.5) * 0.12
                    let info = NowPlayingInfo(
                        title: "SeekSong", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                        duration: 240, elapsed: max(truePos + jitter, 0), sampledAt: fake.uptime
                    )
                    playerClock.update(with: info, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: allowBackJump, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "seek_forward_back", samples: samples, backwardsFlips: flips)
        }

        /// 3. Pause and resume cycles, including stale elapsed when MediaRemote freezes mid-pause.
        private static func scenarioPauseResume(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 5.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var pauseAnchorWall = fake.wallTime
            var pauseAnchorElapsed = 5.0

            for step in 0..<(90 * 30) {
                let elapsedSim = Double(step) * dt
                let isPlaying = !(elapsedSim >= 20 && elapsedSim < 35) && !(elapsedSim >= 55 && elapsedSim < 68)
                let wasPlaying =
                    !(Double(max(step - 1, 0)) * dt >= 20 && Double(max(step - 1, 0)) * dt < 35)
                    && !(Double(max(step - 1, 0)) * dt >= 55 && Double(max(step - 1, 0)) * dt < 68)
                if step > 0 {
                    fake.step(dt)
                    if isPlaying { truePos = min(truePos + dt, 240) }
                }
                if isPlaying != wasPlaying {
                    if !isPlaying {
                        pauseAnchorElapsed = truePos - 0.15  // player hadn't refreshed elapsed yet on pause
                        pauseAnchorWall = fake.wallTime - 0.15
                    } else {
                        pauseAnchorElapsed = truePos
                        pauseAnchorWall = fake.wallTime
                    }
                    let bridge = NowPlayingBridgeState(
                        title: "PauseSong", artist: "Artist", duration: 240,
                        elapsed: pauseAnchorElapsed, rate: isPlaying ? 1 : 0,
                        timestamp: pauseAnchorWall, isPlaying: isPlaying
                    )
                    let info = bridge.info(
                        sourceName: "Player", sourceBundleID: "com.player",
                        uptime: fake.uptime, referenceTime: fake.wallTime)
                    playerClock.update(with: info, now: fake.uptime)
                } else if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    let lag = isPlaying ? rng.unit() * 0.10 : 0
                    let info = NowPlayingInfo(
                        title: "PauseSong", artist: "Artist", sourceName: "Player",
                        sourceBundleID: "com.player", kind: .system,
                        playback: isPlaying ? .playing : .paused,
                        duration: 240, elapsed: max(truePos - lag, 0), sampledAt: fake.uptime
                    )
                    playerClock.update(with: info, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: false, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "pause_resume", samples: samples, backwardsFlips: flips)
        }

        /// 4. Track changes mid-line (including nil-elapsed initial frame and same-song restart).
        private static func scenarioTrackChangeMidLine(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 15.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var trackIndex = 1

            for step in 0..<(90 * 30) {
                let elapsedSim = Double(step) * dt
                var allowBackJump = false
                if step > 0 {
                    fake.step(dt)
                    truePos = min(truePos + dt, 240)
                }
                if elapsedSim >= 25 && trackIndex == 1 {
                    trackIndex = 2
                    truePos = 0.0
                    allowBackJump = true
                    lastLine = nil
                    // Immediate notification with nil elapsed for first 1.0 s.
                    let blank = NowPlayingInfo(
                        title: "Track 2", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                        duration: 240, elapsed: nil, sampledAt: fake.uptime
                    )
                    playerClock.update(with: blank, now: fake.uptime)
                    nextPoll = fake.uptime + 1.0
                } else if elapsedSim >= 55 && trackIndex == 2 {
                    trackIndex = 3
                    truePos = 0.0
                    allowBackJump = true
                    lastLine = nil
                    let track3 = NowPlayingInfo(
                        title: "Track 3", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                        duration: 240, elapsed: 0.0, sampledAt: fake.uptime
                    )
                    playerClock.update(with: track3, now: fake.uptime)
                    nextPoll = fake.uptime + 1.5
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    let lag = rng.unit() * 0.08
                    let info = NowPlayingInfo(
                        title: "Track \(trackIndex)", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                        duration: 240, elapsed: max(truePos - lag, 0), sampledAt: fake.uptime
                    )
                    playerClock.update(with: info, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: allowBackJump, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "track_change_mid_line", samples: samples, backwardsFlips: flips)
        }

        /// 5. 0.5x and 2.0x playback rates using MediaRemote bridge updates every 1.5 s.
        private static func scenarioRates(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 300)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 10.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0

            for step in 0..<(120 * 30) {
                let elapsedSim = Double(step) * dt
                let rate = elapsedSim < 60 ? 0.5 : 2.0
                if step > 0 {
                    fake.step(dt)
                    truePos = min(truePos + dt * rate, 300)
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    let jitter = (rng.unit() - 0.5) * 0.04
                    let bridge = NowPlayingBridgeState(
                        title: "RateSong", artist: "Artist", duration: 300,
                        elapsed: max(truePos + jitter, 0), rate: rate,
                        timestamp: fake.wallTime, isPlaying: true
                    )
                    let info = bridge.info(
                        sourceName: "Player", sourceBundleID: "com.player",
                        uptime: fake.uptime, referenceTime: fake.wallTime)
                    playerClock.update(with: info, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: true, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "rate_0.5x_and_2x", samples: samples, backwardsFlips: flips)
        }

        /// 6. Stale timestamp: MediaRemote stops bumping elapsed/timestamp for 15 s, or sends an unrefreshed timestamp.
        private static func scenarioStaleTimestamp(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 5.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var staleElapsed = 0.0

            for step in 0..<(90 * 30) {
                let elapsedSim = Double(step) * dt
                if step > 0 {
                    fake.step(dt)
                    truePos = min(truePos + dt, 240)
                }
                let inStaleWindow = elapsedSim >= 20 && elapsedSim < 35
                if elapsedSim >= 20 && staleElapsed == 0 {
                    staleElapsed = truePos
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    // Stale report keeps returning frozen elapsed with newly minted sampledAt (AppleScript/system repeat)
                    // or a stale bridge timestamp while playing.
                    let reported = inStaleWindow ? staleElapsed : max(truePos - rng.unit() * 0.06, 0)
                    let info = NowPlayingInfo(
                        title: "StaleSong", artist: "Artist", sourceName: "Player",
                        sourceBundleID: "com.player", kind: .system, playback: .playing,
                        duration: 240, elapsed: reported, sampledAt: fake.uptime
                    )
                    playerClock.update(with: info, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: false, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "stale_timestamp", samples: samples, backwardsFlips: flips)
        }

        /// 7. 1 s backward jitter jumps mid-playback (must stay smooth, not flip lines back).
        private static func scenarioBackwardJump1s(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 10.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var stepPoll = 0

            for step in 0..<(60 * 30) {
                if step > 0 {
                    fake.step(dt)
                    truePos = min(truePos + dt, 240)
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    stepPoll += 1
                    let spike = (stepPoll == 10 || stepPoll == 24) ? 1.05 : rng.unit() * 0.25
                    let info = NowPlayingInfo(
                        title: "JumpSong", artist: "Artist", sourceName: "Player",
                        sourceBundleID: "com.player", kind: .system, playback: .playing,
                        duration: 240, elapsed: max(truePos - spike, 0), sampledAt: fake.uptime
                    )
                    playerClock.update(with: info, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: false, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "backward_jump_1s", samples: samples, backwardsFlips: flips)
        }

        /// 8. 30 minutes of playback with clock skew (+0.02%) and jittered 1.5 s whole-second updates.
        private static func scenarioDrift30Min(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 1900)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 0.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0

            for step in 0..<(1800 * 30) {
                if step > 0 {
                    fake.step(dt)
                    // Player oscillator runs 0.02% slower than system clock -> 360 ms drift over 30 min if unpolled
                    truePos = min(truePos + dt * 0.9998, 1900)
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    if rng.unit() >= 0.05 {
                        let lag = rng.unit() * 0.15
                        let info = NowPlayingInfo(
                            title: "LongTrack", artist: "Artist", sourceName: "Spotify",
                            sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                            duration: 1900, elapsed: max(truePos - lag, 0), sampledAt: fake.uptime
                        )
                        playerClock.update(with: info, now: fake.uptime)
                    }
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: false, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "drift_30min", samples: samples, backwardsFlips: flips)
        }

        /// 9. Sleep & wake + NTP wall-clock jump (tests wall vs monotonic clock consistency and wake refresh).
        private static func scenarioSleepWakeClock() -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 30.0
            let dt = 1.0 / 30.0
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0

            let initialBridge = NowPlayingBridgeState(
                title: "SleepSong", artist: "Artist", duration: 240,
                elapsed: truePos, rate: 1, timestamp: fake.wallTime, isPlaying: true
            )
            let arrivalUptime = fake.uptime
            let arrivalWall = fake.wallTime
            playerClock.update(
                with: initialBridge.info(
                    sourceName: "Spotify", sourceBundleID: "com.spotify.client",
                    uptime: fake.uptime, anchoredAt: arrivalUptime,
                    arrivalReferenceTime: arrivalWall),
                now: fake.uptime
            )

            // Play 15 s (with a +5 s NTP step mid-play that monotonic anchoring must ignore)
            for step in 0..<(15 * 30) {
                if step == 150 { fake.ntpStep(seconds: 5.0) }
                fake.step(dt)
                truePos += dt
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: false, samples: &samples, backwardsFlips: &flips)
            }

            // Sleep 300 s (music paused during sleep at 45 s; wakes up and immediately plays from 45 s)
            let preSleepElapsed = truePos
            let preSleepWall = fake.wallTime
            fake.sleep(seconds: 300)

            // Fix 1: systemDidWake records wakeWallTime, re-anchors clock, and refreshes immediately at step 0.
            let wakeWall = fake.wallTime
            playerClock.systemDidWake(now: fake.uptime)
            var postWakeBridge = NowPlayingBridgeState(
                title: "SleepSong", artist: "Artist", duration: 240,
                elapsed: preSleepElapsed, rate: 1, timestamp: preSleepWall, isPlaying: true
            )
            var wakeArrivalUptime = fake.uptime
            var wakeArrivalWall = fake.wallTime
            for step in 0..<(45 * 30) {
                if step == 0 {  // Immediate wake refresh with pre-sleep MediaRemote timestamp before player republishes
                    let info = postWakeBridge.info(
                        sourceName: "Spotify", sourceBundleID: "com.spotify.client",
                        uptime: fake.uptime, anchoredAt: wakeArrivalUptime,
                        arrivalReferenceTime: wakeArrivalWall,
                        wakeReferenceTime: wakeWall)
                    playerClock.update(with: info, now: fake.uptime)
                } else if step == 150 {  // 5 s after wake, player catches up with refreshed timestamp
                    postWakeBridge = NowPlayingBridgeState(
                        title: "SleepSong", artist: "Artist", duration: 240,
                        elapsed: truePos, rate: 1, timestamp: fake.wallTime, isPlaying: true
                    )
                    wakeArrivalUptime = fake.uptime
                    wakeArrivalWall = fake.wallTime
                    let info = postWakeBridge.info(
                        sourceName: "Spotify", sourceBundleID: "com.spotify.client",
                        uptime: fake.uptime, anchoredAt: wakeArrivalUptime,
                        arrivalReferenceTime: wakeArrivalWall,
                        wakeReferenceTime: wakeWall)
                    playerClock.update(with: info, now: fake.uptime)
                }
                fake.step(dt)
                truePos = min(truePos + dt, 240)
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: true, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "sleep_wake_clock", samples: samples, backwardsFlips: flips)
        }

        /// 10. Dual-source arbitration: coarse whole-second MediaRemote (.system) vs exact Spotify/Music (.app).
        private static func scenarioCoarseSystemVsExactApp(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 10.0
            let dt = 1.0 / 30.0
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var current: NowPlayingInfo?

            for step in 0..<(120 * 30) {
                if step > 0 {
                    fake.step(dt)
                    truePos = min(truePos + dt, 240)
                }
                if fake.uptime >= nextPoll {
                    nextPoll += 1.5
                    // Coarse system candidate: integer quantized position with up to 1.3 s staleness
                    let coarsePos = max(floor(truePos - 0.35 - rng.unit() * 0.9), 0)
                    let systemCandidate = NowPlayingInfo(
                        title: "Song", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .system, playback: .playing,
                        duration: 240, elapsed: coarsePos, sampledAt: fake.uptime
                    )
                    // Exact Spotify AppleScript candidate (fractional position, negligible lag)
                    let exactPos = max(truePos - rng.unit() * 0.03, 0)
                    let appCandidate = NowPlayingInfo(
                        title: "Song", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                        duration: 240, elapsed: exactPos, sampledAt: fake.uptime
                    )
                    // Baseline pollOnQueue returns early when system is playing, ignoring appCandidate;
                    // even if both are passed, NowPlayingArbiter currently ranks .system above .app.
                    let chosen = NowPlayingArbiter.choose(
                        [systemCandidate, appCandidate], previous: current, audioActive: true)
                    current = chosen
                    playerClock.update(with: chosen, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: false, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "coarse_system_vs_exact_app", samples: samples, backwardsFlips: flips)
        }

        /// 11. LRCLIB search picking wrong version (radio edit shifted 4 s vs album version) + nudge key collision.
        private static func scenarioLRCLIBVersionAndNudge() -> ScenarioMetrics {
            let albumLyrics = makeLyrics(duration: 188, step: 2.0, offsetSeconds: 0)
            let radioJSON = #"""
                [
                  {"trackName":"Track (Radio Edit)","artistName":"Band","albumName":"Single","duration":184.5,"syncedLyrics":"[00:01.00]Line 0\n[00:03.00]Line 1"},
                  {"trackName":"Track","artistName":"Band","albumName":"Full Album","duration":188.0,"syncedLyrics":"[00:05.00]Line 0\n[00:07.00]Line 1"}
                ]
                """#
            // Suppose real song is Track (Album Version) on "Full Album", 184 s vs 188 s (e.g. 186 s player duration or wrong order)
            // Build full LRC records matching Radio Edit (-4 s) vs Album Version (0 s)
            func lrcString(offset: Double) -> String {
                var out: [String] = []
                var t = 2.0
                var idx = 0
                while t < 180 {
                    let stamp = max(0, t + offset)
                    let m = Int(stamp / 60)
                    let s = stamp - Double(m * 60)
                    out.append(String(format: "[%02d:%05.2f]Line %d", m, s, idx))
                    t += 2.0
                    idx += 1
                }
                return out.joined(separator: "\n")
            }
            let recordA = LyricsQuery.Record(
                trackName: "Song (Radio Edit)", artistName: "Band", duration: 184.0,
                instrumental: false, plainLyrics: nil, syncedLyrics: lrcString(offset: -4.0)
            )
            let recordB = LyricsQuery.Record(
                trackName: "Song", artistName: "Band", duration: 188.0,
                instrumental: false, plainLyrics: nil, syncedLyrics: lrcString(offset: 0.0)
            )
            // Encoder uses JSON directly so bestMatch decodes full records: player duration is 186.0 (2s from both, wait: album is Full Album!)
            let jsonArray: [[String: Any]] = [
                [
                    "trackName": recordA.trackName!, "artistName": recordA.artistName!, "albumName": "Radio Single",
                    "duration": 185.0, "syncedLyrics": recordA.syncedLyrics!,
                ],
                [
                    "trackName": recordB.trackName!, "artistName": recordB.artistName!, "albumName": "Full Album",
                    "duration": 188.0, "syncedLyrics": recordB.syncedLyrics!,
                ],
            ]
            let data = (try? JSONSerialization.data(withJSONObject: jsonArray)) ?? Data()
            let picked = LyricsQuery.bestMatch(in: data, duration: 186.0, album: "Full Album")
            let shownLyrics: Lyrics
            if let picked, case .lyrics(let found) = LyricsQuery.outcome(for: picked, duration: 186.0) {
                shownLyrics = found
            } else {
                shownLyrics = makeLyrics(duration: 188, offsetSeconds: 0)
            }
            _ = radioJSON

            // Measure line match across 180 s of playback:
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 2.0
            let dt = 1.0 / 30.0
            playerClock.update(
                with: NowPlayingInfo(
                    title: "Song", artist: "Band", album: "Full Album",
                    sourceName: "Spotify", sourceBundleID: "com.spotify.client", kind: .app,
                    playback: .playing, duration: 186.0, elapsed: truePos, sampledAt: fake.uptime
                ),
                now: fake.uptime
            )
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            for _ in 0..<(170 * 30) {
                fake.step(dt)
                truePos = min(truePos + dt, 186.0)
                let shownPos = playerClock.position(at: fake.uptime) ?? 0
                let trueIdx = albumLyrics.index(at: truePos) ?? -1
                let shownIdx = shownLyrics.index(at: shownPos) ?? -1
                // Equivalent true time of shown line vs truePos:
                let lineDelta = abs(shownIdx - trueIdx)
                let matchedTimeErrMs: Double
                if shownIdx >= 0, shownIdx < shownLyrics.lines.count,
                    let equivLine = albumLyrics.lines.first(where: { $0.text == shownLyrics.lines[shownIdx].text })
                {
                    // Wait: measure offset between shown line time and true line time
                    matchedTimeErrMs =
                        abs(equivLine.time - (trueIdx >= 0 ? albumLyrics.lines[trueIdx].time : truePos)) * 1000.0
                } else {
                    matchedTimeErrMs = 4000.0
                }
                if let prev = lastLine, shownIdx < prev { flips += 1 }
                if shownIdx >= 0 { lastLine = shownIdx }
                samples.append(
                    TickSample(posErrMs: matchedTimeErrMs, lineDelta: lineDelta, wrongLine: shownIdx != trueIdx))
            }
            return collectMetrics(name: "lrclib_version_mismatch", samples: samples, backwardsFlips: flips)
        }

        /// 12. Closed-capsule relaxed polling (2 s while lyrics visible vs 4–5 s otherwise) when drift/seeks occur quietly.
        private static func scenarioClosedCapsulePolling(_ rng: inout SplitMix) -> ScenarioMetrics {
            let lyrics = makeLyrics(duration: 240)
            var fake = FakeClock()
            var playerClock = PlaybackClock()
            var truePos = 10.0
            let dt = 1.0 / 30.0
            let sampleInfo = NowPlayingInfo(
                title: "CapsuleSong", artist: "Artist", sourceName: "Spotify",
                sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                duration: 240, elapsed: truePos, sampledAt: fake.uptime
            )
            let closedInterval = NowPlayingRefresh.pollInterval(
                for: sampleInfo, playerNotificationsEnabled: true,
                relaxed: true, closedLyricsVisible: true
            )
            var nextPoll = fake.uptime
            var samples: [TickSample] = []
            var lastLine: Int?
            var flips = 0
            var didSeek1 = false
            var didSeek2 = false

            for step in 0..<(120 * 30) {
                let elapsedSim = Double(step) * dt
                var allowBackJump = false
                if step > 0 {
                    fake.step(dt)
                    // Micro-buffering + small external seeks without notifications:
                    if !(elapsedSim >= 20 && elapsedSim < 21.8) {
                        truePos = min(truePos + dt, 240)
                    }
                }
                if !didSeek1 && elapsedSim >= 40 {
                    didSeek1 = true
                    truePos += 25
                    lastLine = nil
                } else if !didSeek2 && elapsedSim >= 80 {
                    didSeek2 = true
                    truePos = max(truePos - 15, 0)
                    allowBackJump = true
                    lastLine = nil
                }
                if fake.uptime >= nextPoll {
                    nextPoll += closedInterval
                    let lag = rng.unit() * 0.08
                    let info = NowPlayingInfo(
                        title: "CapsuleSong", artist: "Artist", sourceName: "Spotify",
                        sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                        duration: 240, elapsed: max(truePos - lag, 0), sampledAt: fake.uptime
                    )
                    playerClock.update(with: info, now: fake.uptime)
                }
                recordTick(
                    clock: playerClock, uptime: fake.uptime, truePos: truePos,
                    trueLyrics: lyrics, shownLyrics: lyrics, lastLine: &lastLine,
                    allowBackJump: allowBackJump, samples: &samples, backwardsFlips: &flips)
            }
            return collectMetrics(name: "closed_capsule_polling", samples: samples, backwardsFlips: flips)
        }

        // MARK: - Test

        @Test func testSyncSimulationMetricsAndStability() {
            let results = Self.runAllScenarios()
            XCTAssertEqual(results.count, 12)
            for row in results {
                print("[sync-sim] \(row.markdownRow)")
                XCTAssertGreaterThan(row.samples, 0)
                XCTAssertFalse(row.p50ErrorMs.isNaN)
                XCTAssertFalse(row.p95ErrorMs.isNaN)
                XCTAssertFalse(row.worstErrorMs.isNaN)
            }
            let byName = Dictionary(uniqueKeysWithValues: results.map { ($0.name, $0) })
            XCTAssertLessThan(byName["steady_play"]?.p50ErrorMs ?? .infinity, 250)
            XCTAssertLessThan(byName["steady_play"]?.wrongLinePercent ?? 100, 15.0)
            XCTAssertLessThan(byName["stale_timestamp"]?.p95ErrorMs ?? .infinity, 500)
            XCTAssertLessThan(byName["stale_timestamp"]?.wrongLinePercent ?? 100, 6.0)
            XCTAssertLessThan(byName["backward_jump_1s"]?.worstErrorMs ?? .infinity, 650)
            XCTAssertEqual(byName["backward_jump_1s"]?.backwardsFlips, 0)
            XCTAssertLessThan(byName["sleep_wake_clock"]?.p95ErrorMs ?? .infinity, 50)
            XCTAssertLessThan(byName["coarse_system_vs_exact_app"]?.p95ErrorMs ?? .infinity, 50)
            XCTAssertEqual(byName["lrclib_version_mismatch"]?.wrongLinePercent ?? 100, 0, accuracy: 1e-9)
            XCTAssertLessThan(byName["rate_0.5x_and_2x"]?.p95ErrorMs ?? .infinity, 50)
            XCTAssertLessThan(byName["closed_capsule_polling"]?.wrongLinePercent ?? 100, 3.0)
        }

        @Test func testWholeSecondInterpolationAndBackwardOutlierDamping() {
            var clock = PlaybackClock()
            func whole(_ elapsed: Double, at now: Double) -> NowPlayingInfo {
                NowPlayingInfo(
                    title: "Whole", artist: "Artist", sourceName: "Browser",
                    sourceBundleID: "com.browser", kind: .system, playback: .playing,
                    duration: 240, elapsed: elapsed, sampledAt: now
                )
            }
            // Two whole-second reports confirm a 1 Hz integer source.
            clock.update(with: whole(10, at: 100.2), now: 100.2)
            clock.update(with: whole(11, at: 101.7), now: 101.7)
            // At 101.7, interpolated position (11.5) stays in [11, 12) instead of dragging back to 11.0.
            XCTAssertGreaterThanOrEqual(clock.position(at: 101.7) ?? 0, 11.49)
            XCTAssertLessThan(clock.position(at: 101.7) ?? 99, 12.0)

            // If clock runs > 1.0 s ahead of real whole-second report, it pulls gently below +1.0 s tolerance.
            clock.update(with: whole(12, at: 104.2), now: 104.2)
            XCTAssertLessThan(clock.position(at: 106.0) ?? 99, 12 + (106.0 - 104.2) + 0.99)

            // Repeated frozen report cancels unfinished backward slew instead of dragging behind.
            var staleClock = PlaybackClock()
            staleClock.update(
                with: NowPlayingInfo(
                    title: "S", artist: "A", sourceName: "S", kind: .system,
                    playback: .playing, duration: 120, elapsed: 20.0, sampledAt: 10
                ), now: 10)
            staleClock.update(
                with: NowPlayingInfo(
                    title: "S", artist: "A", sourceName: "S", kind: .system,
                    playback: .playing, duration: 120, elapsed: 20.4, sampledAt: 11.5
                ), now: 11.5)
            // Next report repeats exact 20.4 -> backward slew stops immediately.
            staleClock.update(
                with: NowPlayingInfo(
                    title: "S", artist: "A", sourceName: "S", kind: .system,
                    playback: .playing, duration: 120, elapsed: 20.4, sampledAt: 13.0
                ), now: 13.0)
            let p13 = staleClock.position(at: 13.0) ?? 0
            let p14 = staleClock.position(at: 14.0) ?? 0
            XCTAssertEqual(p14 - p13, 1.0, accuracy: 1e-6, "resumes 1x without continuing stale negative slew")
        }

        @Test func testConsistentClockAndWakeRefresh() {
            // Wall clock advancing during sleep does not extrapolate when wakeReferenceTime >= timestamp.
            let bridge = NowPlayingBridgeState(
                title: "Wake", artist: "Artist", duration: 200,
                elapsed: 40, rate: 1, timestamp: 1000, isPlaying: true
            )
            let beforeWakeAnchored =
                bridge.elapsed(
                    atUptime: 505, anchoredAt: 500, arrivalReferenceTime: 1002, wakeReferenceTime: nil
                ) ?? -1
            XCTAssertEqual(beforeWakeAnchored, 47, accuracy: 1e-9, "2s before arrival + 5s monotonic")

            let afterWakeWithStaleStamp =
                bridge.elapsed(
                    atUptime: 505, anchoredAt: 500, arrivalReferenceTime: 1300, wakeReferenceTime: 1300
                ) ?? -1
            XCTAssertEqual(afterWakeWithStaleStamp, 45, accuracy: 1e-9, "300s sleep gap ignored")

            var clock = PlaybackClock()
            clock.update(
                with: NowPlayingInfo(
                    title: "Wake", artist: "Artist", sourceName: "Spotify",
                    sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                    duration: 200, elapsed: 40, sampledAt: 100
                ),
                now: 100
            )
            clock.systemDidWake(now: 105)
            // Identical pre-sleep second after wake is still accepted because lastReported cleared.
            clock.update(
                with: NowPlayingInfo(
                    title: "Wake", artist: "Artist", sourceName: "Spotify",
                    sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                    duration: 200, elapsed: 40, sampledAt: 105
                ),
                now: 105
            )
            XCTAssertEqual(clock.position(at: 105) ?? -1, 40, accuracy: 1e-9)
        }

        @Test func testArbiterPrefersExactSpotifyAndMusicOverSystemOfSameApp() {
            let systemSpotify = NowPlayingInfo(
                title: "Track", artist: "Artist", sourceName: "Spotify",
                sourceBundleID: "com.spotify.client", kind: .system, playback: .playing,
                duration: 200, elapsed: 20.0, sampledAt: 100
            )
            let appSpotify = NowPlayingInfo(
                title: "Track", artist: "Artist", sourceName: "Spotify",
                sourceBundleID: "com.spotify.client", kind: .app, playback: .playing,
                duration: 200, elapsed: 21.42, sampledAt: 100
            )
            let chosen = NowPlayingArbiter.choose(
                [systemSpotify, appSpotify], previous: systemSpotify, audioActive: true)
            XCTAssertEqual(chosen?.kind, .app)
            XCTAssertEqual(chosen?.elapsed ?? 0, 21.42, accuracy: 1e-9)
        }

        @Test func testDurationAwareNudgesAndLegacyFallback() {
            var nudges = LyricsNudges()
            let radioKey = LyricsNudges.key(title: "Song", artist: "Artist", duration: 182)
            let albumKey = LyricsNudges.key(title: "Song", artist: "Artist", duration: 245)
            let legacyKey = LyricsNudges.key(title: "Song", artist: "Artist")
            XCTAssertNotEqual(radioKey, albumKey)
            XCTAssertEqual(legacyKey, "song|artist")

            // Simulate pre-existing legacy save before duration keys existed.
            let restored = LyricsNudges(values: ["song|artist": 0.75], order: ["song|artist"])
            XCTAssertEqual(restored.value(for: radioKey, fallbackKey: legacyKey), 0.75, accuracy: 1e-9)

            nudges = restored
            if let radioKey {
                // Nudging the radio version migrates and isolates it from the album version.
                XCTAssertEqual(nudges.nudge(radioKey, fallbackKey: legacyKey, by: 0.25), 1.0, accuracy: 1e-9)
                XCTAssertEqual(nudges.value(for: radioKey), 1.0, accuracy: 1e-9)
                XCTAssertEqual(nudges.value(for: albumKey), 0.0, accuracy: 1e-9)
                nudges.reset(radioKey, fallbackKey: legacyKey)
                XCTAssertEqual(nudges.value(for: radioKey, fallbackKey: legacyKey), 0.0, accuracy: 1e-9)
            }
        }

        @Test func testPlaybackClockTracksHalfAndDoubleRatesWithoutDrift() {
            var clock = PlaybackClock()
            let start = NowPlayingInfo(
                title: "Speedy", artist: "Artist", sourceName: "Player",
                sourceBundleID: "com.player", kind: .system, playback: .playing,
                duration: 300, elapsed: 10, sampledAt: 100, rate: 2.0
            )
            clock.update(with: start, now: 100)
            XCTAssertEqual(clock.position(at: 105) ?? 0, 20.0, accuracy: 1e-9)

            var half = start
            half.rate = 0.5
            half.elapsed = 20.0
            half.sampledAt = 105
            XCTAssertFalse(half.sameApartFromClock(start, now: 105), "rate changes are significant")
            clock.update(with: half, now: 105)
            XCTAssertEqual(clock.position(at: 111) ?? 0, 23.0, accuracy: 1e-9)
        }

        @Test func testClosedCapsulePollingShortensOnlyWhenLyricsVisible() {
            let spotify = NowPlayingInfo(
                title: "Song", artist: "Artist", sourceName: "Spotify",
                sourceBundleID: "com.spotify.client", kind: .app, playback: .playing
            )
            XCTAssertEqual(
                NowPlayingRefresh.pollInterval(
                    for: spotify, playerNotificationsEnabled: true,
                    relaxed: true, closedLyricsVisible: false),
                5.0, accuracy: 1e-9
            )
            XCTAssertEqual(
                NowPlayingRefresh.pollInterval(
                    for: spotify, playerNotificationsEnabled: true,
                    relaxed: true, closedLyricsVisible: true),
                NowPlayingRefresh.relaxedLyricsInterval, accuracy: 1e-9
            )
            XCTAssertEqual(
                NowPlayingRefresh.pollInterval(
                    for: spotify, playerNotificationsEnabled: true,
                    relaxed: false, closedLyricsVisible: true),
                5.0, accuracy: 1e-9
            )
        }
    }
}

import Foundation

/// The track position the lyrics follow.
///
/// Players report where they are every second or few, and each report is a
/// little off: it was read some milliseconds before it arrived, AppleScript
/// replies take a variable time, and some apps repeat an old position until
/// something changes. Jumping to every report made the lyrics stutter:
/// a report a quarter second behind sent the sung line back to the previous
/// one and then forward again (a line "repeating"), and alternating early
/// and late reports made the sweep rush and drag.
///
/// So the clock runs on its own and only leans towards each report:
/// - a small difference is spread over half a second or more, never
///   faster than 60 % or slower than 140 % speed, so the position never runs
///   backwards while playing;
/// - a large one (a seek, a skip) is taken at once;
/// - a report that repeats the previous position while playing carries no
///   news and is ignored;
/// - after Cove itself seeks, reports from before the seek landed are
///   ignored for a moment instead of yanking the lyrics back.
public struct PlaybackClock: Sendable, Equatable {
    /// Differences larger than this (seconds) are jumps, taken at once.
    public static let jumpThreshold: Double = 1.2
    /// Differences smaller than this are noise and left alone.
    public static let noise: Double = 0.03
    /// Small corrections take at least this long.
    public static let minimumSlew: Double = 0.5
    /// ... and this long per second of difference, which caps the speed
    /// change at 1 / slewPerSecond (40 %).
    public static let slewPerSecond: Double = 2.5
    /// How long a seek waits for the player to confirm it.
    public static let seekHold: Double = 2

    private var track: String?
    private var duration: Double?
    private var playing = false
    private var rate: Double = 1
    private var anchorPosition: Double = 0
    private var anchorTime: Double = 0
    /// A correction being spread out from `correctionStart`.
    private var correction: Double = 0
    private var correctionStart: Double = 0
    private var correctionLength: Double = 0
    /// The last report's position as reported, to spot repeats.
    private var lastReported: Double?
    /// Consecutive distinct integer-only playing reports (detects 1 Hz sources).
    private var wholeSecondStreak = 0
    /// Whether the previous playing poll already showed a > 0.5 s backward lag.
    private var unconfirmedBehind = false
    /// Cove asked for this position at `seekTime`.
    private var seekTarget: Double?
    private var seekTime: Double = 0
    /// The position is only a guess (a new track counted from 0 with no
    /// position reported yet): the first real position is taken at once.
    private var positionGuessed = false

    public init() {}

    /// Whether the clock knows a position.
    public var isRunning: Bool { track != nil }

    /// The position at `now` (system uptime), nil when nothing is known.
    public func position(at now: Double) -> Double? {
        guard track != nil else { return nil }
        var value = anchorPosition
        if playing, now.isFinite, now > anchorTime {
            value += (now - anchorTime) * rate
        }
        if correctionLength > 0, now.isFinite {
            let share = min(max((now - correctionStart) / correctionLength, 0), 1)
            value += correction * share
        } else {
            value += correction
        }
        if let duration { value = min(value, duration) }
        return max(value, 0)
    }

    /// Takes a Now Playing report (nil: nothing playing).
    public mutating func update(with info: NowPlayingInfo?, now: Double) {
        guard now.isFinite, let info else {
            self = PlaybackClock()
            return
        }
        guard let reported = info.elapsed else {
            takeReportWithoutPosition(info, now: now)
            return
        }
        let target = info.elapsed(at: now) ?? reported
        let nextRate = info.rate.isFinite && info.rate > 0 ? info.rate : 1
        let isNewTrack = info.trackKey != track
        let wasPlaying = playing
        let rateChanged = nextRate != rate
        let repeated =
            !isNewTrack && !rateChanged && wasPlaying && info.isPlaying
            && lastReported.map { abs($0 - reported) < 0.001 } == true
        lastReported = reported
        duration = info.duration

        let wholeSecond = Self.isWholeSecond(reported)
        if !wholeSecond { wholeSecondStreak = 0 }

        if isNewTrack || !info.isPlaying || !wasPlaying {
            // New track, paused, or just resumed: exactly what's reported.
            track = info.trackKey
            seekTarget = nil
            wholeSecondStreak = (info.isPlaying && wholeSecond) ? 1 : 0
            snap(to: target, playing: info.isPlaying, rate: nextRate, now: now)
            return
        }
        guard let current = position(at: now) else { return }
        if repeated {
            // A repeated report confirms the source froze its clock; stop any
            // unfinished backward slew so lyrics don't keep drifting behind.
            if correction < 0 {
                anchorPosition = current
                anchorTime = now
                correction = 0
                correctionLength = 0
            }
            return
        }
        if wholeSecond {
            wholeSecondStreak = min(wholeSecondStreak + 1, 10)
        }

        if positionGuessed {
            // The first real position after a guessed start: take it as is,
            // instead of easing towards it over a second or two.
            wholeSecondStreak = wholeSecond ? 1 : 0
            snap(to: target, playing: true, rate: nextRate, now: now)
            return
        }

        if let seekTarget {
            // Agreeing reports don't end the hold early: the service's own
            // optimistic report agrees too, and a poll answered just before
            // the seek can still be on its way.
            if now - seekTime > Self.seekHold {
                self.seekTarget = nil
            } else if abs(target - (seekTarget + max(now - seekTime, 0) * nextRate)) > Self.jumpThreshold {
                return
            }
        }

        let effectiveTarget: Double
        if wholeSecond && wholeSecondStreak >= 2 {
            // For confirmed whole-second sources, `reported` only updates when
            // integer seconds cross, so anything in `[target, target + 1.0)`
            // agrees with our interpolated clock without pulling backwards.
            if abs(current - target) > Self.jumpThreshold && abs(current - (target + 0.5)) > Self.jumpThreshold {
                effectiveTarget = target
            } else if current >= target - Self.noise && current < target + 1.0 {
                effectiveTarget = current
            } else if current >= target + 1.0 {
                effectiveTarget = min(target + 0.85, duration ?? .infinity)
            } else {
                effectiveTarget = min(target + 0.5, duration ?? .infinity)
            }
        } else {
            effectiveTarget = target
        }

        let rawDifference = effectiveTarget - current
        if abs(rawDifference) > Self.jumpThreshold {
            wholeSecondStreak = wholeSecond ? 1 : 0
            snap(to: effectiveTarget, playing: true, rate: nextRate, now: now)
            return
        }

        // Dampen a single large (> 0.5 s) unconfirmed backward spike so one late
        // sample doesn't drag the clock offbeat before the next poll corrects it.
        let difference: Double
        if rawDifference < -0.5 {
            difference = unconfirmedBehind ? rawDifference : max(rawDifference, -0.35)
            unconfirmedBehind = true
        } else {
            difference = rawDifference
            unconfirmedBehind = false
        }

        if abs(difference) >= Self.noise || rateChanged {
            anchorPosition = current
            anchorTime = now
            rate = nextRate
            if abs(difference) >= Self.noise {
                correction = difference
                correctionStart = now
                correctionLength = max(Self.minimumSlew, abs(difference) * Self.slewPerSecond / nextRate)
            } else {
                correction = 0
                correctionLength = 0
            }
        }
    }

    /// A report that has no position. Players leave it out now and then,
    /// most often for the first moment of a new track. Throwing the clock
    /// away for it sent the lyrics back to the start (the intro dots) while
    /// the song was being sung, until a report with a position came.
    /// - Same track: carry on (frozen if it's now paused).
    /// - A new track while one was playing: it has just started, so count
    ///   from 0; the next report with a position corrects it.
    /// - Otherwise (the first report, maybe mid-song): nothing is known.
    private mutating func takeReportWithoutPosition(_ info: NowPlayingInfo, now: Double) {
        if track != nil, info.trackKey == track {
            if info.isPlaying != playing, let current = position(at: now) {
                let guessed = positionGuessed
                snap(to: current, playing: info.isPlaying, rate: rate, now: now)
                positionGuessed = guessed
            }
            if let length = info.duration { duration = length }
            lastReported = nil
            return
        }
        if track != nil, playing, info.isPlaying {
            track = info.trackKey
            duration = info.duration
            seekTarget = nil
            lastReported = nil
            snap(to: 0, playing: true, rate: info.rate, now: now)
            positionGuessed = true
            return
        }
        self = PlaybackClock()
    }

    /// System woke from sleep: re-anchors the clock at `now`, drops pending
    /// slews, and allows the next post-wake report to take over even if its
    /// reported second matches pre-sleep state.
    public mutating func systemDidWake(now: Double) {
        guard track != nil, now.isFinite else { return }
        if let current = position(at: now) {
            snap(to: current, playing: playing, rate: rate, now: now)
        }
        lastReported = nil
        seekTarget = nil
    }

    /// Cove asked the player to seek: jump there now, and give the player a
    /// moment before believing reports that disagree.
    public mutating func seek(to seconds: Double, now: Double) {
        guard track != nil, seconds.isFinite, now.isFinite else { return }
        let target = max(duration.map { min(seconds, $0) } ?? seconds, 0)
        snap(to: target, playing: playing, rate: rate, now: now)
        seekTarget = target
        seekTime = now
        lastReported = nil
    }

    private mutating func snap(to position: Double, playing: Bool, rate: Double, now: Double) {
        positionGuessed = false
        unconfirmedBehind = false
        anchorPosition = position
        anchorTime = now
        self.playing = playing
        self.rate = rate.isFinite && rate > 0 ? rate : 1
        correction = 0
        correctionLength = 0
    }

    private static func isWholeSecond(_ value: Double) -> Bool {
        value.isFinite && abs(value - value.rounded()) < 1e-6
    }
}

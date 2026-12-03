import CoveCore
import Foundation

// Main-actor 20 Hz sampler for Cove's hidden COVE_SYNC_LOG file; never instantiated when unset.
@MainActor
final class SyncLogRecorder {
    private let log: SyncLog
    private let timer = MainRunLoopTimer()
    private var lastTrackKey: String?
    private var wasPlaying = false
    private var pendingEvent: SyncEvent = .none

    private static let sampleInterval: TimeInterval = 0.05

    private init(log: SyncLog) {
        self.log = log
    }

    /// Returns `nil` when `COVE_SYNC_LOG` is unset or empty, ensuring normal
    /// runs allocate no timer and open no files.
    static func openIfEnabled() -> SyncLogRecorder? {
        SyncLog.open().map(SyncLogRecorder.init)
    }

    func noteSeek() {
        pendingEvent = .seek
    }

    func noteWake(model: NotchViewModel) {
        pendingEvent = .wake
        if model.nowPlaying?.isPlaying == true {
            writeSample(model: model)
        }
    }

    func nowPlayingChanged(model: NotchViewModel, previousClockPosition: Double?, now: TimeInterval) {
        guard let info = model.nowPlaying else {
            if wasPlaying {
                pendingEvent = .pause
                writeSample(model: model, fallbackRate: 1, fallbackSource: .system)
            }
            wasPlaying = false
            lastTrackKey = nil
            timer.invalidate()
            return
        }

        let trackChanged = info.trackKey != lastTrackKey
        if trackChanged {
            lastTrackKey = info.trackKey
            pendingEvent = .trackChange
        } else if info.isPlaying && !wasPlaying {
            pendingEvent = .resume
        } else if !info.isPlaying && wasPlaying {
            pendingEvent = .pause
            writeSample(model: model)
            wasPlaying = false
            timer.invalidate()
            return
        } else if pendingEvent == .none, wasPlaying, info.isPlaying,
            let previous = previousClockPosition,
            let current = model.playbackClock.position(at: now) ?? info.elapsed(at: now),
            abs(current - previous) > PlaybackClock.jumpThreshold
        {
            pendingEvent = .seek
        }

        wasPlaying = info.isPlaying
        if info.isPlaying {
            if pendingEvent != .none {
                writeSample(model: model)
            }
            if !timer.isScheduled {
                timer.schedule(interval: Self.sampleInterval, tolerance: 0.005) { [weak self, weak model] in
                    guard let self, let model else { return }
                    guard model.nowPlaying?.isPlaying == true else {
                        self.timer.invalidate()
                        return
                    }
                    self.writeSample(model: model)
                }
            }
        } else {
            timer.invalidate()
        }
    }

    func stop() {
        timer.invalidate()
        log.close()
    }

    private func writeSample(
        model: NotchViewModel, fallbackRate: Double? = nil,
        fallbackSource: NowPlayingSourceKind? = nil
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let info = model.nowPlaying
        let base = model.playbackClock.position(at: now) ?? info?.elapsed(at: now) ?? 0
        let offset = model.lyricsOffset.isFinite ? model.lyricsOffset : 0
        let position = base + offset
        let rate = info?.rate ?? fallbackRate ?? 1
        let source = info?.kind ?? fallbackSource ?? .system
        let lineIndex = model.lyrics?.index(at: position)
        let event = pendingEvent
        pendingEvent = .none
        log.write(
            time: now, position: position, rate: rate, source: source,
            lineIndex: lineIndex, duration: info?.duration, event: event)
    }
}

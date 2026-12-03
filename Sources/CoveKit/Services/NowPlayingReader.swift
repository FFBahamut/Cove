import CoveCore
import Foundation

/// Monotonic arrival metadata paired with the reader's latest MediaRemote snapshot.
struct NowPlayingReaderSnapshot: Sendable {
    let state: NowPlayingBridgeState
    let arrivalUptime: TimeInterval
    let arrivalReferenceTime: Double
    let wakeReferenceTime: Double?
}

/// Runs Cove's Now Playing reader: /usr/bin/perl loading
/// `libCoveNowPlaying.dylib` from the app bundle (see Helpers/NowPlaying and
/// `NowPlayingBridgeMessage`). It reports the system's Now Playing, which
/// macOS 15.4 and later won't give Cove directly: the track Control Center
/// shows, with its own artwork, from whichever app or browser tab is
/// actually playing it.
///
/// Missing files, a perl that won't load it, or a reader that keeps dying
/// all end the same way: `isLive` stays false and Now Playing falls back to
/// AppleScript, as before.
@MainActor
final class NowPlayingReader {
    /// Called on every change of `isLive` or `state`.
    var onChange: (() -> Void)?
    /// The reader is running and has answered.
    private(set) var isLive = false
    /// What's playing or paused; nil when nothing is (or not live).
    private(set) var state: NowPlayingBridgeState?
    /// Latest state plus the monotonic clock anchor sampled at arrival.
    private(set) var snapshot: NowPlayingReaderSnapshot?

    private var lastWakeReferenceTime: Double?

    private var process: Process?
    private var input: FileHandle?
    private var wanted = false
    /// Bumped on every launch and stop, so a dead reader's late output
    /// is ignored.
    private var generation = 0
    private var failures: [TimeInterval] = []
    private var gaveUp = false
    private let restartTimer = MainRunLoopTimer()

    /// More quick deaths than this within `failureWindow` and the reader
    /// isn't tried again until Cove restarts.
    static let maximumFailures = 4
    static let failureWindow: TimeInterval = 120
    static let perl = URL(fileURLWithPath: "/usr/bin/perl")

    static var bundledFiles: (script: URL, library: URL)? {
        guard let resources = Bundle.main.resourceURL, let frameworks = Bundle.main.privateFrameworksURL else {
            return nil
        }
        let script = resources.appendingPathComponent("NowPlaying/cove-now-playing.pl")
        let library = frameworks.appendingPathComponent("libCoveNowPlaying.dylib")
        let files = FileManager.default
        guard files.fileExists(atPath: script.path), files.fileExists(atPath: library.path),
            files.isExecutableFile(atPath: perl.path)
        else { return nil }
        return (script, library)
    }

    func start() {
        wanted = true
        launch()
    }

    func stop() {
        wanted = false
        restartTimer.invalidate()
        shutDown()
    }

    /// `MediaCommand`'s raw values are MediaRemote's command numbers.
    func send(_ command: MediaCommand) {
        write("send \(command.rawValue)")
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        write(String(format: "seek %.3f", seconds))
    }

    /// Records the wake wall-clock boundary and asks the helper to re-read MediaRemote.
    func refreshAfterWake(referenceTime: Double = Date().timeIntervalSinceReferenceDate) {
        lastWakeReferenceTime = referenceTime
        snapshot = nil
        state = nil
        write("refresh")
    }

    // MARK: Process

    private func launch() {
        guard wanted, process == nil, !gaveUp, let files = Self.bundledFiles else { return }
        // Writing to a reader that just died must fail, not kill Cove.
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        process.executableURL = Self.perl
        process.arguments = [files.script.path, files.library.path]
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        generation &+= 1
        let token = generation
        let decoder = FrameDecoder()
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let (messages, corrupt) = decoder.decode(data)
            guard !messages.isEmpty || corrupt else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(messages, corrupt: corrupt, token: token) }
            }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.terminated(token: token) }
            }
        }
        do {
            try process.run()
        } catch {
            outputPipe.fileHandleForReading.readabilityHandler = nil
            failed()
            return
        }
        self.process = process
        input = inputPipe.fileHandleForWriting
    }

    private func shutDown() {
        generation &+= 1
        // Closing its input ends the reader; terminate in case it's stuck.
        try? input?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        let changed = isLive || state != nil
        isLive = false
        state = nil
        snapshot = nil
        if changed { onChange?() }
    }

    private func write(_ line: String) {
        guard let input else { return }
        try? input.write(contentsOf: Data((line + "\n").utf8))
    }

    private func receive(_ messages: [NowPlayingBridgeMessage], corrupt: Bool, token: Int) {
        guard token == generation else { return }
        var changed = false
        if !messages.isEmpty, !isLive {
            isLive = true
            changed = true
        }
        let arrivalUptime = ProcessInfo.processInfo.systemUptime
        let arrivalWallTime = Date().timeIntervalSinceReferenceDate
        for message in messages {
            switch message {
            case .ready:
                break
            case .nothing:
                if state != nil {
                    state = nil
                    snapshot = nil
                    changed = true
                }
            case .info(var next):
                if next.artworkUnchanged { next.artwork = state?.artwork }
                next.artworkUnchanged = false
                if next != state {
                    state = next
                    snapshot = NowPlayingReaderSnapshot(
                        state: next,
                        arrivalUptime: arrivalUptime,
                        arrivalReferenceTime: arrivalWallTime,
                        wakeReferenceTime: lastWakeReferenceTime
                    )
                    changed = true
                }
            }
        }
        if changed { onChange?() }
        if corrupt {
            shutDown()
            failed()
        }
    }

    private func terminated(token: Int) {
        guard token == generation else { return }  // stopped on purpose, or replaced
        process = nil
        input = nil
        let changed = isLive || state != nil
        isLive = false
        state = nil
        snapshot = nil
        if changed { onChange?() }
        failed()
    }

    /// Tries again after a pause that grows with each failure, unless it
    /// keeps failing.
    private func failed() {
        guard wanted else { return }
        let now = ProcessInfo.processInfo.systemUptime
        failures = failures.filter { now - $0 < Self.failureWindow } + [now]
        guard failures.count < Self.maximumFailures else {
            gaveUp = true
            return
        }
        restartTimer.schedule(interval: 2 * Double(failures.count), repeats: false) { [weak self] in
            self?.launch()
        }
    }
}

/// Splits and decodes the reader's output on the pipe's background queue.
/// `readabilityHandler` calls never overlap for one handle, so the frame
/// buffer is only ever touched by one call at a time.
private final class FrameDecoder: @unchecked Sendable {
    private var frames = NowPlayingBridgeFrames()

    func decode(_ data: Data) -> (messages: [NowPlayingBridgeMessage], corrupt: Bool) {
        let payloads = frames.append(data)
        return (payloads.compactMap(NowPlayingBridgeMessage.decode), frames.isCorrupt)
    }
}

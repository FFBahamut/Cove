import CoreAudio
import CoveCore
import Foundation

/// Render-side snapshot of the spectrum, mutated in place by the pipeline and
/// read by the SwiftUI `Canvas` inside a `TimelineView`. Not
/// `@Observable`: 60 Hz data must not invalidate SwiftUI view bodies; the
/// TimelineView's frame clock pulls the latest values instead.
@MainActor
public final class SpectrumFrame {
    public static let barCount = 40
    public static let ambientBarCount = 4

    /// Mirror-symmetric bars (bass in the centre), `[0, 1]`, after
    /// `LevelDynamics` (the open island's tuning).
    public private(set) var bars: [Float] = Array(repeating: 0, count: SpectrumFrame.barCount)
    private var barsRaw: [Float] = Array(repeating: 0, count: SpectrumFrame.barCount)
    private var barDynamics = LevelDynamics(count: SpectrumFrame.barCount, tuning: .panel)
    /// Four aggregated levels (bass -> treble) for the mini bars beside the
    /// notch (attached style).
    public private(set) var ambientLevels: [Float] = Array(repeating: 0, count: SpectrumFrame.ambientBarCount)
    /// Mirror-symmetric levels for the closed floating capsule's waveform,
    /// after `LevelDynamics` (the capsule's tuning).
    public private(set) var compactLevels: [Float] = Array(repeating: 0, count: VisualizerGeometry.compactBarCount)
    private var compactRaw: [Float] = Array(repeating: 0, count: VisualizerGeometry.compactBarCount)
    private var compactDynamics = LevelDynamics(count: VisualizerGeometry.compactBarCount, tuning: .capsule)
    /// Current RMS level.
    public private(set) var level: Float = 0
    /// Peak-hold "afterglow" per bar (drawn as a faint ghost behind each bar).
    public private(set) var peaks: [Float] = Array(repeating: 0, count: SpectrumFrame.barCount)
    /// Beat envelope `[0, 1]` (jumps on a kick, decays in ~0.2 s).
    public private(set) var beat: Float = 0
    /// Largest value currently on screen (bars or peaks) - drives idle pausing.
    public private(set) var maxValue: Float = 0
    private var peakHolds: [Float] = Array(repeating: 0, count: SpectrumFrame.barCount)
    private var peakVelocities: [Float] = Array(repeating: 0, count: SpectrumFrame.barCount)

    public init() {}

    func update(bands: [Float], level: Float, deltaTime: Float) {
        bands.withUnsafeBufferPointer { source in
            barsRaw.withUnsafeMutableBufferPointer { destination in
                SpectrumMath.fillSymmetric(bands: source, into: destination)
            }
            ambientLevels.withUnsafeMutableBufferPointer { destination in
                SpectrumMath.fillGroups(bands: source, into: destination)
            }
            compactRaw.withUnsafeMutableBufferPointer { destination in
                SpectrumMath.fillSymmetric(bands: source, into: destination)
            }
        }
        compactRaw.withUnsafeBufferPointer { raw in
            compactDynamics.process(raw, beat: beat, deltaTime: deltaTime)
        }
        for i in compactLevels.indices { compactLevels[i] = compactDynamics.output[i] }
        barsRaw.withUnsafeBufferPointer { raw in
            barDynamics.process(raw, beat: beat, deltaTime: deltaTime)
        }
        for i in bars.indices { bars[i] = barDynamics.output[i] }
        bars.withUnsafeBufferPointer { values in
            peaks.withUnsafeMutableBufferPointer { peaks in
                peakHolds.withUnsafeMutableBufferPointer { holds in
                    peakVelocities.withUnsafeMutableBufferPointer { velocities in
                        SpectrumMath.updatePeaks(
                            values: values, peaks: peaks, holds: holds,
                            velocities: velocities, deltaTime: deltaTime)
                    }
                }
            }
        }
        self.level = level.isFinite ? level : 0
        var largest: Float = 0
        for value in bars where value > largest { largest = value }
        for value in peaks where value > largest { largest = value }
        maxValue = largest
    }

    func setBeat(_ pulse: Float) {
        beat = pulse.isFinite ? min(max(pulse, 0), 1) : 0
    }

    func decay(factor: Float) {
        barDynamics.decay(factor: factor)
        for i in bars.indices { bars[i] = barDynamics.output[i] }
        for i in ambientLevels.indices { ambientLevels[i] *= factor }
        compactDynamics.decay(factor: factor)
        for i in compactLevels.indices { compactLevels[i] = compactDynamics.output[i] }
        for i in peaks.indices {
            peaks[i] *= factor
            peakVelocities[i] = 0
            peakHolds[i] = 0
        }
        level *= factor
        beat *= factor
        maxValue *= factor
    }
}

/// Owns the audio source (SCK tap or the test signal), the ring buffer, the
/// analyzer and the tick timer.
///
/// Modes: stopped (no timer), probing (8 Hz RMS check, no FFT) and visualizing
/// (FFT + beat detection at the pacer's rate). After 20 s of silence with no
/// output device running, the SCK stream itself is stopped (`.standby`) until
/// `OutputActivityMonitor` reports playback again.
@MainActor
final class AudioPipeline {
    enum Mode: Equatable {
        case stopped
        case probing
        case visualizing
    }

    enum Source: Equatable {
        case none
        case systemAudio
        case testSignal
    }

    static let visualizingInterval: TimeInterval = 1.0 / RenderPacer.fullRate

    let frame = SpectrumFrame()
    private let ring = SPSCRingBuffer(minimumCapacity: 32_768)
    private let analyzer: SpectrumAnalyzer?
    private let testSignal = TestSignalGenerator(
        sampleRate: Double(SystemAudioCapture.sampleRate), maxFrameCount: 4_096)
    private let timer = MainRunLoopTimer()

    private lazy var capture: any AudioCaptureBackend = makeCapture()

    private(set) var captureStatus: AudioCaptureStatus = .idle {
        didSet {
            if captureStatus != oldValue { onCaptureStatusChange?(captureStatus) }
        }
    }
    private(set) var isAudioActive = false
    /// Turns the raw level into "playing" with hysteresis, so quiet bits and
    /// the gap between songs don't flip Live / Listening back and forth.
    /// On: RMS above 0.0035 (about -49 dBFS) counts as playing; off = 60 % of
    /// that.
    private var activityGate = ActivityGate(onLevel: 0.0035, offLevel: 0.0021, riseDelay: 0.1, fallDelay: 2.5)
    private(set) var mode: Mode = .stopped
    private var requestedMode: Mode = .probing
    private var demand: RenderDemand = .none
    private var pacer = RenderPacer()
    private var beatDetector = BeatDetector()
    private var scheduledInterval: TimeInterval = 0
    private var publishedTempo = 0
    private var lastTempoPublish: TimeInterval = 0
    private(set) var renderRate: Double = 0 {
        didSet {
            if renderRate != oldValue { onRenderRateChange?(renderRate) }
        }
    }
    private var standbyPolicy = CaptureStandbyPolicy()
    private let standbyTimer = MainRunLoopTimer()
    /// Any audio output device running somewhere (nil = unknown).
    private var outputRunning: Bool?
    /// Spotify / Music say they're playing. Core Audio's per-app flag can
    /// miss that (it did for Spotify), and the tap is down in standby, so
    /// without this a song resumed after a long pause never woke capture.
    private var playerPlaying = false
    /// What standby decides on: the Core Audio flag, or a playing player.
    private var effectiveOutputRunning: Bool? { playerPlaying ? true : outputRunning }
    /// The coordinator's intent (overlay visible); standby only parks it.
    private var wantsCapture = false
    private var lifecycleTask: Task<Void, Never>?
    private var lifecycleGeneration = 0
    /// Audio processes the tap leaves out (`AudioSourcePolicy`), sorted.
    private(set) var excludedProcesses: [AudioObjectID] = []
    private var lastTick: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var ticksWithoutSamples = 0

    var testSignalEnabled = false {
        didSet {
            guard testSignalEnabled != oldValue else { return }
            ring.discardAll()
            analyzer?.reset()
            // A different source: judge it afresh (no 2.5 s hold-over).
            activityGate.reset()
            applyMode()
            evaluateStandby()
        }
    }

    /// Battery / Low Power Mode caps (re-paces immediately).
    var powerProfile: PowerProfile {
        get { pacer.power }
        set {
            guard newValue != pacer.power else { return }
            pacer.power = newValue
            if mode != .stopped { updatePacing(now: ProcessInfo.processInfo.systemUptime) }
        }
    }

    /// Set once the user has answered the Screen Recording prompt: capture
    /// then asks ScreenCaptureKit directly instead of the cached preflight
    /// (see `SystemAudioCapture.start(skipPreflight:)`).
    var skipsPermissionPreflight = false

    var onAudioActivityChange: ((Bool) -> Void)?
    /// Render rate changed (fps; 0 = paused). Fires rarely (state changes).
    var onRenderRateChange: ((Double) -> Void)?
    /// Tempo estimate changed (whole BPM; 0 = unknown). At most ~1 Hz.
    var onTempoChange: ((Int) -> Void)?
    var onCaptureStatusChange: ((AudioCaptureStatus) -> Void)?

    var source: Source {
        if testSignalEnabled { return .testSignal }
        return captureStatus == .running ? .systemAudio : .none
    }

    init() {
        analyzer = try? SpectrumAnalyzer(configuration: SpectrumConfiguration(autoGain: true))
    }

    // MARK: - Capture lifecycle

    /// Core Audio tap on macOS 14.2+ (ScreenCaptureKit as the fallback, and
    /// the only source on 14.0-14.1).
    private func makeCapture() -> any AudioCaptureBackend {
        let onStop: @Sendable (AudioCaptureStatus, ObjectIdentifier) -> Void = { [weak self] status, identity in
            Task { @MainActor [weak self] in self?.captureDidStop(status, identity: identity) }
        }
        let screenCapture = SystemAudioCapture(ring: ring, statusHandler: onStop)
        if #available(macOS 14.2, *) {
            let tap = CoreAudioTapCapture(ring: ring) { [weak self] in
                Task { @MainActor [weak self] in self?.outputRouteChanged() }
            }
            return FallbackCapture(primary: tap, secondary: screenCapture)
        }
        return screenCapture
    }

    /// The default output device changed (AirPods connected...). A running
    /// tap is clocked by the old device, so rebuild it.
    private func outputRouteChanged() {
        guard wantsCapture, captureStatus == .running else { return }
        restartCapture()
    }

    /// Starts system-audio capture (no-op if already running/starting,
    /// or parked in standby - the output listener wakes it).
    func startCapture() {
        wantsCapture = true
        guard captureStatus != .running, captureStatus != .starting, captureStatus != .standby else { return }
        standbyPolicy.reset()
        captureStatus = .starting
        let skipPreflight = skipsPermissionPreflight
        let excluded = excludedProcesses
        enqueueLifecycle { capture in
            await capture.start(skipPreflight: skipPreflight, excluding: excluded)
        }
    }

    /// Stops the tap and releases the stream. The status flips to `.idle`
    /// immediately so an immediate `startCapture()` (hide -> show quickly) is
    /// not swallowed by the "already running" guard; the start is queued
    /// behind this stop.
    func stopCapture() {
        wantsCapture = false
        standbyTimer.invalidate()
        standbyPolicy.reset()
        captureStatus = .idle
        enqueueLifecycle { capture in
            await capture.stop()
            return .idle
        }
    }

    /// Stop + start (used after permission changes or display changes).
    /// In standby there is no stream to restart: it stays parked.
    func restartCapture() {
        wantsCapture = true
        guard captureStatus != .standby else { return }
        standbyPolicy.reset()
        captureStatus = .starting
        let skipPreflight = skipsPermissionPreflight
        let excluded = excludedProcesses
        enqueueLifecycle { capture in
            await capture.stop()
            return await capture.start(skipPreflight: skipPreflight, excluding: excluded)
        }
    }

    /// New set of processes to leave out. A running (or starting) tap is
    /// rebuilt with it; otherwise the next start uses it.
    func setExcludedProcesses(_ processes: [AudioObjectID]) {
        let sorted = processes.sorted()
        guard sorted != excludedProcesses else { return }
        excludedProcesses = sorted
        if wantsCapture && (captureStatus == .running || captureStatus == .starting) {
            restartCapture()
        }
    }

    private func captureDidStop(_ status: AudioCaptureStatus, identity: ObjectIdentifier) {
        // SCK tore the stream down (display sleep/disconnect, permission
        // revoked...). Release our reference and surface the reason - unless
        // the report is about a stream that a retry already replaced.
        enqueueLifecycle { capture in
            await capture.releaseIfCurrent(identity) ? status : nil
        }
    }

    /// Serializes lifecycle operations: each one awaits the previous, so
    /// the backend's `start`/`stop` never overlap (its documented
    /// contract for `@unchecked Sendable`).
    ///
    /// The operation returns the resulting status, or nil for "no change".
    /// Only the most recently enqueued operation publishes its status, so a
    /// superseded operation finishing late cannot overwrite a newer intent
    /// (e.g. a stop completing after the user already asked to start again).
    private func enqueueLifecycle(
        _ operation: @escaping @Sendable (any AudioCaptureBackend) async -> AudioCaptureStatus?
    ) {
        let capture = self.capture
        let previous = lifecycleTask
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        lifecycleTask = Task { [weak self] in
            await previous?.value
            let status = await operation(capture)
            guard let self else { return }
            guard self.lifecycleGeneration == generation else { return }
            self.lifecycleTask = nil
            if let status {
                if status != .running {
                    self.ring.discardAll()
                }
                self.captureStatus = status
            }
            self.applyMode()
            self.evaluateStandby()
        }
    }

    // MARK: - Standby

    /// Core Audio reported a change in output-device activity.
    func setOutputDeviceRunning(_ running: Bool?) {
        guard running != outputRunning else { return }
        outputRunning = running
        evaluateStandby()
    }

    /// The Now Playing player started or stopped playing.
    func setPlayerPlaying(_ playing: Bool) {
        guard playing != playerPlaying else { return }
        playerPlaying = playing
        evaluateStandby()
    }

    /// Re-evaluated only on events (activity, output-device or status
    /// changes) plus one one-shot timer for the grace deadline - never per tick.
    private func evaluateStandby() {
        // The simulated signal needs no capture; standby (if any) simply
        // stays parked until real output starts.
        guard wantsCapture, !testSignalEnabled else {
            standbyTimer.invalidate()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        switch captureStatus {
        case .running:
            if standbyPolicy.update(outputRunning: effectiveOutputRunning, audioActive: isAudioActive, now: now)
                == .standby
            {
                enterStandby()
            } else if let deadline = standbyPolicy.standbyDeadline {
                standbyTimer.schedule(interval: max(deadline - now, 0) + 0.05, repeats: false, tolerance: 0.5) {
                    [weak self] in
                    self?.evaluateStandby()
                }
            } else {
                standbyTimer.invalidate()
            }
        case .standby:
            standbyTimer.invalidate()
            if standbyPolicy.update(outputRunning: effectiveOutputRunning, audioActive: false, now: now) == .capture {
                wakeFromStandby()
            }
        default:
            standbyTimer.invalidate()
        }
    }

    private func enterStandby() {
        standbyTimer.invalidate()
        captureStatus = .standby
        enqueueLifecycle { capture in
            await capture.stop()
            return .standby
        }
    }

    private func wakeFromStandby() {
        standbyPolicy.reset()
        captureStatus = .starting
        let skipPreflight = skipsPermissionPreflight
        let excluded = excludedProcesses
        enqueueLifecycle { capture in
            await capture.start(skipPreflight: skipPreflight, excluding: excluded)
        }
    }

    // MARK: - Render clock

    /// Sets how much rendering the UI needs; the pacer may still idle when
    /// the picture has settled in silence.
    func setRenderDemand(_ newDemand: RenderDemand) {
        demand = newDemand
        requestedMode = newDemand == .none ? .probing : .visualizing
        applyMode()
    }

    /// Fully stops the clock (overlay hidden).
    func suspend() {
        requestedMode = .stopped
        applyMode()
    }

    private func applyMode() {
        let stopped = source == .none || analyzer == nil || requestedMode == .stopped
        if stopped {
            guard mode != .stopped || timer.isScheduled else { return }
            mode = .stopped
            timer.invalidate()
            scheduledInterval = 0
            frame.decay(factor: 0)
            beatDetector.reset()
            renderRate = 0
            publishTempo(0, force: true)
            activityGate.reset()
            setAudioActive(false)
            return
        }
        updatePacing(now: ProcessInfo.processInfo.systemUptime)
    }

    /// Re-evaluates the pacer and reschedules the timer only if its interval
    /// actually changed (no per-tick timer churn).
    private func updatePacing(now: TimeInterval) {
        let rate = pacer.update(demand: demand, audioActive: isAudioActive, peakValue: frame.maxValue, now: now)
        let newMode: Mode = rate > 0 ? .visualizing : .probing
        let interval = pacer.analysisInterval
        if newMode == .probing && mode == .visualizing {
            beatDetector.reset()
            frame.setBeat(0)
        }
        mode = newMode
        renderRate = rate
        guard interval != scheduledInterval || !timer.isScheduled else { return }
        scheduledInterval = interval
        lastTick = now
        timer.schedule(interval: interval, tolerance: interval * 0.15) { [weak self] in
            self?.tick()
        }
    }

    private func tick() {
        guard let analyzer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(max(now - lastTick, 0), 0.25)
        lastTick = now

        var received = 0
        switch source {
        case .testSignal:
            let frames = max(Int(Double(SystemAudioCapture.sampleRate) * elapsed), 1)
            let rendered = testSignal.render(frameCount: frames)
            analyzer.push(rendered)
            received = rendered.count
        case .systemAudio:
            received = analyzer.pull(from: ring)
        case .none:
            received = 0
        }

        if received == 0 {
            // SCK stops delivering buffers during silence; after ~100 ms
            // shift in zeros so bars decay instead of freezing.
            ticksWithoutSamples += 1
            if Double(ticksWithoutSamples) * max(elapsed, Self.visualizingInterval) >= 0.1 {
                analyzer.pushSilence(count: analyzer.configuration.fftSize)
            }
        } else {
            ticksWithoutSamples = 0
        }

        let level: Float
        if mode == .visualizing {
            analyzer.analyze(deltaTime: Float(elapsed))
            level = analyzer.rms
            beatDetector.process(amplitudes: analyzer.bandAmplitudes, deltaTime: elapsed, now: now)
            frame.update(bands: analyzer.bands, level: level, deltaTime: Float(elapsed))
            frame.setBeat(beatDetector.pulse)
            publishTempo(Int(beatDetector.bpm.rounded()), force: false, now: now)
        } else {
            level = analyzer.measureLevel()
        }
        setAudioActive(activityGate.update(level: level, now: now))
        updatePacing(now: now)
    }

    private func publishTempo(_ tempo: Int, force: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard tempo != publishedTempo else { return }
        guard force || now - lastTempoPublish >= 1 else { return }
        publishedTempo = tempo
        lastTempoPublish = now
        onTempoChange?(tempo)
    }

    private func setAudioActive(_ active: Bool) {
        guard active != isAudioActive else { return }
        isAudioActive = active
        onAudioActivityChange?(active)
        evaluateStandby()
    }
}

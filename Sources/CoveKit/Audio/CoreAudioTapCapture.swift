import AudioToolbox
import CoreAudio
import CoveCore
import Foundation

/// What `AudioPipeline` needs from a system-audio source. Implementations
/// write mono 48 kHz samples into the ring from their real-time callback.
/// `start` / `stop` / `releaseIfCurrent` are only ever called one at a time
/// (the pipeline serializes them).
protocol AudioCaptureBackend: AnyObject, Sendable {
    /// `processes`: audio process objects to leave out of the capture (the
    /// tap only; ScreenCaptureKit hears everything).
    func start(skipPreflight: Bool, excluding processes: [AudioObjectID]) async -> AudioCaptureStatus
    func stop() async
    /// Stops only if `identity` is still the running session.
    func releaseIfCurrent(_ identity: ObjectIdentifier) async -> Bool
}

extension AudioCaptureBackend {
    func start(skipPreflight: Bool) async -> AudioCaptureStatus {
        await start(skipPreflight: skipPreflight, excluding: [])
    }
}

/// System audio through a Core Audio process tap (macOS 14.2+): a global
/// tap on everything that plays, read through a private aggregate device.
///
/// Unlike ScreenCaptureKit this needs no Screen Recording grant, only
/// "System Audio Recording", which macOS asks for with a plain Allow
/// prompt the first time (see `SystemAudioPermission`).
///
/// The IO block downmixes to mono, resamples to 48 kHz and writes into the
/// ring: no allocation, no locks. When the default output device changes,
/// the aggregate is clocked by a device that's no longer in use, so
/// `routeChanged` asks the owner to restart. Rate and layout changes on the
/// same device (a call switching headphones to headset mode) are applied
/// in place, and a watchdog restarts a tap whose IO has stalled.
///
/// `@unchecked Sendable`: the real-time state is touched only on `ioQueue`
/// (and set up before the IO proc starts); lifecycle state only by the
/// serialized `start` / `stop`.
@available(macOS 14.2, *)
final class CoreAudioTapCapture: AudioCaptureBackend, @unchecked Sendable {
    private let ring: SPSCRingBuffer
    private let routeChanged: @Sendable () -> Void
    private let ioQueue = DispatchQueue(label: "com.cove.capture.tap", qos: .userInteractive)

    // Real-time scratch, allocated once.
    private static let chunk = 4_096
    private let mono: UnsafeMutablePointer<Float>
    private let resampled: UnsafeMutablePointer<Float>
    private let resampledCapacity: Int
    private var resampler = LinearResampler(inputRate: 48_000, outputRate: Double(SystemAudioCapture.sampleRate))
    /// Which buffers of the aggregate's input belong to the tap (they come
    /// after any input streams of the clock device, e.g. a headset mic).
    private var tapBufferCount = 1
    private var tapIsInterleaved = true

    // Lifecycle (serialized by the owner).
    private var tapID = CoreAudioTapCapture.unknown
    private var aggregateID = CoreAudioTapCapture.unknown
    private var procID: AudioDeviceIOProcID?
    private var routeListener: AudioObjectPropertyListenerBlock?
    private var formatListeners:
        [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    private var watchdog: DispatchSourceTimer?

    // Watchdog state (ioQueue only).
    /// IO callbacks so far; the watchdog notices when it stops moving.
    private var ioCallbacks = 0
    private var watchdogSeen = 0
    private var quietChecks = 0
    private var flowingChecks = 0
    private var watchdogRestarts = 0
    private static let watchdogInterval: Double = 2
    private var session: Session?
    private final class Session {}
    private static let unknown = AudioObjectID(kAudioObjectUnknown)

    init(ring: SPSCRingBuffer, routeChanged: @escaping @Sendable () -> Void) {
        self.ring = ring
        self.routeChanged = routeChanged
        mono = .allocate(capacity: Self.chunk)
        mono.initialize(repeating: 0, count: Self.chunk)
        // Enough for 4096 input samples at rates down to 8 kHz.
        resampledCapacity = Self.chunk * 6 + 1
        resampled = .allocate(capacity: resampledCapacity)
        resampled.initialize(repeating: 0, count: resampledCapacity)
    }

    deinit {
        mono.deinitialize(count: Self.chunk)
        mono.deallocate()
        resampled.deinitialize(count: resampledCapacity)
        resampled.deallocate()
    }

    // MARK: - Lifecycle

    /// `skipPreflight` is a ScreenCaptureKit notion; the tap's permission
    /// check is live, so it's ignored here. Asks for permission if macOS
    /// hasn't yet (a one-click Allow prompt). `processes` are left out of
    /// the tap (a call while music plays, everything but music with "React
    /// to: Music only"); changing them means a new tap.
    func start(skipPreflight: Bool, excluding processes: [AudioObjectID]) async -> AudioCaptureStatus {
        if session != nil { return .running }
        switch SystemAudioPermission.current {
        case .denied:
            return .permissionDenied
        case .undetermined:
            guard await SystemAudioPermission.request() else { return .permissionDenied }
        case .granted, .unknown:
            break
        }

        guard let outputUID = OutputActivityMonitor.defaultOutputUID() else { return .failed("no output device") }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: processes)
        description.uuid = UUID()
        description.name = "Cove"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var newTap = Self.unknown
        var status = AudioHardwareCreateProcessTap(description, &newTap)
        guard status == noErr, newTap != Self.unknown else {
            return Self.failure("create tap", status)
        }
        tapID = newTap

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Cove System Audio",
            kAudioAggregateDeviceUIDKey: "com.cove.tap." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                ]
            ],
        ]
        var newAggregate = Self.unknown
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAggregate)
        guard status == noErr, newAggregate != Self.unknown else {
            teardown()
            return Self.failure("create aggregate device", status)
        }
        aggregateID = newAggregate

        // Configure the real-time state before the IO proc can run.
        applyFormat(tap: newTap, aggregate: newAggregate)
        ioCallbacks = 0
        watchdogSeen = 0
        quietChecks = 0

        var newProc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&newProc, newAggregate, ioQueue) { [self] _, input, _, _, _ in
            ingest(input)
        }
        guard status == noErr, let newProc else {
            teardown()
            return Self.failure("create IO proc", status)
        }
        procID = newProc

        status = AudioDeviceStart(newAggregate, newProc)
        guard status == noErr else {
            teardown()
            return Self.failure("start", status)
        }
        session = Session()
        watchRoute()
        watchFormat(aggregate: newAggregate, tap: newTap)
        startWatchdog()
        return .running
    }

    func stop() async {
        teardown()
    }

    func releaseIfCurrent(_ identity: ObjectIdentifier) async -> Bool {
        guard let session, ObjectIdentifier(session) == identity else { return false }
        teardown()
        return true
    }

    /// Releases everything that exists, in reverse order. Safe to repeat.
    private func teardown() {
        unwatchRoute()
        unwatchFormat()
        watchdog?.cancel()
        watchdog = nil
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            self.procID = nil
        }
        // Let a callback, listener or watchdog tick already queued finish
        // before the state changes.
        ioQueue.sync {}
        if aggregateID != Self.unknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = Self.unknown
        }
        if tapID != Self.unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = Self.unknown
        }
        resampler.reset()
        session = nil
    }

    // MARK: - Output route

    private func watchRoute() {
        guard routeListener == nil else { return }
        let notify = routeChanged
        let block: AudioObjectPropertyListenerBlock = { @Sendable _, _ in notify() }
        routeListener = block
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, ioQueue, block)
    }

    private func unwatchRoute() {
        guard let block = routeListener else { return }
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, ioQueue, block)
        routeListener = nil
    }

    // MARK: - Format changes and stalls

    /// A call can change the output under a running tap: Bluetooth
    /// headphones switch to headset mode (16 or 24 kHz instead of 48, and a
    /// microphone stream appears), or the call app changes the rate of the
    /// device it shares with music. Same device, so no route change - but a
    /// resampler still set for 48 kHz would feed the FFT nonsense. These
    /// listeners run on `ioQueue`, in step with `ingest`, and update the
    /// real-time state in place: no new tap, no gap.
    private func watchFormat(aggregate: AudioObjectID, tap: AudioObjectID) {
        let watched: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (aggregate, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
            (aggregate, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
            (aggregate, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
            (tap, kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal),
        ]
        for (object, selector, scope) in watched {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { @Sendable [weak self] _, _ in
                self?.formatChanged(aggregate: aggregate, tap: tap)
            }
            if AudioObjectAddPropertyListenerBlock(object, &address, ioQueue, block) == noErr {
                formatListeners.append((object, address, block))
            }
        }
    }

    private func unwatchFormat() {
        for listener in formatListeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(listener.object, &address, ioQueue, listener.block)
        }
        formatListeners.removeAll()
    }

    /// On `ioQueue`. A dead aggregate (its device went away mid-call) needs
    /// a new tap; anything else is re-read.
    private func formatChanged(aggregate: AudioObjectID, tap: AudioObjectID) {
        guard Self.isAlive(aggregate) else {
            routeChanged()
            return
        }
        applyFormat(tap: tap, aggregate: aggregate)
    }

    /// Reads the tap's layout and the clock's rate into the real-time
    /// state. Called before the IO proc exists, then only on `ioQueue`.
    private func applyFormat(tap: AudioObjectID, aggregate: AudioObjectID) {
        let format = Self.tapFormat(tap)
        let channels = max(Int(format?.mChannelsPerFrame ?? 2), 1)
        tapIsInterleaved = (format?.mFormatFlags ?? 0) & AudioFormatFlags(kAudioFormatFlagIsNonInterleaved) == 0
        tapBufferCount = tapIsInterleaved ? 1 : channels
        let rate = Self.nominalRate(aggregate) ?? format?.mSampleRate ?? 48_000
        let fresh = LinearResampler(inputRate: rate, outputRate: Double(SystemAudioCapture.sampleRate))
        if fresh.inputRate != resampler.inputRate { resampler = fresh }
    }

    /// Core Audio can stop calling a tap's IO proc without telling anyone
    /// (the aggregate's clock device reconfigured under it, as when a call
    /// flips headphones into headset mode). A
    /// running aggregate calls it continuously, silence included, so a
    /// counter that stops moving means a stall: ask for a new tap. Retries
    /// back off (4 s, 8 s ... 64 s) until audio flows again for 30 s.
    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(
            deadline: .now() + Self.watchdogInterval, repeating: Self.watchdogInterval, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.checkIOFlow() }
        watchdog = timer
        timer.resume()
    }

    private func checkIOFlow() {
        if ioCallbacks != watchdogSeen {
            watchdogSeen = ioCallbacks
            quietChecks = 0
            flowingChecks += 1
            if flowingChecks >= 15 { watchdogRestarts = 0 }
            return
        }
        flowingChecks = 0
        quietChecks += 1
        if quietChecks >= 2 << min(watchdogRestarts, 4) {
            quietChecks = 0
            watchdogRestarts += 1
            routeChanged()
        }
    }

    // MARK: - Real-time path (ioQueue)

    private func ingest(_ input: UnsafePointer<AudioBufferList>) {
        ioCallbacks &+= 1
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let count = buffers.count
        guard count >= tapBufferCount else { return }
        let first = count - tapBufferCount

        if tapIsInterleaved {
            guard let raw = buffers[first].mData else { return }
            let channels = max(Int(buffers[first].mNumberChannels), 1)
            let samples = raw.assumingMemoryBound(to: Float.self)
            let frames = Int(buffers[first].mDataByteSize) / (MemoryLayout<Float>.stride * channels)
            var offset = 0
            while offset < frames {
                let n = min(frames - offset, Self.chunk)
                let base = samples + offset * channels
                if channels == 1 {
                    mono.update(from: base, count: n)
                } else {
                    for frame in 0..<n {
                        mono[frame] = (base[frame * channels] + base[frame * channels + 1]) * 0.5
                    }
                }
                push(n)
                offset += n
            }
        } else {
            guard let leftRaw = buffers[first].mData else { return }
            let left = leftRaw.assumingMemoryBound(to: Float.self)
            let right = tapBufferCount > 1 ? buffers[first + 1].mData?.assumingMemoryBound(to: Float.self) : nil
            var frames = Int(buffers[first].mDataByteSize) / MemoryLayout<Float>.stride
            if tapBufferCount > 1 {
                frames = min(frames, Int(buffers[first + 1].mDataByteSize) / MemoryLayout<Float>.stride)
            }
            var offset = 0
            while offset < frames {
                let n = min(frames - offset, Self.chunk)
                if let right {
                    for frame in 0..<n {
                        mono[frame] = (left[offset + frame] + right[offset + frame]) * 0.5
                    }
                } else {
                    mono.update(from: left + offset, count: n)
                }
                push(n)
                offset += n
            }
        }
    }

    @inline(__always)
    private func push(_ count: Int) {
        let written = resampler.process(mono, count: count, into: resampled, capacity: resampledCapacity)
        if written > 0 { _ = ring.write(resampled, count: written) }
    }

    // MARK: - Core Audio queries

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    private static func tapFormat(_ tap: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = Self.address(kAudioTapPropertyFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr else { return nil }
        return format
    }

    private static func isAlive(_ device: AudioObjectID) -> Bool {
        var address = Self.address(kAudioDevicePropertyDeviceIsAlive)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr else { return false }
        return alive != 0
    }

    private static func nominalRate(_ device: AudioObjectID) -> Double? {
        var address = Self.address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr, rate > 0 else { return nil }
        return rate
    }

    private static func failure(_ step: String, _ status: OSStatus) -> AudioCaptureStatus {
        .failed("\(step) failed (\(status))")
    }
}

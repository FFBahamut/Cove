import Accelerate
import CoreAudio
import CoreGraphics
import CoreMedia
import CoveCore
import Foundation
import ScreenCaptureKit

/// Outcome of a capture start attempt / the capture's current health.
public enum AudioCaptureStatus: Sendable, Equatable {
    case idle
    case starting
    case running
    /// Parked: nothing is playing anywhere, so the stream is shut down to
    /// save power. Resumes automatically when an app starts audio output.
    case standby
    case permissionDenied
    case failed(String)

    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .starting: return "Starting…"
        case .running: return "Live system audio"
        case .standby: return "Standby (nothing playing)"
        case .permissionDenied: return "\(CaptureBackend.permissionName) permission required"
        case .failed(let reason): return "Unavailable: \(reason)"
        }
    }
}

/// System audio tap via ScreenCaptureKit (48 kHz stereo, plus the tiny 2x2
/// video stream SCK insists on).
///
/// The sample callback only maps the buffer, downmixes to mono into a
/// preallocated scratch buffer and pushes into the ring - no allocation, no
/// locks. Until the user has answered the permission prompt, permission is
/// preflighted so a missing grant becomes `.permissionDenied` instead of a
/// system dialog.
///
/// `@unchecked Sendable`: the hot-path state is fixed after init and only used
/// on `sampleQueue`; `start`/`stop` are only ever called one at a time by
/// `AudioPipeline` on the main actor.
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let sampleRate = 48_000
    static let channelCount = 2

    private let ring: SPSCRingBuffer
    /// Called (on an SCK queue) when the system stops a stream. Carries the
    /// stream's identity so the owner can ignore reports about streams that
    /// were already replaced.
    private let statusHandler: @Sendable (AudioCaptureStatus, ObjectIdentifier) -> Void

    private let sampleQueue = DispatchQueue(label: "com.cove.capture.audio", qos: .userInteractive)
    private let videoQueue = DispatchQueue(label: "com.cove.capture.video", qos: .background)

    // Real-time scratch (allocated once; touched only on `sampleQueue`).
    private let scratchCapacity = 4_096
    private let scratch: UnsafeMutablePointer<Float>
    private let bufferList: UnsafeMutableAudioBufferListPointer
    private let bufferListByteSize: Int
    private static let maximumBuffers = 8

    // Lifecycle state (serialized by the owner, see type comment).
    private var stream: SCStream?

    init(ring: SPSCRingBuffer, statusHandler: @escaping @Sendable (AudioCaptureStatus, ObjectIdentifier) -> Void) {
        self.ring = ring
        self.statusHandler = statusHandler
        scratch = .allocate(capacity: scratchCapacity)
        scratch.initialize(repeating: 0, count: scratchCapacity)
        bufferList = AudioBufferList.allocate(maximumBuffers: Self.maximumBuffers)
        bufferListByteSize = AudioBufferList.sizeInBytes(maximumBuffers: Self.maximumBuffers)
        super.init()
    }

    deinit {
        scratch.deinitialize(count: scratchCapacity)
        scratch.deallocate()
        free(bufferList.unsafeMutablePointer)
    }

    /// Stream configuration (exposed for tests).
    static func makeConfiguration() -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.sampleRate = sampleRate
        configuration.channelCount = channelCount
        configuration.excludesCurrentProcessAudio = true
        // Minimal video overhead: SCK needs a display filter, so request the
        // smallest frame it reliably accepts at 1 FPS and ignore the frames.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.showsCursor = false
        configuration.queueDepth = 3
        return configuration
    }

    var isRunning: Bool { stream != nil }

    // MARK: - Lifecycle

    /// Starts the capture. Never throws and never crashes on missing
    /// permission: returns `.permissionDenied` / `.failed` instead.
    ///
    /// `skipPreflight`: `CGPreflightScreenCaptureAccess()` is cached per
    /// process and can keep saying "no" after the user switches Cove on. Once
    /// the user has answered the prompt, ScreenCaptureKit is asked directly
    /// instead. It can't prompt again at that point, and it's the real
    /// authority. Before that, the preflight keeps launch silent.
    func start(skipPreflight: Bool = false) async -> AudioCaptureStatus {
        if stream != nil { return .running }
        guard skipPreflight || CGPreflightScreenCaptureAccess() else { return .permissionDenied }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else {
                return .failed("no capturable display")
            }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let newStream = SCStream(filter: filter, configuration: Self.makeConfiguration(), delegate: self)
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
            try await newStream.startCapture()
            stream = newStream
            return .running
        } catch let error as SCStreamError where error.code == .userDeclined {
            return .permissionDenied
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// ScreenCaptureKit can't leave single processes out: it hears
    /// everything, whatever `processes` says.
    func start(skipPreflight: Bool, excluding processes: [AudioObjectID]) async -> AudioCaptureStatus {
        await start(skipPreflight: skipPreflight)
    }

    /// Stops the capture if running. Safe to call repeatedly.
    func stop() async {
        guard let activeStream = stream else { return }
        stream = nil
        do {
            try await activeStream.stopCapture()
        } catch {
            // The stream may already have been torn down by the system (e.g.
            // display disconnected); there is nothing left to release.
        }
        try? activeStream.removeStreamOutput(self, type: .audio)
        try? activeStream.removeStreamOutput(self, type: .screen)
    }

    /// Handles a system-initiated stop: releases the stream only if it is
    /// still the current one. Returns false for stale reports (the stream
    /// was already stopped or replaced by a retry). Lifecycle-serialized like
    /// `start`/`stop`.
    func releaseIfCurrent(_ identity: ObjectIdentifier) async -> Bool {
        guard let activeStream = stream, ObjectIdentifier(activeStream) == identity else { return false }
        await stop()
        return true
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        // SCK queue: never touch `self.stream` here; hand off to the owner.
        statusHandler(.failed(error.localizedDescription), ObjectIdentifier(stream))
    }

    // MARK: - SCStreamOutput (real-time path)

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        ingestAudio(sampleBuffer)
    }

    @inline(__always)
    private func ingestAudio(_ sampleBuffer: CMSampleBuffer) {
        guard CMSampleBufferIsValid(sampleBuffer),
            CMSampleBufferDataIsReady(sampleBuffer),
            let format = CMSampleBufferGetFormatDescription(sampleBuffer),
            let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(format)
        else { return }

        let asbd = asbdPointer.pointee
        let isFloat = asbd.mFormatFlags & AudioFormatFlags(kAudioFormatFlagIsFloat) != 0
        guard asbd.mFormatID == AudioFormatID(kAudioFormatLinearPCM),
            isFloat,
            asbd.mBitsPerChannel == 32
        else { return }

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: bufferList.unsafeMutablePointer,
            bufferListSize: bufferListByteSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == OSStatus(noErr), blockBuffer != nil else { return }

        let buffers = bufferList
        let nonInterleaved = asbd.mFormatFlags & AudioFormatFlags(kAudioFormatFlagIsNonInterleaved) != 0

        if nonInterleaved, buffers.count >= 2,
            let leftRaw = buffers[0].mData, let rightRaw = buffers[1].mData
        {
            let frames = Int(min(buffers[0].mDataByteSize, buffers[1].mDataByteSize)) / MemoryLayout<Float>.stride
            downmixPlanar(
                left: leftRaw.assumingMemoryBound(to: Float.self),
                right: rightRaw.assumingMemoryBound(to: Float.self),
                frames: frames
            )
        } else if buffers.count >= 1, let raw = buffers[0].mData {
            let channels = max(Int(buffers[0].mNumberChannels), 1)
            let samples = raw.assumingMemoryBound(to: Float.self)
            let frames = Int(buffers[0].mDataByteSize) / (MemoryLayout<Float>.stride * channels)
            if channels == 1 {
                ring.write(samples, count: frames)
            } else {
                downmixInterleaved(samples, channels: channels, frames: frames)
            }
        }
    }

    @inline(__always)
    private func downmixPlanar(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frames: Int) {
        var half: Float = 0.5
        var offset = 0
        while offset < frames {
            let n = min(frames - offset, scratchCapacity)
            vDSP_vadd(left + offset, 1, right + offset, 1, scratch, 1, vDSP_Length(n))
            vDSP_vsmul(scratch, 1, &half, scratch, 1, vDSP_Length(n))
            ring.write(scratch, count: n)
            offset += n
        }
    }

    @inline(__always)
    private func downmixInterleaved(_ samples: UnsafePointer<Float>, channels: Int, frames: Int) {
        var half: Float = 0.5
        var offset = 0
        while offset < frames {
            let n = min(frames - offset, scratchCapacity)
            let base = samples + offset * channels
            vDSP_vadd(base, vDSP_Stride(channels), base + 1, vDSP_Stride(channels), scratch, 1, vDSP_Length(n))
            vDSP_vsmul(scratch, 1, &half, scratch, 1, vDSP_Length(n))
            ring.write(scratch, count: n)
            offset += n
        }
    }
}

extension SystemAudioCapture: AudioCaptureBackend {}

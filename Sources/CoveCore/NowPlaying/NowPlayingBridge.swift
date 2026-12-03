import Foundation

/// What Cove's Now Playing reader (Helpers/NowPlaying) reports: the system's
/// Now Playing (the track Control Center shows), read inside /usr/bin/perl
/// because macOS 15.4 and later refuse it to other apps. It's the one source
/// that knows which browser tab is actually playing, and it carries that
/// track's own artwork.
public enum NowPlayingBridgeMessage: Equatable, Sendable {
    /// The reader started.
    case ready
    /// Nothing is playing or paused.
    case nothing
    case info(NowPlayingBridgeState)

    /// Decodes one frame's payload (a binary property list). Nil for
    /// anything malformed.
    public static func decode(_ payload: Data) -> NowPlayingBridgeMessage? {
        guard let object = try? PropertyListSerialization.propertyList(from: payload, options: [], format: nil),
            let dictionary = object as? [String: Any],
            let type = dictionary["type"] as? String
        else { return nil }
        switch type {
        case "ready":
            return .ready
        case "none":
            return .nothing
        case "info":
            guard let title = (dictionary["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !title.isEmpty
            else { return .nothing }
            func text(_ key: String) -> String {
                (dictionary[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            func optionalText(_ key: String) -> String? {
                let value = text(key)
                return value.isEmpty ? nil : value
            }
            let rate = number(dictionary["rate"]) ?? 0
            let playing = flag(dictionary["playing"]) ?? (rate > 0)
            return .info(
                NowPlayingBridgeState(
                    title: title, artist: text("artist"), album: text("album"),
                    duration: number(dictionary["duration"]), elapsed: number(dictionary["elapsed"]),
                    rate: rate, timestamp: number(dictionary["timestamp"]), isPlaying: playing,
                    pid: number(dictionary["pid"]).map { Int32(min(max($0, 0), Double(Int32.max))) } ?? 0,
                    bundleID: optionalText("bundle"), parentBundleID: optionalText("parentBundle"),
                    artwork: (dictionary["artwork"] as? Data).flatMap { $0.isEmpty ? nil : $0 },
                    artworkUnchanged: flag(dictionary["artworkUnchanged"]) ?? false))
        default:
            return nil
        }
    }

    private static func number(_ value: Any?) -> Double? {
        let result: Double?
        switch value {
        case let value as Double: result = value
        case let value as Int: result = Double(value)
        case let value as NSNumber: result = value.doubleValue
        default: result = nil
        }
        return result.flatMap { $0.isFinite ? $0 : nil }
    }

    private static func flag(_ value: Any?) -> Bool? {
        switch value {
        case let value as Bool: return value
        case let value as NSNumber: return value.boolValue
        default: return nil
        }
    }
}

public struct NowPlayingBridgeState: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double?
    /// Elapsed seconds as of `timestamp`.
    public var elapsed: Double?
    public var rate: Double
    /// When `elapsed` was true (seconds since 2001, like `CFAbsoluteTime`).
    public var timestamp: Double?
    public var isPlaying: Bool
    public var pid: Int32
    /// The Now Playing client, and the app it belongs to (a browser for its
    /// helper or WebKit process).
    public var bundleID: String?
    public var parentBundleID: String?
    public var artwork: Data?
    /// The reader left the artwork out: it's the one it sent last.
    public var artworkUnchanged: Bool

    public init(
        title: String, artist: String = "", album: String = "", duration: Double? = nil, elapsed: Double? = nil,
        rate: Double = 0, timestamp: Double? = nil, isPlaying: Bool, pid: Int32 = 0, bundleID: String? = nil,
        parentBundleID: String? = nil, artwork: Data? = nil, artworkUnchanged: Bool = false
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.elapsed = elapsed
        self.rate = rate
        self.timestamp = timestamp
        self.isPlaying = isPlaying
        self.pid = pid
        self.bundleID = bundleID
        self.parentBundleID = parentBundleID
        self.artwork = artwork
        self.artworkUnchanged = artworkUnchanged
    }

    /// The app to credit (canonical, so a browser's helper reads as the
    /// browser), nil when the reader couldn't tell (then the PID decides).
    public var appBundleID: String? {
        (parentBundleID ?? bundleID).map(AudioSourceCatalog.canonicalBundleID)
    }

    /// Elapsed seconds at `referenceTime` (seconds since 2001): moved on by
    /// the playback rate while playing, never past the end.
    ///
    /// If `wakeReferenceTime` is provided and `timestamp` predates that wake,
    /// wall-clock elapsed time across system sleep is ignored so the position
    /// never jumps across sleep.
    ///
    /// Some players report "playing" with no rate or a rate of 0 (browsers
    /// especially, and others for a moment after a track starts). The
    /// elapsed time is only as of `timestamp`, which can be the track's
    /// start or the last seek, a minute or more ago. Not moving it on then
    /// held the lyrics at that old spot (the intro dots while the song was
    /// sung), so a playing session without a usable rate counts as 1x.
    public func elapsed(atReferenceTime referenceTime: Double, wakeReferenceTime: Double? = nil) -> Double? {
        guard let elapsed, elapsed.isFinite else { return nil }
        var value = elapsed
        let speed = rate.isFinite && rate > 0 ? rate : 1
        if isPlaying, let timestamp, timestamp.isFinite, referenceTime.isFinite {
            let effectiveTimestamp: Double
            if let wakeReferenceTime, wakeReferenceTime.isFinite, timestamp < wakeReferenceTime {
                effectiveTimestamp = wakeReferenceTime
            } else {
                effectiveTimestamp = timestamp
            }
            value += max(referenceTime - effectiveTimestamp, 0) * speed
        }
        if let duration, duration.isFinite, duration > 0 { value = min(value, duration) }
        return max(value, 0)
    }

    /// Elapsed seconds at monotonic `uptime`, advancing from an anchor sampled
    /// once at `(arrivalUptime, arrivalReferenceTime)` so subsequent NTP steps
    /// or sleep pauses cannot skew playback extrapolation.
    public func elapsed(
        atUptime uptime: TimeInterval, anchoredAt arrivalUptime: TimeInterval,
        arrivalReferenceTime: Double, wakeReferenceTime: Double? = nil
    ) -> Double? {
        guard let atArrival = elapsed(atReferenceTime: arrivalReferenceTime, wakeReferenceTime: wakeReferenceTime)
        else {
            return nil
        }
        var value = atArrival
        let speed = rate.isFinite && rate > 0 ? rate : 1
        if isPlaying, uptime.isFinite, arrivalUptime.isFinite, uptime > arrivalUptime {
            value += (uptime - arrivalUptime) * speed
        }
        if let duration, duration.isFinite, duration > 0 { value = min(value, duration) }
        return max(value, 0)
    }

    /// As a Now Playing candidate (the system session's kind, which the
    /// arbiter trusts when it says it's playing).
    public func info(
        sourceName: String, sourceBundleID: String?, uptime: TimeInterval,
        referenceTime: Double
    ) -> NowPlayingInfo {
        let speed = rate.isFinite && rate > 0 ? rate : 1
        return NowPlayingInfo(
            title: title, artist: artist, album: album, sourceName: sourceName,
            sourceBundleID: sourceBundleID, kind: .system,
            playback: isPlaying ? .playing : .paused, duration: duration,
            elapsed: elapsed(atReferenceTime: referenceTime), sampledAt: uptime, rate: speed)
    }

    /// As a Now Playing candidate anchored to monotonic `uptime` at frame arrival.
    public func info(
        sourceName: String, sourceBundleID: String?, uptime: TimeInterval,
        anchoredAt arrivalUptime: TimeInterval, arrivalReferenceTime: Double,
        wakeReferenceTime: Double? = nil
    ) -> NowPlayingInfo {
        let speed = rate.isFinite && rate > 0 ? rate : 1
        return NowPlayingInfo(
            title: title, artist: artist, album: album, sourceName: sourceName,
            sourceBundleID: sourceBundleID, kind: .system,
            playback: isPlaying ? .playing : .paused, duration: duration,
            elapsed: elapsed(
                atUptime: uptime, anchoredAt: arrivalUptime,
                arrivalReferenceTime: arrivalReferenceTime,
                wakeReferenceTime: wakeReferenceTime),
            sampledAt: uptime, rate: speed)
    }
}

/// Splits the reader's output into frames: a 4-byte big-endian length, then
/// that many bytes. A length that can't be right means the stream is
/// corrupt; what's buffered is dropped and the reader is restarted.
public struct NowPlayingBridgeFrames: Sendable {
    public static let maximumFrame = 16 * 1024 * 1024

    private var buffer = Data()
    public private(set) var isCorrupt = false

    public init() {}

    /// Appends `data` and returns the payloads of every frame now complete.
    public mutating func append(_ data: Data) -> [Data] {
        guard !isCorrupt else { return [] }
        buffer.append(data)
        var frames: [Data] = []
        var offset = 0
        let bytes = [UInt8](buffer)
        while bytes.count - offset >= 4 {
            let length =
                Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16
                | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length > 0, length <= Self.maximumFrame else {
                isCorrupt = true
                buffer = Data()
                return frames
            }
            guard bytes.count - offset - 4 >= length else { break }
            frames.append(Data(bytes[(offset + 4)..<(offset + 4 + length)]))
            offset += 4 + length
        }
        if offset > 0 { buffer = Data(bytes[offset...]) }
        return frames
    }
}

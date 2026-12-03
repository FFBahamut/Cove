import Foundation

// Hidden CSV diagnostic log for sync timing measurements (enabled only by COVE_SYNC_LOG).
public enum SyncEvent: String, Sendable, Equatable {
    case none = "none"
    case seek = "seek"
    case pause = "pause"
    case resume = "resume"
    case trackChange = "track change"
    case wake = "wake"
}

/// Formats and writes 20 Hz CSV rows when `COVE_SYNC_LOG=<path>` is set.
///
/// Designed so normal runs pay zero cost: `open(environment:)` returns `nil`
/// whenever the variable is unset or blank without opening any file. Never
/// accepts or writes personal metadata (no title, artist, album or lyric text).
public final class SyncLog: @unchecked Sendable {
    public static let envKey = "COVE_SYNC_LOG"
    public static let header = "time,position,rate,source,line_index,duration,event\n"

    private let handle: FileHandle
    private var closed = false

    private init(handle: FileHandle) {
        self.handle = handle
    }

    deinit {
        close()
    }

    /// Opens the CSV file for writing if `COVE_SYNC_LOG` is set and non-empty.
    /// Returns `nil` without creating or touching any file otherwise.
    public static func open(environment: [String: String] = ProcessInfo.processInfo.environment) -> SyncLog? {
        guard let rawPath = environment[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawPath.isEmpty
        else {
            return nil
        }
        let url = URL(fileURLWithPath: rawPath)
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if manager.fileExists(atPath: url.path) {
                try Data().write(to: url, options: .atomic)
            } else {
                guard manager.createFile(atPath: url.path, contents: nil) else { return nil }
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
            if let headerData = header.data(using: .utf8) {
                try handle.write(contentsOf: headerData)
            }
            return SyncLog(handle: handle)
        } catch {
            return nil
        }
    }

    /// Formats a single anonymized CSV line (numbers, source kind and event only).
    public static func formatLine(
        time: Double, position: Double, rate: Double,
        source: NowPlayingSourceKind, lineIndex: Int?,
        duration: Double?, event: SyncEvent
    ) -> String {
        let safeTime = time.isFinite ? time : 0
        let safePosition = position.isFinite ? max(position, 0) : 0
        let safeRate = rate.isFinite && rate >= 0 ? rate : 1
        let safeLine = lineIndex ?? -1
        let durationField: String
        if let duration, duration.isFinite, duration > 0 {
            durationField = String(format: "%.3f", duration)
        } else {
            durationField = ""
        }
        return String(
            format: "%.6f,%.4f,%.3f,%@,%d,%@,%@\n",
            safeTime, safePosition, safeRate, source.rawValue, safeLine, durationField, event.rawValue
        )
    }

    /// Writes one CSV line to the open file. No-op after `close()`.
    public func write(
        time: Double, position: Double, rate: Double,
        source: NowPlayingSourceKind, lineIndex: Int?,
        duration: Double?, event: SyncEvent
    ) {
        guard !closed else { return }
        let row = Self.formatLine(
            time: time, position: position, rate: rate,
            source: source, lineIndex: lineIndex,
            duration: duration, event: event)
        if let data = row.data(using: .utf8) {
            try? handle.write(contentsOf: data)
        }
    }

    /// Flushes and closes the underlying file descriptor.
    public func close() {
        guard !closed else { return }
        closed = true
        try? handle.synchronize()
        try? handle.close()
    }
}

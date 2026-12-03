import AppKit
import CoveCore
import CryptoKit

/// "Check for Updates": reads a small JSON feed (written by
/// `Tools/release.sh`, hosted anywhere over https), and if there's a newer
/// version downloads the zip, checks its SHA-256 against the feed, and shows
/// it in Finder. It doesn't replace the running app itself: swap
/// `Cove.app` and reopen it (macOS checks the signature / notarization on
/// first launch as usual).
///
/// The feed URL comes from `CoveUpdateFeedURL` in Info.plist (set by
/// `COVE_UPDATE_FEED_URL=... ./build_app.sh`). Without one, Cove makes no
/// network requests at all.
@MainActor
final class UpdateChecker {
    private static let lastCheckKey = "Cove.lastUpdateCheck"

    private(set) var isChecking = false

    static var feedURL: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "CoveUpdateFeedURL") as? String,
            let url = URL(string: text.trimmingCharacters(in: .whitespaces)), url.scheme == "https"
        else { return nil }
        return url
    }

    static var isConfigured: Bool { feedURL != nil }

    static var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Daily background check (silent unless there's an update).
    func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
        guard Self.isConfigured, UpdateFeed.isCheckDue(lastCheck: last, now: Date()) else { return }
        check(interactive: false)
    }

    /// `interactive`: from the menu, so "you're up to date" and errors are
    /// shown too.
    func check(interactive: Bool) {
        guard !isChecking else { return }
        guard let url = Self.feedURL else {
            if interactive {
                Self.alert(
                    "Update checks are off",
                    "This build has no update feed. Build with COVE_UPDATE_FEED_URL=https://… ./build_app.sh to turn them on."
                )
            }
            return
        }
        isChecking = true
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Cove/\(Self.installedVersion)", forHTTPHeaderField: "User-Agent")
        let task = URLSession.shared.dataTask(with: request) { @Sendable [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let feed = data.flatMap(UpdateFeed.init(json:))
            let message = error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.finishCheck(feed: feed, status: status, error: message, interactive: interactive)
            }
        }
        task.resume()
    }

    private func finishCheck(feed: UpdateFeed?, status: Int, error: String?, interactive: Bool) {
        isChecking = false
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        guard let feed else {
            if interactive {
                let reason =
                    error
                    ?? (status == 200 ? "The feed isn't valid JSON (version, https url, sha256)." : "HTTP \(status)")
                Self.alert("Couldn't check for updates", reason)
            }
            return
        }
        guard feed.isNewer(than: Self.installedVersion) else {
            if interactive { Self.alert("Cove is up to date", "You have version \(Self.installedVersion).") }
            return
        }
        offer(feed)
    }

    private func offer(_ feed: UpdateFeed) {
        let alert = NSAlert()
        alert.messageText = "Cove \(feed.version) is available"
        alert.informativeText =
            (feed.notes.isEmpty ? "" : feed.notes + "\n\n")
            + "You have \(Self.installedVersion). The download is checked against the release's SHA-256 before it's shown in Finder."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        download(feed)
    }

    private func download(_ feed: UpdateFeed) {
        isChecking = true
        let task = URLSession.shared.downloadTask(with: feed.downloadURL) { @Sendable [weak self] location, _, error in
            // The temporary file is deleted when this handler returns: hash
            // and move it here.
            var result: Result<URL, UpdateError> = .failure(.message(error?.localizedDescription ?? "Download failed."))
            if let location {
                result = Self.verifyAndKeep(location, feed: feed)
            }
            let outcome = result
            Task { @MainActor [weak self] in
                self?.isChecking = false
                switch outcome {
                case .success(let url):
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    Self.alert(
                        "Downloaded Cove \(feed.version)",
                        "Quit Cove, replace Cove.app with the new one, then open it.")
                case .failure(.message(let text)):
                    Self.alert("Update not installed", text)
                }
            }
        }
        task.resume()
    }

    enum UpdateError: Error {
        case message(String)
    }

    /// Runs on URLSession's queue: no actor state touched.
    nonisolated private static func verifyAndKeep(_ location: URL, feed: UpdateFeed) -> Result<URL, UpdateError> {
        guard let handle = try? FileHandle(forReadingFrom: location) else {
            return .failure(.message("Couldn't read the download."))
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 1 << 20)) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == feed.sha256 else {
            return .failure(.message("The download didn't match the release checksum, so it was thrown away."))
        }
        let downloads =
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let name =
            feed.downloadURL.lastPathComponent.isEmpty ? "Cove-\(feed.version).zip" : feed.downloadURL.lastPathComponent
        let target = downloads.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.moveItem(at: location, to: target)
        } catch {
            return .failure(.message("Couldn't save to Downloads: \(error.localizedDescription)"))
        }
        return .success(target)
    }

    private static func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }
}

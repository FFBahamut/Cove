import AppKit
import CoveCore
import CoveKit
import CoveModShelfCore
import QuickLookThumbnailing

/// Asynchronous file previews via QuickLookThumbnailing, with an immediate
/// Finder-icon placeholder. Reads files in place - nothing is copied or
/// written to disk (QuickLook's own cache is managed by the system).
@MainActor
final class ThumbnailProvider {
    func placeholder(for item: ShelfItem) -> NSImage {
        switch item.payload {
        case .file(let url):
            return NSWorkspace.shared.icon(forFile: url.path)
        case .link:
            return Self.symbol("link")
        case .text:
            return Self.symbol("text.alignleft")
        }
    }

    /// Requests a QuickLook thumbnail for file items; `completion` runs on the
    /// main actor (only if a thumbnail was produced).
    func requestThumbnail(
        for item: ShelfItem,
        size: CGSize,
        scale: CGFloat,
        completion: @escaping @MainActor @Sendable (NSImage) -> Void
    ) {
        guard let url = item.fileURL else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: [.icon, .lowQualityThumbnail, .thumbnail]
        )
        // Explicitly @Sendable: QuickLook invokes this on a background queue.
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable representation, _ in
            guard let cgImage = representation?.cgImage else { return }
            // CGImage is immutable and thread-safe; boxing it to hop actors is sound.
            let image = UncheckedSendable(cgImage)
            Task { @MainActor in
                completion(NSImage(cgImage: image.value, size: size))
            }
        }
    }

    private static func symbol(_ name: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        return image ?? NSImage(size: NSSize(width: 22, height: 22))
    }
}

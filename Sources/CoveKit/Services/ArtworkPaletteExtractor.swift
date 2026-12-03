import AppKit
import CoveCore

/// Downsamples album artwork to `ArtworkPalette.sampleSide`^2 sRGB pixels and
/// hands them to the pure `ArtworkPalette` extractor. ~0.1 ms, run once per
/// new artwork (track change), never per frame.
enum ArtworkPaletteExtractor {
    static func palette(from image: NSImage) -> VisualizerPalette? {
        var proposed = CGRect(origin: .zero, size: image.size)
        guard image.size.width > 0, image.size.height > 0,
            let cgImage = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let side = ArtworkPalette.sampleSide
        let bytesPerRow = side * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * side)
        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        return ArtworkPalette.extract(rgba: pixels, width: side, height: side, premultiplied: true)
    }
}

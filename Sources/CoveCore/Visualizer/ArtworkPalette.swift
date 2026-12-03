import Foundation

// Colours from album artwork: HSB maths and the vivid palette used for lyrics and the Album Art theme.
extension RGBAColor {
    /// Hue (`[0, 1)`), saturation and brightness of the colour (HSB/HSV).
    public var hsb: (hue: Double, saturation: Double, brightness: Double) {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC
        let saturation = maxC > 0 ? delta / maxC : 0
        guard delta > 1e-9 else { return (0, saturation, maxC) }
        var hue: Double
        if maxC == red {
            hue = (green - blue) / delta
        } else if maxC == green {
            hue = 2 + (blue - red) / delta
        } else {
            hue = 4 + (red - green) / delta
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        if hue >= 1 { hue -= 1 }
        return (hue, saturation, maxC)
    }

    /// Builds a colour from hue (wrapped into `[0, 1)`), saturation and
    /// brightness (clamped). Non-finite inputs become 0.
    public init(hue: Double, saturation: Double, brightness: Double, alpha: Double = 1) {
        let h = hue.isFinite ? hue - hue.rounded(.down) : 0
        let s = RGBAColor.clamp(saturation)
        let v = RGBAColor.clamp(brightness)
        let sector = h * 6
        let i = min(Int(sector), 5)
        let f = sector - Double(i)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))
        switch i {
        case 0: self.init(v, t, p, alpha)
        case 1: self.init(q, v, p, alpha)
        case 2: self.init(p, v, t, alpha)
        case 3: self.init(p, q, v, alpha)
        case 4: self.init(t, p, v, alpha)
        default: self.init(v, p, q, alpha)
        }
    }
}

/// Derives a visualizer palette from album artwork pixels.
///
/// A weighted hue histogram (12 bins of 30°) favours vivid, bright pixels;
/// the dominant hue becomes the bass/centre colour and up to two clearly
/// different hues follow. Colours are lifted in saturation and brightness so
/// they read well on the pill's pure black. Near-greyscale covers produce a
/// softly tinted silver palette. Pure maths on an RGBA8 buffer: the AppKit
/// layer only downsamples the image (~ 24 x 24) into the buffer.
public enum ArtworkPalette {
    /// Side length the app downsamples artwork to before extraction.
    public static let sampleSide = 24
    /// Larger buffers are strided so extraction stays O(64 x 64).
    static let maximumSamplesPerAxis = 64
    static let hueBins = 12

    /// - Parameters:
    ///   - rgba: 8-bit RGBA pixels, rows `bytesPerRow` apart.
    ///   - premultiplied: whether colour channels are premultiplied by alpha.
    /// - Returns: nil for invalid dimensions, a too-small buffer or a fully
    ///   transparent image.
    public static func extract(
        rgba: UnsafeBufferPointer<UInt8>, width: Int, height: Int,
        bytesPerRow: Int, premultiplied: Bool = true
    ) -> VisualizerPalette? {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
        let (required, overflow) = bytesPerRow.multipliedReportingOverflow(by: height - 1)
        guard !overflow, rgba.count >= required + width * 4 else { return nil }

        let stepX = max(width / maximumSamplesPerAxis, 1)
        let stepY = max(height / maximumSamplesPerAxis, 1)

        var binWeight = [Double](repeating: 0, count: hueBins)
        var binRed = [Double](repeating: 0, count: hueBins)
        var binGreen = [Double](repeating: 0, count: hueBins)
        var binBlue = [Double](repeating: 0, count: hueBins)
        var samples = 0
        var neutralRed = 0.0
        var neutralGreen = 0.0
        var neutralBlue = 0.0

        var y = 0
        while y < height {
            var x = 0
            let row = y * bytesPerRow
            while x < width {
                let offset = row + x * 4
                let alpha = Double(rgba[offset + 3]) / 255
                x += stepX
                guard alpha >= 0.5 else { continue }
                let scale = premultiplied ? 1 / alpha : 1
                let color = RGBAColor(
                    Double(rgba[offset]) / 255 * scale,
                    Double(rgba[offset + 1]) / 255 * scale,
                    Double(rgba[offset + 2]) / 255 * scale)
                samples += 1
                neutralRed += color.red
                neutralGreen += color.green
                neutralBlue += color.blue
                let (hue, saturation, brightness) = color.hsb
                guard brightness >= 0.12, saturation >= 0.18 else { continue }
                let weight = saturation * saturation * brightness
                let bin = min(Int(hue * Double(hueBins)), hueBins - 1)
                binWeight[bin] += weight
                binRed[bin] += color.red * weight
                binGreen[bin] += color.green * weight
                binBlue[bin] += color.blue * weight
            }
            y += stepY
        }
        guard samples > 0 else { return nil }

        let totalVivid = binWeight.reduce(0, +)
        if totalVivid < 0.02 * Double(samples) {
            // Greyscale artwork: silver, tinted by the average colour.
            let average = RGBAColor(
                neutralRed / Double(samples), neutralGreen / Double(samples), neutralBlue / Double(samples))
            let tint = average.hsb
            let saturation = min(tint.saturation, 0.18)
            return VisualizerPalette(stops: [
                RGBAColor(hue: tint.hue, saturation: saturation * 0.5, brightness: 1.0, alpha: 0.95),
                RGBAColor(hue: tint.hue, saturation: saturation, brightness: 0.86, alpha: 0.9),
                RGBAColor(hue: tint.hue, saturation: min(saturation * 1.5, 0.3), brightness: 0.68, alpha: 0.85),
            ])
        }

        // Dominant bins, at least 60° apart and >= 12 % of the strongest.
        let ranked = (0..<hueBins).filter { binWeight[$0] > 0 }.sorted {
            binWeight[$0] != binWeight[$1] ? binWeight[$0] > binWeight[$1] : $0 < $1
        }
        var chosen: [Int] = []
        for bin in ranked {
            guard chosen.count < 3 else { break }
            if let first = chosen.first, binWeight[bin] < binWeight[first] * 0.12 { break }
            let farEnough = chosen.allSatisfy { other in
                let distance = abs(bin - other)
                return min(distance, hueBins - distance) >= 2
            }
            if farEnough { chosen.append(bin) }
        }

        var colors = chosen.map { bin -> RGBAColor in
            let w = binWeight[bin]
            return vivid(RGBAColor(binRed[bin] / w, binGreen[bin] / w, binBlue[bin] / w))
        }
        // Fewer than three distinct hues: add analogous companions.
        if colors.count == 1 {
            let base = colors[0].hsb
            colors.append(RGBAColor(hue: base.hue + 0.07, saturation: base.saturation * 0.85, brightness: 1))
            colors.append(RGBAColor(hue: base.hue - 0.06, saturation: max(base.saturation * 0.6, 0.35), brightness: 1))
        } else if colors.count == 2 {
            let base = colors[0].hsb
            colors.append(RGBAColor(hue: base.hue, saturation: base.saturation * 0.45, brightness: 1))
        }
        return VisualizerPalette(stops: colors)
    }

    /// Convenience for tests and `[UInt8]` sources (tightly packed rows).
    public static func extract(rgba: [UInt8], width: Int, height: Int, premultiplied: Bool = true) -> VisualizerPalette?
    {
        rgba.withUnsafeBufferPointer {
            extract(rgba: $0, width: width, height: height, bytesPerRow: width * 4, premultiplied: premultiplied)
        }
    }

    /// Lifts a colour so it reads on black: saturation >= 0.5, brightness >= 0.85.
    static func vivid(_ color: RGBAColor) -> RGBAColor {
        let (hue, saturation, brightness) = color.hsb
        return RGBAColor(hue: hue, saturation: min(max(saturation, 0.5), 1), brightness: min(max(brightness, 0.85), 1))
    }
}

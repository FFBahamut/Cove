import AppKit

/// Menu-bar glyph matching the app icon: a notch with a symmetric spectrum
/// beneath it. Drawn as a vector template image (adapts to light/dark menu
/// bars, highlight state and any scale) - no image assets required.
enum StatusIcon {
    @MainActor
    static func make() -> NSImage {
        let size = NSSize(width: 20, height: 16)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.black.setFill()

            // Notch: flat top, rounded bottom corners, concave top fillets.
            let notchWidth: CGFloat = 10
            let notchHeight: CGFloat = 3.6
            let notchX = (rect.width - notchWidth) / 2
            let notch = NSBezierPath()
            let flare: CGFloat = 1.2
            notch.move(to: NSPoint(x: notchX - flare, y: 0))
            notch.line(to: NSPoint(x: notchX + notchWidth + flare, y: 0))
            notch.curve(
                to: NSPoint(x: notchX + notchWidth, y: flare),
                controlPoint1: NSPoint(x: notchX + notchWidth + flare * 0.4, y: 0),
                controlPoint2: NSPoint(x: notchX + notchWidth, y: flare * 0.4))
            notch.line(to: NSPoint(x: notchX + notchWidth, y: notchHeight - 1.6))
            notch.curve(
                to: NSPoint(x: notchX + notchWidth - 1.6, y: notchHeight),
                controlPoint1: NSPoint(x: notchX + notchWidth, y: notchHeight - 0.7),
                controlPoint2: NSPoint(x: notchX + notchWidth - 0.7, y: notchHeight))
            notch.line(to: NSPoint(x: notchX + 1.6, y: notchHeight))
            notch.curve(
                to: NSPoint(x: notchX, y: notchHeight - 1.6),
                controlPoint1: NSPoint(x: notchX + 0.7, y: notchHeight),
                controlPoint2: NSPoint(x: notchX, y: notchHeight - 0.7))
            notch.line(to: NSPoint(x: notchX, y: flare))
            notch.curve(
                to: NSPoint(x: notchX - flare, y: 0),
                controlPoint1: NSPoint(x: notchX, y: flare * 0.4),
                controlPoint2: NSPoint(x: notchX - flare * 0.4, y: 0))
            notch.close()
            notch.fill()

            // Spectrum: 7 bars, bass (tallest) in the centre.
            let heights: [CGFloat] = [2.6, 5.0, 7.4, 9.0, 7.4, 5.0, 2.6]
            let barWidth: CGFloat = 1.6
            let gap: CGFloat = 1.05
            let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
            let midY: CGFloat = 10.4
            var x = (rect.width - total) / 2
            for height in heights {
                let bar = NSRect(x: x, y: midY - height / 2, width: barWidth, height: height)
                NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
                x += barWidth + gap
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Cove"
        return image
    }
}

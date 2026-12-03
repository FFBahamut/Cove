import CoveCore
import SwiftUI

/// Red dashed bounding box of the detected (or virtual) notch.
struct NotchOutlineView: View {
    let rect: CGRect

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                Rectangle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Color.red)
                    .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                    .offset(x: rect.minX, y: rect.minY)
            }
    }
}

/// Live state / FPS / Cove's own CPU & RAM readout below the content.
struct DebugLabelView: View {
    let model: NotchViewModel
    let meter: FrameRateMeter

    var body: some View {
        Text(model.debugText)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                ZStack {
                    GlassCardBackground(cornerRadius: 8)
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.red.opacity(0.35))
                }
            )
            .fixedSize()
            .allowsHitTesting(false)
    }
}

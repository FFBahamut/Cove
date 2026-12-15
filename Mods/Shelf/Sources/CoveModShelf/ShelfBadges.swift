import CoveCore
import CoveKit
import SwiftUI

/// Tray button on the right of the open island's top bar.
struct ShelfToggleButton: View {
    let count: Int
    let isOpen: Bool
    var accent: Color = NotchStyle.cyan
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isOpen ? "tray.full.fill" : "tray.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(count)))
                }
            }
            .foregroundStyle(isOpen ? accent : .white.opacity(0.85))
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(GlassCapsule(highlighted: isOpen, tint: isOpen ? accent : .white))
            .contentShape(Capsule())
            .animation(NotchStyle.content, value: isOpen)
            .animation(NotchStyle.content, value: count)
        }
        .buttonStyle(PressableButtonStyle())
        .help(isOpen ? "Hide shelf" : "Show shelf")
        .accessibilityLabel(isOpen ? "Hide shelf" : "Show shelf")
        .accessibilityValue(count > 0 ? (count == 1 ? "1 item" : "\(count) items") : "")
    }
}

struct ShelfCountBadge: View {
    let count: Int
    var accent: Color = NotchStyle.cyan

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "tray.fill")
                .font(.system(size: 9, weight: .bold))
            Text("\(count)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(count)))
        }
        .foregroundStyle(accent)
        .shadow(color: accent.opacity(0.6), radius: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count == 1 ? "1 item on shelf" : "\(count) items on shelf")
    }
}

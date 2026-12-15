import AppKit
import CoveCore
import CoveKit
import CoveModShelfCore
import SwiftUI

/// Frosted drop tray suspended below the pill (State 4).
struct ShelfTrayView: View {
    let shelf: ShelfController
    let size: CGSize

    var body: some View {
        let targeted = shelf.isDropTargeted
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        ZStack {
            // `.ultraThinMaterial` frosted glass (spec) over a behind-window
            // blur that stays active in the never-key panel.
            VisualEffectBlur(material: .hudWindow)
                .clipShape(shape)
            shape.fill(.ultraThinMaterial)
            shape.fill(
                LinearGradient(
                    colors: [Color.black.opacity(0.18), Color.black.opacity(0.34)],
                    startPoint: .top, endPoint: .bottom)
            )
            if targeted {
                shape.fill(
                    RadialGradient(
                        colors: [NotchStyle.cyan.opacity(0.22), .clear],
                        center: .center, startRadius: 0, endRadius: size.width / 2)
                )
                .transition(.opacity)
            }
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(0.30), Color.white.opacity(0.06), Color.white.opacity(0.14)],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75
            )
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5], dashPhase: targeted ? 11 : 0))
                .foregroundStyle(targeted ? NotchStyle.cyan : Color.white.opacity(0.40))
                .padding(8)
                .shadow(color: targeted ? NotchStyle.cyan.opacity(0.7) : .clear, radius: 4)

            if shelf.items.isEmpty {
                EmptyShelfView(targeted: targeted)
            } else {
                HStack(spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(shelf.items) { item in
                                ShelfItemView(item: item, shelf: shelf)
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    VStack(spacing: 6) {
                        DragAllHandle(items: shelf.items, images: shelf.thumbnails)
                            .frame(width: 76, height: 26)
                        if shelf.canAirDrop(shelf.items) {
                            sideButton(
                                "AirDrop", symbol: "dot.radiowaves.left.and.right",
                                help: "Send everything on the shelf with AirDrop"
                            ) {
                                shelf.airDrop(shelf.items)
                            }
                        }
                        sideButton(
                            "Clear", symbol: "trash",
                            help: shelf.hasPinnedItems
                                ? "Remove everything except pinned items (files on disk are untouched)"
                                : "Remove all staged items (files on disk are untouched)"
                        ) {
                            shelf.clearUnpinned()
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .scaleEffect(targeted ? 1.015 : 1)
        .animation(.spring(duration: 0.3, bounce: 0.3), value: targeted)
        .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 8)
    }

    private func sideButton(
        _ title: String, symbol: String, help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 76, height: 24)
                .background(GlassCapsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(help)
    }
}

struct EmptyShelfView: View {
    let targeted: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: targeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(targeted ? NotchStyle.cyan : Color.white.opacity(0.8))
            Text(targeted ? "Release to stage" : "Drop files, images or links here")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
            Text("Kept as references — nothing is copied")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
        }
    }
}

struct ShelfItemView: View {
    let item: ShelfItem
    let shelf: ShelfController

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: shelf.image(for: item))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44)
                    .padding(4)
                    .accessibilityHidden(true)
                Button {
                    shelf.remove(item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Remove from shelf")
                .accessibilityLabel("Remove from shelf")
                .offset(x: 4, y: -4)
            }
            .overlay(alignment: .topLeading) {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(Circle().fill(NotchStyle.cyan.opacity(0.85)))
                        .offset(x: -2, y: -2)
                        .accessibilityLabel("Pinned")
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.25, bounce: 0.3), value: item.isPinned)
            Text(item.displayName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 64)
        }
        .frame(width: 68)
        .contentShape(Rectangle())
        .onDrag {
            shelf.itemProvider(for: item)
        }
        .onTapGesture(count: 2) { shelf.open(item) }
        .contextMenu { menu }
        .help(helpText)
    }

    @ViewBuilder
    private var menu: some View {
        Button(item.isPinned ? "Unpin" : "Pin (keep after Clear and relaunch)") { shelf.togglePin(item.id) }
        Divider()
        Button("Open") { shelf.open(item) }
        if item.fileURL != nil {
            Button("Show in Finder") { shelf.revealInFinder(item) }
            Button("Copy Path") { shelf.copyPath(item) }
        }
        Button("Copy") { shelf.copy(item) }
        if shelf.canAirDrop([item]) {
            Button("AirDrop…") { shelf.airDrop([item]) }
        }
        Divider()
        Button("Remove from Shelf", role: .destructive) { shelf.remove(item.id) }
    }

    private var helpText: String {
        switch item.payload {
        case .file(let url): return url.path
        case .link(let url): return url.absoluteString
        case .text(let text): return String(text.prefix(200))
        }
    }
}

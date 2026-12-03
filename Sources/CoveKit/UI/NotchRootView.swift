import CoveCore
import SwiftUI

/// Shared visual constants. Computed (not stored) statics: no global state,
/// so nothing here needs to be `Sendable` under Swift 6.
public enum NotchStyle {
    /// Spec cyan for the spectrum.
    public static var cyan: Color { Color(red: 0.0, green: 0.898, blue: 1.0) }
    public static var cyanDeep: Color { Color(red: 0.0, green: 0.55, blue: 0.85) }
    public static var mint: Color { Color(red: 0.35, green: 1.0, blue: 0.78) }
    public static var violet: Color { Color(red: 0.62, green: 0.52, blue: 1.0) }
    public static var pink: Color { Color(red: 1.0, green: 0.42, blue: 0.78) }

    /// Expanding: lively but controlled overshoot (like the Dynamic Island).
    public static var expand: Animation { .spring(duration: 0.5, bounce: 0.26) }
    /// Collapsing: quicker, nearly critically damped (no wobble when shrinking).
    public static var collapse: Animation { .spring(duration: 0.36, bounce: 0.06) }
    /// Default morph (used where direction is unknown).
    public static var morph: Animation { expand }
    /// Content fades / chip changes.
    public static var content: Animation { .smooth(duration: 0.28) }
    /// Ring value changes.
    public static var gauge: Animation { .spring(duration: 0.7, bounce: 0.12) }
    /// Process card in/out.
    public static var card: Animation { .spring(duration: 0.34, bounce: 0.18) }

    /// Name of the panel-wide coordinate space (top-left origin, equals the
    /// panel's content view), used to report hit-test frames.
    public static let panelSpace = "Cove.panel"
}

/// Reports a mod card's frame (panel-local) up to the root view.
struct CardFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() { value = next }
    }
}

/// Reports the Now Playing row and the visualizer (panel-local, merged into
/// one rect): the area where two-finger swipes skip tracks.
struct MediaFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        guard let next = nextValue() else { return }
        value = value.map { $0.union(next) } ?? next
    }
}

/// Root of the overlay panel. The content hangs off the island's anchor
/// (`IslandPlacement`): pinned to the panel's top-centre by default, to a
/// corner or the bottom when the island has been moved, with a mod's tray
/// and card on the side facing away from the screen edge. The panel
/// itself never resizes, which keeps the spring animations jank-free; its
/// frame (`NotchMetrics.panelFrame`) uses the same margins as the padding
/// here, so hit-testing and drawing agree.
struct NotchRootView: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter

    var body: some View {
        let metrics = model.metrics
        let pill = metrics.pillSize(for: model.state)
        let context = model.modContext
        let card =
            model.state.isExpanded
            ? model.mods.lazy.compactMap { mod in mod.card(context).map { ModSlot(id: mod.info.id, view: $0) } }.first
            : nil
        let placement = metrics.effectivePlacement
        let upward = metrics.opensUpward
        let margin = NotchMetrics.panelHorizontalMargin
        let leadingPad: CGFloat = placement.horizontal == .left ? margin : 0
        let trailingPad: CGFloat = placement.horizontal == .right ? margin : 0
        let edge = Self.alignment(for: placement)

        ZStack(alignment: edge) {
            VStack(alignment: edge.horizontal, spacing: NotchMetrics.trayGap) {
                // Opening upwards, the pill stays at the bottom (the anchor)
                // and the tray stacks above it.
                if upward {
                    if model.showsDebugOverlay {
                        DebugLabelView(model: model, meter: meter)
                    }
                    tray(metrics: metrics, upward: true)
                }

                PillView(model: model, spectrum: spectrum, meter: meter)

                if !upward {
                    tray(metrics: metrics, upward: false)
                    if model.showsDebugOverlay {
                        DebugLabelView(model: model, meter: meter)
                    }
                }
            }
            .padding(
                EdgeInsets(
                    top: upward ? 0 : metrics.panelInset, leading: leadingPad,
                    bottom: upward ? metrics.panelInset : 0, trailing: trailingPad))

            // A mod's card next to the pill (below it, or above it when the
            // island opens upwards), on the trailing side where mod columns
            // sit. Drawn above the tray.
            if let card {
                let offset = metrics.panelInset + pill.height + 8
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    card.view
                        .id(card.id)
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: CardFrameKey.self,
                                    value: proxy.frame(in: .named(NotchStyle.panelSpace)))
                            }
                        )
                }
                .frame(width: pill.width - 16)
                .padding(
                    EdgeInsets(
                        top: upward ? 0 : offset, leading: leadingPad > 0 ? leadingPad + 8 : 0,
                        bottom: upward ? offset : 0, trailing: trailingPad > 0 ? trailingPad + 8 : 0)
                )
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.86, anchor: upward ? .bottomTrailing : .topTrailing)
                            .combined(with: .opacity)
                            .combined(with: .offset(y: upward ? 6 : -6)),
                        removal: .scale(scale: 0.94, anchor: upward ? .bottomTrailing : .topTrailing)
                            .combined(with: .opacity)
                    )
                )
                .zIndex(2)
            }

            if model.showsDebugOverlay {
                NotchOutlineView(rect: model.debugNotchRect)
                    .allowsHitTesting(false)
            }
        }
        .animation(NotchStyle.card, value: card?.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge)
        .coordinateSpace(.named(NotchStyle.panelSpace))
        .onPreferenceChange(MediaFrameKey.self) { [model] frame in
            // The action may be declared `@Sendable` by newer SDKs; preference
            // callbacks are always delivered on the main thread.
            MainActor.assumeIsolated {
                model.mediaFrame = frame
            }
        }
        .onPreferenceChange(ArtworkFrameKey.self) { [model] frame in
            MainActor.assumeIsolated {
                model.artworkFrame = frame
                model.actions.layoutFramesChanged()
            }
        }
        .onPreferenceChange(HoverControlsFrameKey.self) { [model] frame in
            MainActor.assumeIsolated {
                model.hoverControlsFrame = frame
            }
        }
        .onPreferenceChange(CardFrameKey.self) { [model] frame in
            MainActor.assumeIsolated {
                model.cardFrame = frame
                model.actions.layoutFramesChanged()
            }
        }
        .environment(\.colorScheme, .dark)
        // Placement is physical (a right-anchored island grows leftwards in
        // every language), so leading / trailing must not mirror.
        .environment(\.layoutDirection, .leftToRight)
    }

    /// A mod's tray (the shelf's files), sliding out of the pill on the side
    /// away from the anchor.
    @ViewBuilder
    private func tray(metrics: NotchMetrics, upward: Bool) -> some View {
        let context = model.modContext
        if model.state == .activeShelf,
            let tray = model.mods.lazy.compactMap({ $0.tray(context) }).first
        {
            tray
                .frame(width: metrics.traySize.width, height: metrics.traySize.height)
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.9, anchor: upward ? .bottom : .top)
                            .combined(with: .opacity)
                            .animation(NotchStyle.expand.delay(0.05)),
                        removal: .scale(scale: 0.96, anchor: upward ? .bottom : .top)
                            .combined(with: .opacity)
                            .animation(.easeOut(duration: 0.14))
                    )
                )
        }
    }

    /// Panel corner / edge the content is pinned to.
    static func alignment(for placement: IslandPlacement) -> Alignment {
        let horizontal: HorizontalAlignment
        switch placement.horizontal {
        case .left: horizontal = .leading
        case .center: horizontal = .center
        case .right: horizontal = .trailing
        }
        return Alignment(horizontal: horizontal, vertical: placement.vertical == .top ? .top : .bottom)
    }
}

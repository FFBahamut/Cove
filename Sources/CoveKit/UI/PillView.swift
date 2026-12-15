import AppKit
import CoveCore
import SwiftUI

/// The island. Attached, Dormant is exactly the notch and Ambient adds
/// 32 pt per side; floating, it's a capsule that grows into the panel.
///
/// Attached, the top edge stays square so it blends into the bezel;
/// expanded, it turns into frosted glass (or, in the immersive layout, a
/// blurred copy of the album art). Open / close animations come from the
/// coordinator's transaction (different springs each way), hence no
/// `.animation` for the state here.
struct PillView: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = model.state
        let metrics = model.metrics
        let floating = metrics.style == .floating
        let showsBanner = model.banner != nil && !state.isExpanded
        let size = showsBanner ? metrics.bannerPillSize : metrics.pillSize(for: state)
        let radii = metrics.cornerRadii(for: state)
        let flare: CGFloat = floating || (state == .dormant && !showsBanner) ? 0 : (state.isExpanded ? 10 : 6)
        let shape = NotchPillShape(topRadius: radii.top, bottomRadius: radii.bottom, flare: flare)

        let island = ZStack(alignment: .top) {
            PillChrome(
                surface: surface(for: state, metrics: metrics),
                shape: shape,
                notchMergeStop: floating ? nil : min(max(metrics.notchSize.height / max(size.height, 1), 0), 1),
                // Floating, a soft shadow lifts the capsule off the windows
                // below; attached, only the open panel casts one.
                shadowOpacity: state.isExpanded ? 0.45 : (floating ? 0.3 : 0)
            )
            .frame(width: size.width + 2 * flare, height: size.height)

            if state.isExpanded, model.panelLayout == .immersive, let backdrop = model.artworkBackdrop {
                ImmersiveBackdrop(image: backdrop, trackKey: model.nowPlaying?.trackKey ?? "")
                    .frame(width: size.width, height: size.height)
                    .clipShape(NotchPillShape(topRadius: radii.top, bottomRadius: radii.bottom, flare: 0))
                    .transition(.opacity.animation(.easeOut(duration: 0.25)))
            }

            Group {
                if showsBanner, let banner = model.banner {
                    BannerContentView(
                        banner: banner, serial: model.bannerSerial, metrics: metrics,
                        accent: model.visualizerPalette.accent.color
                    )
                    .transition(.opacity.animation(.easeOut(duration: 0.18).delay(0.05)))
                } else {
                    content(for: state)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(NotchPillShape(topRadius: radii.top, bottomRadius: radii.bottom, flare: 0))
        }
        .frame(width: size.width + 2 * flare, height: size.height, alignment: .top)

        BeatPulseContainer(
            model: model,
            spectrum: spectrum,
            shape: shape,
            size: CGSize(width: size.width + 2 * flare, height: size.height),
            // Only the closed, playing capsule breathes: the open panel
            // has the big artwork for that, and the attached pill must stay
            // locked to the camera housing.
            isActive: floating && state == .ambientPulse && !showsBanner && model.isAudioActive
                && model.pulseStrength > 0 && !reduceMotion && model.renderRate > 0,
            content: island
        )
        // Attached on a display without a camera housing, Dormant draws
        // nothing at all. The floating island always shows, unless it has
        // been idle for longer than the user's "Hide when idle" delay.
        .opacity(isInvisible(state: state, showsBanner: showsBanner, metrics: metrics) ? 0 : 1)
        .scaleEffect(
            model.isIdleHidden && !state.isExpanded && !showsBanner ? 0.7 : 1,
            anchor: metrics.opensUpward ? .bottom : .top
        )
        .animation(.smooth(duration: 0.45), value: model.isIdleHidden)
        // Display changes (different notch size) morph smoothly too. Keyed
        // without the placement: moving the island must not animate the
        // pill inside a panel that has already jumped to the new spot.
        .animation(NotchStyle.morph, value: metrics.with(placement: .topCenter))
    }

    private func isInvisible(state: NotchState, showsBanner: Bool, metrics: NotchMetrics) -> Bool {
        if showsBanner || state.isExpanded { return false }
        if model.isIdleHidden { return true }
        return state == .dormant && metrics.style == .attached && !metrics.hasHardwareNotch
    }

    /// Attached to a hardware notch, the resting pill stays plain black
    /// whatever the theme, so it disappears into the camera housing.
    private func surface(for state: NotchState, metrics: NotchMetrics) -> IslandSurface {
        let background =
            metrics.style == .attached && metrics.hasHardwareNotch && !state.isExpanded
            ? IslandBackground.midnight
            : model.islandBackground
        return background.surface(expanded: state.isExpanded, artwork: model.artworkPalette)
    }

    @ViewBuilder
    private func content(for state: NotchState) -> some View {
        switch state {
        case .dormant:
            Color.clear
        case .ambientPulse:
            AmbientContentView(model: model, spectrum: spectrum, meter: meter)
                .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.06)))
        case .hoverTelemetry, .activeShelf:
            // Staged reveal: the glass grows first, then the content fades
            // and scales in; on collapse the content leaves instantly so it
            // never gets squashed by the shrinking shape. (A blur transition
            // here meant an offscreen Gaussian pass over the whole panel,
            // Metal layer included, on every frame of the open.)
            IslandPanelView(model: model, spectrum: spectrum, meter: meter)
                .transition(
                    .asymmetric(
                        insertion: AnyTransition.opacity
                            .combined(with: .scale(scale: 0.94, anchor: model.metrics.opensUpward ? .bottom : .top))
                            .animation(.smooth(duration: 0.34).delay(0.1)),
                        removal: .opacity.animation(.easeOut(duration: 0.1))
                    )
                )
        }
    }
}

/// Scales the closed capsule with the beat and lights a soft ring around
/// it. The island itself is built once outside the timeline, so each tick
/// only updates the two modifiers, not the views inside.
private struct BeatPulseContainer<Content: View>: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let shape: NotchPillShape
    let size: CGSize
    let isActive: Bool
    let content: Content

    var body: some View {
        if isActive {
            let rate = max(model.renderRate, 1)
            TimelineView(.animation(minimumInterval: 1 / rate)) { _ in
                let drive = BeatPulse.drive(beat: spectrum.beat, level: spectrum.level)
                let glow = BeatPulse.glow(drive: drive, strength: model.pulseStrength, motion: model.motionScale)
                content
                    .background(
                        // Glow: an inflated translucent fill, no shadow pass.
                        shape
                            .fill(model.visualizerPalette.accent.color.opacity(glow * 0.45))
                            .frame(width: size.width + 6, height: size.height + 6)
                            .frame(width: size.width, height: size.height)
                    )
                    .scaleEffect(
                        BeatPulse.scale(drive: drive, strength: model.pulseStrength, motion: model.motionScale))
            }
        } else {
            content
        }
    }
}

/// A blurred, darkened copy of the artwork behind the open panel. The
/// album colours come through without hurting legibility.
private struct ImmersiveBackdrop: View {
    let image: NSImage
    let trackKey: String

    var body: some View {
        ZStack {
            Image(nsImage: image)
                .resizable()
                .interpolation(.medium)
                .aspectRatio(contentMode: .fill)
                .scaleEffect(1.25)
                .id(trackKey)
                .transition(.opacity)
            Color.black.opacity(0.5)
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.35)],
                startPoint: .top, endPoint: .bottom)
        }
        .animation(.smooth(duration: 0.6), value: trackKey)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Ambient Pulse: the compact now-playing capsule (floating) or the wings
/// beside the notch (attached). What it shows is the "Playing capsule"
/// setting: album + visualizer, visualizer, lyrics, or album + lyrics.
struct AmbientContentView: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Plain State storage, not @State (see HoverHighlight in GlassViews).
    /// Title scrolling through the capsule right now (nil = normal content).
    var titleStorage = State<String?>(initialValue: nil)
    private var shownTitle: String? {
        get { titleStorage.wrappedValue }
        nonmutating set { titleStorage.wrappedValue = newValue }
    }
    var titleTaskStorage = State<Task<Void, Never>?>(initialValue: nil)
    private var titleTask: Task<Void, Never>? {
        get { titleTaskStorage.wrappedValue }
        nonmutating set { titleTaskStorage.wrappedValue = newValue }
    }

    var body: some View {
        Group {
            if model.metrics.style == .floating {
                if model.metrics.isVerticalCapsule {
                    uprightActivity
                } else {
                    compactActivity
                }
            } else {
                notchWings
            }
        }
        .onChange(of: model.nowPlaying?.title) { old, new in
            announce(title: new, previous: old)
        }
        .onDisappear { titleTask?.cancel() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.closedCapsuleLabel(nowPlaying: model.nowPlaying))
    }

    private var content: CapsuleContent { model.resolvedCapsuleContent }
    private var beatScale: Float { reduceMotion ? 0 : model.motionScale }

    /// A mod's badge (the shelf's file count) takes the visualizer's place
    /// while nothing plays.
    private var badge: AnyView? {
        guard !model.isAudioActive else { return nil }
        let context = model.modContext
        return model.mods.lazy.compactMap { $0.capsuleBadge(context) }.first
    }

    private var artwork: NSImage? { content.showsArtwork ? model.capsuleArtwork : nil }

    private func artworkView(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: 20, height: 20)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .id(ObjectIdentifier(image))
            .transition(.scale.combined(with: .opacity))
    }

    private func visualizer(vertical: Bool) -> some View {
        CompactVisualizerView(
            spectrum: spectrum, meter: meter, style: model.visualizerStyle,
            theme: model.visualizerPalette, frameRate: model.renderRate,
            beatScale: beatScale, vertical: vertical
        )
        .opacity(model.visualizerIntensity)
    }

    /// Floating capsule while music plays, like the iPhone's compact
    /// activity: artwork (or the playing app's icon) left, then the
    /// visualizer or the current lyric line. A new track's title scrolls
    /// through for a few seconds; a thin line along the bottom shows how far
    /// the track has played. With only staged files (no audio) a mod badge
    /// takes the visualizer's place.
    private var compactActivity: some View {
        let accent = model.visualizerPalette.accent.color
        let badge = badge
        return ZStack(alignment: .bottom) {
            HStack(spacing: 10) {
                if let image = artwork {
                    artworkView(image)
                }
                if let badge {
                    Spacer(minLength: 0)
                    badge
                        .transition(.scale.combined(with: .opacity))
                } else {
                    ZStack {
                        Group {
                            if content.showsLyrics, let lyrics = model.lyrics {
                                LyricLinesView(
                                    model: model, lyrics: lyrics, spectrum: spectrum,
                                    fontSize: LyricMeasure.capsuleFontSize, alignment: .center, compact: true)
                            } else {
                                visualizer(vertical: false)
                                    .padding(.vertical, 5)
                            }
                        }
                        .opacity(shownTitle == nil ? 1 : 0)
                        if let title = shownTitle {
                            MarqueeText(text: title)
                                .id(title)
                                .transition(.opacity.combined(with: .offset(y: 4)))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                }
            }
            // Artwork sits close to the round end; the bars stop short of
            // the other one.
            .padding(.leading, artwork == nil ? 12 : 6)
            .padding(.trailing, 12)
            .frame(maxHeight: .infinity)

            if model.showsCapsuleProgress, badge == nil, let info = model.nowPlaying {
                CapsuleProgressLine(info: info, accent: accent, vertical: false)
                    .frame(height: 2)
                    .padding(.horizontal, 15)
                    .padding(.bottom, 1.5)
            }
        }
        .animation(NotchStyle.content, value: badge == nil)
        .animation(NotchStyle.content, value: shownTitle)
        .animation(NotchStyle.content, value: content)
    }

    /// Standing against a side edge: artwork on top, the visualizer running
    /// downwards, the progress line along the edge facing the screen.
    /// (Lyrics don't fit upright; the setting falls back to the visualizer.)
    private var uprightActivity: some View {
        let accent = model.visualizerPalette.accent.color
        let innerEdge: Alignment = model.metrics.effectivePlacement.horizontal == .right ? .leading : .trailing
        let badge = badge
        return ZStack(alignment: innerEdge) {
            VStack(spacing: 10) {
                if let image = artwork {
                    artworkView(image)
                }
                if let badge {
                    Spacer(minLength: 0)
                    badge
                        .transition(.scale.combined(with: .opacity))
                    Spacer(minLength: 0)
                } else {
                    visualizer(vertical: true)
                        .padding(.horizontal, 5)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                }
            }
            .padding(.top, artwork == nil ? 12 : 6)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)

            if model.showsCapsuleProgress, badge == nil, let info = model.nowPlaying {
                CapsuleProgressLine(info: info, accent: accent, vertical: true)
                    .frame(width: 2)
                    .padding(.vertical, 15)
                    .padding(innerEdge == .leading ? .leading : .trailing, 1.5)
            }
        }
        .animation(NotchStyle.content, value: badge == nil)
        .animation(NotchStyle.content, value: content)
    }

    /// Scrolls the new title (and artist) through the lying-down capsule.
    /// Not for the first track seen, not upright (no room), not attached.
    private func announce(title new: String?, previous old: String?) {
        guard model.showsTrackTitle, model.metrics.style == .floating, !model.metrics.isVerticalCapsule,
            let new, !new.isEmpty, old != nil, new != old
        else { return }
        let artist = model.nowPlaying?.artist ?? ""
        let text = artist.isEmpty ? new : "\(new) — \(artist)"
        titleTask?.cancel()
        shownTitle = text
        let seconds = MarqueeText.displayDuration(for: text, available: model.metrics.activityLength - 48)
        titleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            shownTitle = nil
        }
    }

    /// Attached: the wings beside the hardware notch. Album modes put the
    /// artwork in the left wing; otherwise both carry mini equalizers.
    private var notchWings: some View {
        let wing = NotchMetrics.ambientExpansion
        let badge = badge
        return HStack(spacing: 0) {
            Group {
                if let image = artwork {
                    artworkView(image)
                } else {
                    MiniBarsView(
                        spectrum: spectrum, meter: meter, mirrored: true, theme: model.visualizerPalette,
                        frameRate: model.renderRate, beatScale: beatScale
                    )
                    .opacity(model.visualizerIntensity)
                }
            }
            .frame(width: wing)
            Spacer(minLength: 0)
            if let badge {
                badge
                    .frame(width: wing)
                    .transition(.scale.combined(with: .opacity))
            } else {
                MiniBarsView(
                    spectrum: spectrum, meter: artwork == nil ? nil : meter, mirrored: false,
                    theme: model.visualizerPalette, frameRate: model.renderRate, beatScale: beatScale
                )
                .opacity(model.visualizerIntensity)
                .frame(width: wing)
                .transition(.opacity)
            }
        }
        .frame(maxHeight: .infinity)
        .animation(NotchStyle.content, value: badge == nil)
        .animation(NotchStyle.content, value: content)
    }
}

/// One line of text that scrolls once from start to end when it's too long
/// for the space, with soft faded edges.
struct MarqueeText: View {
    let text: String

    static let fontSize: CGFloat = 11
    /// Points per second.
    static let speed: CGFloat = 32
    static let startPause: Double = 0.9

    static func textWidth(_ text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// How long to show `text`: long enough to read it, scroll included.
    static func displayDuration(for text: String, available: CGFloat) -> Double {
        let overflow = max(textWidth(text) - available, 0)
        return min(max(3.2, startPause + Double(overflow / speed) + 1.6), 12)
    }

    // Plain State storage, not @State (see HoverHighlight in GlassViews).
    var startStorage = State<Date>(initialValue: Date())
    private var start: Date { startStorage.wrappedValue }

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width
            let width = Self.textWidth(text)
            let label = Text(text)
                .font(.system(size: Self.fontSize, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .fixedSize()
            if width <= available {
                label.frame(width: available, height: proxy.size.height)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let elapsed = max(context.date.timeIntervalSince(start) - Self.startPause, 0)
                    let offset = min(CGFloat(elapsed) * Self.speed, width - available)
                    label
                        .offset(x: -offset)
                        .frame(width: available, height: proxy.size.height, alignment: .leading)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                            .init(color: .black, location: 0.94), .init(color: .clear, location: 1),
                        ],
                        startPoint: .leading, endPoint: .trailing)
                )
            }
        }
        .clipped()
        .accessibilityLabel(text)
    }
}

/// Thin line along the capsule's edge showing how far the track has
/// played. Hidden when the length is unknown (live streams, most tabs).
struct CapsuleProgressLine: View {
    let info: NowPlayingInfo
    let accent: Color
    let vertical: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let fraction = info.progress(at: ProcessInfo.processInfo.systemUptime)
            GeometryReader { proxy in
                if let fraction {
                    let f = CGFloat(min(max(fraction, 0), 1))
                    ZStack(alignment: vertical ? .top : .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(accent.opacity(0.9))
                            .frame(
                                width: vertical ? nil : max(proxy.size.width * f, 2),
                                height: vertical ? max(proxy.size.height * f, 2) : nil
                            )
                            .shadow(color: accent.opacity(0.6), radius: 2)
                    }
                    .animation(.linear(duration: 1), value: f)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// The closed island's short alert: icon, then a level bar (volume,
/// brightness) or a line of text. Lying down, upright, or split around the
/// hardware notch.
struct BannerContentView: View {
    let banner: IslandBanner
    let serial: Int
    let metrics: NotchMetrics
    let accent: Color

    var body: some View {
        Group {
            if metrics.style == .attached {
                attached
            } else if metrics.isVerticalCapsule {
                upright
            } else {
                lyingDown
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([banner.title, banner.subtitle].compactMap { $0 }.joined(separator: ", "))
    }

    private var icon: some View {
        Image(systemName: banner.symbolName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(accent)
            .shadow(color: accent.opacity(0.5), radius: 3)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 18)
    }

    private func levelBar(_ level: Float, vertical: Bool) -> some View {
        GeometryReader { proxy in
            let f = CGFloat(min(max(level, 0), 1))
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.75), accent],
                            startPoint: vertical ? .bottom : .leading, endPoint: vertical ? .top : .trailing)
                    )
                    .frame(
                        width: vertical ? nil : max(proxy.size.width * f, f > 0 ? 4 : 0),
                        height: vertical ? max(proxy.size.height * f, f > 0 ? 4 : 0) : nil)
            }
            .animation(.spring(duration: 0.22, bounce: 0.1), value: f)
        }
        .frame(width: vertical ? 4 : nil, height: vertical ? nil : 4)
    }

    private var text: some View {
        HStack(spacing: 5) {
            Text(banner.title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.middle)
            if let subtitle = banner.subtitle {
                Text(subtitle)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    private var percent: some View {
        Text(banner.title)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.8))
            .contentTransition(.numericText())
            .animation(.smooth(duration: 0.2), value: banner.title)
    }

    private var lyingDown: some View {
        HStack(spacing: 9) {
            icon
            if let level = banner.level {
                levelBar(level, vertical: false)
                percent.frame(width: 34, alignment: .trailing)
            } else {
                text
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
    }

    private var upright: some View {
        VStack(spacing: 9) {
            icon
            if let level = banner.level {
                levelBar(level, vertical: true)
                Text("\(IslandBanner.percent(level))")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
            } else {
                Text(banner.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: NotchMetrics.floatingBannerWidth - 56)
                    .rotationEffect(.degrees(90))
                    .frame(width: 30, height: NotchMetrics.floatingBannerWidth - 56)
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 10)
    }

    /// Icon in the left wing, bar or text in the right one.
    private var attached: some View {
        let wing = NotchMetrics.attachedBannerWing
        return HStack(spacing: 0) {
            icon
                .frame(width: wing - 12)
            Spacer(minLength: metrics.notchSize.width)
            Group {
                if let level = banner.level {
                    HStack(spacing: 6) {
                        levelBar(level, vertical: false)
                        percent
                    }
                } else {
                    text
                }
            }
            .frame(width: wing - 16, alignment: .leading)
            .padding(.trailing, 10)
        }
        .frame(height: metrics.notchSize.height)
    }
}

/// The open island: a top bar (audio status left, mod buttons right), then
/// the player in the chosen layout.
struct IslandPanelView: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter

    /// Seek handler for the progress bar, or nil when the player can't seek.
    /// Spelled out so the closure gets the main-actor type directly (a closure
    /// inside `? :` is otherwise inferred as non-Sendable and converted).
    private var seekAction: (@MainActor (Double) -> Void)? {
        guard model.canSeek else { return nil }
        let model = model
        return { seconds in model.actions.seek(seconds) }
    }

    var body: some View {
        let metrics = model.metrics
        let pill = metrics.expandedPillSize
        let horizontalPadding: CGFloat = metrics.style == .floating ? 16 : 20
        // Attached, the top row is split by the hardware notch.
        let middle = metrics.style == .floating ? 0 : metrics.notchSize.width
        let wingWidth = max((pill.width - middle) / 2 - horizontalPadding - 6, 40)
        let accent = model.visualizerPalette.accent.color
        let context = model.modContext
        let buttons = model.mods.compactMap { mod in
            mod.headerButton(context).map { ModSlot(id: mod.info.id, view: $0) }
        }

        VStack(spacing: 0) {
            // Top row (level with the hardware notch when attached).
            HStack(spacing: 0) {
                SourceBadge(
                    label: model.sourceLabel, healthy: model.sourceIsHealthy, live: model.isAudioActive,
                    accent: accent
                ) {
                    model.actions.openPermissions()
                }
                .frame(width: wingWidth, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    ForEach(buttons) { button in
                        button.view
                    }
                }
                .frame(width: wingWidth, alignment: .trailing)
            }
            .frame(height: metrics.headerHeight)
            .padding(.horizontal, horizontalPadding)
            // Floating, the empty middle of the top bar is the grab handle
            // for moving the island (behind the buttons, so they still click).
            .background {
                if metrics.style == .floating {
                    IslandMoveHandle(actions: model.actions)
                }
            }

            Group {
                switch model.panelLayout {
                case .immersive:
                    ImmersivePlayerView(
                        model: model, spectrum: spectrum, meter: meter,
                        side: max(metrics.expandedPillSize.height - metrics.headerHeight - 18, 60),
                        swipe: AnyGesture(swipeToSkip.map { _ in () }),
                        mediaFrameReporter: AnyView(mediaFrameReporter),
                        seekAction: seekAction)
                case .classic:
                    classicPlayer
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
    }

    /// Player row across the whole width (artwork, title, controls, then the
    /// progress bar), with the visualizer and any mod columns below.
    private var classicPlayer: some View {
        let context = model.modContext
        let columns = ModSlot.sideColumns(of: model.mods, context: context)
        return VStack(spacing: 8) {
            VStack(spacing: 6) {
                NowPlayingView(model: model)
                    .contentShape(Rectangle())
                    .simultaneousGesture(swipeToSkip)
                NowPlayingProgressView(
                    info: model.nowPlaying, theme: model.visualizerPalette,
                    refreshInterval: model.nowPlayingRefreshInterval,
                    onSeek: seekAction)
            }
            .background(mediaFrameReporter)

            HStack(spacing: NotchMetrics.modColumnSpacing) {
                PanelStage(model: model, spectrum: spectrum, meter: meter, lyricAlignment: .center)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .simultaneousGesture(swipeToSkip)
                    .background(mediaFrameReporter)
                    .overlay(alignment: .topLeading) {
                        PanelChips(model: model)
                    }
                ForEach(columns) { column in
                    column.sized
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// Click-drag swipe -> skip (trackpad swipes / scrolls are handled by
    /// the coordinator's scroll monitor). Not on the progress bar, where a
    /// horizontal drag seeks instead.
    private var swipeToSkip: some Gesture {
        let model = model
        return DragGesture(minimumDistance: 16)
            .onEnded { value in
                if let direction = SwipeRecognizer.direction(
                    forDragWidth: value.translation.width,
                    height: value.translation.height)
                {
                    model.actions.skip(direction)
                }
            }
    }

    /// Reports this view's frame as part of the swipe / scroll area.
    private var mediaFrameReporter: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: MediaFrameKey.self, value: proxy.frame(in: .named(NotchStyle.panelSpace)))
        }
    }
}

/// Drag area behind the open island's top bar, with a small grip in the
/// middle. Positions come from `NSEvent.mouseLocation` in the coordinator,
/// not from the gesture's translation: the panel moves under the pointer
/// while dragging, so window-relative values would chase themselves.
struct IslandMoveHandle: View {
    let actions: NotchActions

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 34, height: 4)
                    .allowsHitTesting(false)
            }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { _ in actions.dragIsland() }
                    .onEnded { _ in actions.endIslandDrag() }
            )
            .help("Drag to move the island")
            .accessibilityLabel("Move island")
    }
}

struct SourceBadge: View {
    let label: String
    let healthy: Bool
    let live: Bool
    /// Follows the selected visualizer theme.
    var accent: Color = NotchStyle.cyan
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ZStack {
                    // The radar pulse is decorative: off with Reduce Motion.
                    if live && healthy && !reduceMotion {
                        Circle()
                            .fill(accent.opacity(0.35))
                            .frame(width: 12, height: 12)
                            .phaseAnimator([false, true]) { view, phase in
                                view.scaleEffect(phase ? 1.0 : 0.5).opacity(phase ? 0 : 1)
                            } animation: { phase in
                                // Expand + fade out, then snap back (no reverse animation).
                                phase ? .easeOut(duration: 1.2) : nil
                            }
                    }
                    Circle()
                        .fill(healthy ? accent : Color.orange)
                        .frame(width: 6, height: 6)
                        .shadow(color: (healthy ? accent : Color.orange).opacity(0.8), radius: 3)
                }
                .frame(width: 12, height: 12)
                Text(label)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .contentTransition(.interpolate)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(GlassCapsule())
            .contentShape(Capsule())
            .animation(NotchStyle.content, value: label)
        }
        .buttonStyle(PressableButtonStyle())
        .help(healthy ? "Audio source" : "Open permission status")
    }
}

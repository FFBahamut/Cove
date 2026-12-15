import AppKit
import CoveCore
import SwiftUI

/// Artwork + title/artist + transport controls (the classic panel). Track
/// changes slide the text up (new track in from below); the artwork
/// cross-fades. Hovering the artwork turns it into a play / pause button
/// and the title into a volume bar, which stays while the pointer is on it.
struct NowPlayingView: View {
    let model: NotchViewModel

    var body: some View {
        let info = model.nowPlaying
        let showsVolume = model.isHoveringArtwork && model.outputVolume != nil
        HStack(spacing: 10) {
            ArtworkView(
                artwork: model.nowPlayingArtwork, sourceIcon: model.audioSourceIcon ?? model.nowPlayingSourceIcon,
                theme: model.visualizerPalette, trackKey: info?.trackKey ?? ""
            )
            .overlay {
                if model.isHoveringArtwork {
                    ArtworkControls(model: model, compact: true)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .transition(.opacity)
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ArtworkFrameKey.self, value: proxy.frame(in: .named(NotchStyle.panelSpace)))
                }
            )
            Group {
                if showsVolume, let volume = model.outputVolume {
                    VolumeSlider(level: volume, accent: model.visualizerPalette.accent.color) { level in
                        model.actions.setVolume(level)
                    }
                    // Moving onto the bar keeps it up (see HoverReveal).
                    .reportsHoverControlsFrame()
                    .transition(.opacity)
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(info?.title ?? "Nothing Playing")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(info == nil ? 0.6 : 0.95))
                            .lineLimit(1)
                        Text(Self.subtitle(for: info))
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    .id(info?.trackKey ?? "none")
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        ))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()

            MediaControlsView(isPlaying: info?.isPlaying ?? false) { command in
                model.actions.sendMediaCommand(command)
            }
        }
        .frame(height: 34)
        .animation(.smooth(duration: 0.35), value: info?.trackKey)
        .animation(.smooth(duration: 0.18), value: model.isHoveringArtwork)
        .accessibilityElement(children: .contain)
    }

    static func subtitle(for info: NowPlayingInfo?) -> String {
        guard let info else { return "Play something in Spotify, Music or YouTube" }
        let parts = [info.artist, info.sourceName].filter { !$0.isEmpty }
        // Avoid "YouTube, YouTube, Chrome".
        if parts.count == 2, parts[1].hasPrefix(parts[0]) { return parts[1] }
        return parts.joined(separator: " · ")
    }
}

/// 34 pt rounded artwork. Without artwork it shows the source app's icon on
/// glass (or a music note); with artwork, the app icon becomes a badge.
struct ArtworkView: View {
    let artwork: NSImage?
    let sourceIcon: NSImage?
    let theme: VisualizerPalette
    let trackKey: String

    private static let side: CGFloat = 34

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else if let sourceIcon {
                    Image(nsImage: sourceIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(5)
                        .background(placeholderBackground)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: Self.side, height: Self.side)
                        .background(placeholderBackground)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
            )
            .shadow(color: theme.accent.color.opacity(artwork == nil ? 0 : 0.35), radius: 6, y: 1)
            .id(trackKey + (artwork == nil ? "-" : "+"))
            .transition(.opacity.combined(with: .scale(scale: 0.9)))

            if artwork != nil, let sourceIcon {
                Image(nsImage: sourceIcon)
                    .resizable()
                    .frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.5), radius: 1.5)
                    .offset(x: 4, y: 4)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .animation(.smooth(duration: 0.3), value: trackKey)
        .animation(.smooth(duration: 0.3), value: artwork == nil)
    }

    private var placeholderBackground: some View {
        LinearGradient(
            colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)],
            startPoint: .top, endPoint: .bottom)
    }
}

/// Thin progress bar with elapsed / remaining time. No extra render clock:
/// the bar animates linearly towards where playback will be at the next
/// refresh, so it moves smoothly and arrives in sync with the next update.
struct NowPlayingProgressView: View {
    // Plain State storage, not @State (see HoverHighlight in GlassViews).
    let info: NowPlayingInfo?
    let theme: VisualizerPalette
    /// Seconds until the next refresh (1.5 s, or 5 s for Spotify / Music).
    var refreshInterval: TimeInterval = NowPlayingService.pollInterval
    /// Non-nil when the source supports seeking: tap / drag the bar.
    var onSeek: (@MainActor (Double) -> Void)?

    /// Fraction under the finger while dragging (nil = not dragging).
    var scrubFractionStorage = State<Double?>(initialValue: nil)
    private var scrubFraction: Double? {
        get { scrubFractionStorage.wrappedValue }
        nonmutating set { scrubFractionStorage.wrappedValue = newValue }
    }

    var body: some View {
        let now = ProcessInfo.processInfo.systemUptime
        if let info, let duration = info.duration, let elapsed = info.elapsed(at: now) {
            let lead = info.isPlaying ? max(refreshInterval, 0.1) : 0
            let target = info.progress(at: now + lead) ?? 0
            let shownElapsed = scrubFraction.map { $0 * duration } ?? elapsed
            HStack(spacing: 6) {
                timeLabel(NowPlayingInfo.formatTime(shownElapsed))
                GeometryReader { proxy in
                    let width = max(proxy.size.width, 1)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(scrubFraction == nil ? 0.12 : 0.22))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [theme.color(at: 0).color, theme.color(at: 1).color],
                                    startPoint: .leading, endPoint: .trailing)
                            )
                            .frame(width: max(width * CGFloat(scrubFraction ?? target), 3))
                            .animation(barAnimation(playing: info.isPlaying, lead: lead), value: target)
                    }
                    .frame(height: scrubFraction == nil ? 3 : 5)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        seekGesture(width: Double(width), duration: duration),
                        including: onSeek == nil ? .none : .all)
                }
                .frame(height: 10)
                .animation(.smooth(duration: 0.15), value: scrubFraction == nil)
                .help(onSeek == nil ? "" : "Click or drag to seek")
                timeLabel("-" + NowPlayingInfo.formatTime(max(duration - shownElapsed, 0)))
            }
            .frame(height: 10)
            .transition(.opacity)
        } else {
            Color.clear.frame(height: 10)
        }
    }

    /// No animation while scrubbing (the bar follows the finger exactly).
    private func barAnimation(playing: Bool, lead: TimeInterval) -> Animation? {
        guard scrubFraction == nil else { return nil }
        return playing ? .linear(duration: lead) : .smooth(duration: 0.25)
    }

    private func seekGesture(width: Double, duration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                scrubFraction = min(max(Double(value.location.x) / width, 0), 1)
            }
            .onEnded { value in
                let fraction = min(max(Double(value.location.x) / width, 0), 1)
                scrubFraction = nil
                if let seconds = MediaGestureMath.seekTarget(fraction: fraction, duration: duration) {
                    onSeek?(seconds)
                }
            }
    }

    private func timeLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.45))
            .frame(minWidth: 26)
    }
}

/// Speaker symbol + level bar shown while scrolling for volume.
struct VolumeChip: View {
    let level: Float
    let accent: Color

    var body: some View {
        let symbol =
            level <= 0
            ? "speaker.slash.fill"
            : (level < 0.34 ? "speaker.wave.1.fill" : (level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"))
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 16)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(accent).frame(width: 64 * CGFloat(min(max(level, 0), 1)))
            }
            .frame(width: 64, height: 4)
        }
        .foregroundStyle(.white.opacity(0.95))
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(GlassCapsule(highlighted: true, tint: accent))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume \(Int((level * 100).rounded())) percent")
    }
}

/// Visualizer with click-to-cycle, a right-click style/theme menu, a small
/// glass chip naming the style for a moment after it changes, and an arrow
/// chip confirming swipe-to-skip.
struct VisualizerContainer: View {
    // Plain State storage, not @State (see HoverHighlight in GlassViews).
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var chipVisibleStorage = State<Bool>(initialValue: false)
    private var chipVisible: Bool {
        get { chipVisibleStorage.wrappedValue }
        nonmutating set { chipVisibleStorage.wrappedValue = newValue }
    }
    var chipTaskStorage = State<Task<Void, Never>?>(initialValue: nil)
    private var chipTask: Task<Void, Never>? {
        get { chipTaskStorage.wrappedValue }
        nonmutating set { chipTaskStorage.wrappedValue = newValue }
    }
    var skipChipStorage = State<SkipFeedback?>(initialValue: nil)
    private var skipChip: SkipFeedback? {
        get { skipChipStorage.wrappedValue }
        nonmutating set { skipChipStorage.wrappedValue = newValue }
    }
    var skipTaskStorage = State<Task<Void, Never>?>(initialValue: nil)
    private var skipTask: Task<Void, Never>? {
        get { skipTaskStorage.wrappedValue }
        nonmutating set { skipTaskStorage.wrappedValue = newValue }
    }
    var volumeChipStorage = State<VolumeFeedback?>(initialValue: nil)
    private var volumeChip: VolumeFeedback? {
        get { volumeChipStorage.wrappedValue }
        nonmutating set { volumeChipStorage.wrappedValue = newValue }
    }
    var volumeTaskStorage = State<Task<Void, Never>?>(initialValue: nil)
    private var volumeTask: Task<Void, Never>? {
        get { volumeTaskStorage.wrappedValue }
        nonmutating set { volumeTaskStorage.wrappedValue = newValue }
    }

    var body: some View {
        let style = model.visualizerStyle
        ZStack(alignment: .topTrailing) {
            // One long-lived Metal view: switching style changes what it
            // draws, without recreating the view or its GPU buffers.
            VisualizerSurface(
                spectrum: spectrum, meter: meter, style: style,
                palette: model.visualizerPalette, frameRate: model.renderRate,
                beatScale: reduceMotion ? 0 : model.motionScale)

            if let skipChip {
                let forward = skipChip.direction == .next
                Image(systemName: forward ? "forward.fill" : "backward.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(GlassCapsule(highlighted: true, tint: model.visualizerPalette.accent.color))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(skipChip.serial)
                    .transition(
                        reduceMotion
                            ? AnyTransition.opacity
                            : AnyTransition.asymmetric(
                                insertion: AnyTransition.move(edge: forward ? .trailing : .leading).combined(
                                    with: .opacity),
                                removal: AnyTransition.move(edge: forward ? .leading : .trailing).combined(
                                    with: .opacity)
                            )
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            if let volumeChip, skipChip == nil {
                VolumeChip(level: volumeChip.level, accent: model.visualizerPalette.accent.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            if chipVisible {
                HStack(spacing: 4) {
                    Image(systemName: style.symbolName)
                        .font(.system(size: 8, weight: .bold))
                    Text(style.displayName)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(GlassCapsule())
                .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .topTrailing)))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.actions.cycleVisualizer() }
        .contextMenu {
            ForEach(VisualizerStyle.allCases, id: \.self) { option in
                Button {
                    model.actions.selectVisualizer(option)
                } label: {
                    Label(option.displayName, systemImage: option == style ? "checkmark" : option.symbolName)
                }
            }
            Divider()
            Menu("Colours") {
                ForEach(VisualizerTheme.allCases, id: \.self) { option in
                    Button {
                        model.actions.selectTheme(option)
                    } label: {
                        if option == model.visualizerTheme {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: style)
        .onChange(of: model.skipFeedback) { _, feedback in
            guard let feedback else { return }
            withAnimation(.spring(duration: 0.3, bounce: 0.25)) { skipChip = feedback }
            skipTask?.cancel()
            skipTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.7))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { skipChip = nil }
            }
        }
        .onChange(of: model.volumeFeedback) { _, feedback in
            guard let feedback else { return }
            if volumeChip == nil {
                withAnimation(.easeOut(duration: 0.15)) { volumeChip = feedback }
            } else {
                volumeChip = feedback
            }
            volumeTask?.cancel()
            volumeTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.9))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.3)) { volumeChip = nil }
            }
        }
        .onChange(of: style) { _, _ in
            withAnimation(.spring(duration: 0.3, bounce: 0.3)) { chipVisible = true }
            chipTask?.cancel()
            chipTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.3))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { chipVisible = false }
            }
        }
        .onDisappear {
            chipTask?.cancel()
            skipTask?.cancel()
            volumeTask?.cancel()
        }
        .help("Click to change visualizer · right-click for styles and colours · swipe to skip")
    }
}

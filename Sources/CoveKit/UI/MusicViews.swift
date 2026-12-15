import AppKit
import CoreImage
import CoveCore
import SwiftUI

/// Reports the artwork's frame (panel-local) so the coordinator can tell
/// when the pointer is over it (hover controls).
struct ArtworkFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() { value = next }
    }
}

/// Reports the frame of controls that appear on artwork hover (the classic
/// volume bar, the immersive progress bar), so the pointer can move onto
/// them without the hover ending. Several are merged.
struct HoverControlsFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        guard let next = nextValue() else { return }
        value = value.map { $0.union(next) } ?? next
    }
}

extension View {
    /// Marks this view as a hover control (see `HoverControlsFrameKey`).
    func reportsHoverControlsFrame() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: HoverControlsFrameKey.self, value: proxy.frame(in: .named(NotchStyle.panelSpace)))
            }
        )
    }
}

/// Over the visualizer, the words get a tight dark outline and a softer
/// halo of their own instead of a dark band, so the bars behind stay
/// bright (`PanelBlend`).
struct LyricHalo: ViewModifier {
    let isOn: Bool
    let fontSize: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content
                .shadow(color: .black.opacity(PanelBlend.outlineOpacity), radius: CGFloat(PanelBlend.outlineRadius))
                .shadow(
                    color: .black.opacity(PanelBlend.haloOpacity),
                    radius: fontSize * CGFloat(PanelBlend.haloRadiusPerPoint))
        } else {
            content
        }
    }
}

/// Measures lyric lines the way the capsule draws them, so it can stretch
/// to fit a long one.
@MainActor
enum LyricMeasure {
    static let capsuleFontSize: CGFloat = 11

    private static let capsuleFont: NSFont = {
        let base = NSFont.systemFont(ofSize: capsuleFontSize, weight: .semibold)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: capsuleFontSize) ?? base
    }()

    /// Width of `text` in the capsule's font, points.
    static func capsuleWidth(of text: String) -> CGFloat {
        let size = (text as NSString).size(withAttributes: [.font: capsuleFont])
        return size.width.isFinite ? size.width.rounded(.up) : 0
    }
}

/// The current lyric line (and optionally the next one, dimmed), following
/// the track, Spicetify-style: the line lights up as it's sung (one smooth
/// edge, or word by word), lifts and glows a little on each kick, and the
/// next one slides up to replace it. Between lines (intro, breaks, outro)
/// three dots fill up until the voice comes back, with the upcoming line
/// beside or under them.
///
/// The beat comes from the same envelope as the island's pulse, so the
/// "Pulse with the beat" strength and Gentle mode apply here too. Ticks at
/// up to 30 fps while music plays and is heard, 15 while it plays unheard
/// (no beat, the sweep still moves), once a second when paused.
///
/// Colours come from the album (`LyricTint`), or white with Settings ›
/// Lyrics › Colour from the artwork off.
struct LyricLinesView: View {
    let model: NotchViewModel
    let lyrics: Lyrics
    let spectrum: SpectrumFrame
    var fontSize: CGFloat = 11
    var showsNext = false
    var alignment: HorizontalAlignment = .leading
    /// Laid over the visualizer: lighter colours and a dark halo so the
    /// words don't blend into the bars (same album colours).
    var overVisualizer = false
    /// The capsule already swells with the beat; there the line only lifts
    /// and glows. It also reports each new line so the capsule can stretch
    /// to fit it, and centres the text. Always the smooth sweep.
    var compact = false
    /// How far a long sung line may shrink (open island).
    var shrinkLimit: CGFloat = PanelLyricsSize.minimumScale
    var sweep: LyricSweep = .smooth
    /// Put the line's translation under it, in place of the next line.
    var showsSub = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let info = model.nowPlaying
        let playing = info?.isPlaying == true
        let live = playing && model.isAudioActive && !reduceMotion
        let rate = LyricClock.rate(live: live, playing: playing, renderRate: model.renderRate)
        TimelineView(.animation(minimumInterval: 1 / rate)) { context in
            let position = LyricClock.position(model)
            let moment = lyrics.moment(at: position, duration: info?.duration)
            let drive = live ? BeatPulse.drive(beat: spectrum.beat, level: spectrum.level) : 0
            let breath = live ? context.date.timeIntervalSinceReferenceDate : 0
            let tint = overVisualizer ? model.lyricTint.overVisualizer : model.lyricTint
            // The capsule stretches for the line being sung (nothing to fit
            // between lines).
            let reported: String? = compact && moment.interlude == nil && !moment.text.isEmpty ? moment.text : nil
            VStack(alignment: alignment, spacing: 3) {
                Group {
                    if let interlude = moment.interlude {
                        interludeRow(
                            progress: interlude, next: moment.nextText, drive: drive, breath: breath, tint: tint)
                    } else {
                        sungLine(moment, drive: drive, tint: tint)
                    }
                }
                .id(moment.lineID)
                .transition(reduceMotion ? AnyTransition.opacity : Self.lineTransition)
                if showsNext {
                    secondRow(moment, tint: tint)
                }
            }
            .padding(.horizontal, 2)
            .modifier(LyricHalo(isOn: overVisualizer, fontSize: fontSize))
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
            .animation(.spring(response: 0.42, dampingFraction: 0.82), value: moment.lineID)
            .clipped()
            .onChange(of: reported, initial: true) { _, line in
                if compact { model.actions.capsuleLyricLine(line) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(moment.text.isEmpty ? "Instrumental" : moment.text)
        }
    }

    /// Under the sung line: its translation when there is one (and they're
    /// wanted), otherwise the next line. Nothing during an interlude, where
    /// the dots show what's next.
    private func secondRow(_ moment: LyricMoment, tint: LyricTint) -> some View {
        let sub = showsSub && moment.interlude == nil ? moment.sub : ""
        let next = moment.interlude == nil ? moment.nextText : ""
        let text = sub.isEmpty ? next : sub
        return Text(text.isEmpty ? " " : text)
            .font(.system(size: fontSize * PanelLyricsSize.nextLineScale, weight: .medium, design: .rounded))
            .foregroundStyle(sub.isEmpty ? tint.upcoming.color : tint.sung.color.opacity(0.78))
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .truncationMode(.tail)
            .multilineTextAlignment(LyricClock.textAlignment(alignment))
            .id(moment.lineID + (sub.isEmpty ? 1_000_000 : 2_000_000))
            .transition(.opacity)
    }

    /// Plain lyrics have only guessed timing, so they're lit at once instead
    /// of swept.
    private func sungLine(_ moment: LyricMoment, drive: Float, tint: LyricTint) -> some View {
        SungLine(
            text: moment.text, progress: lyrics.timing == .synced ? moment.progress : 1, tint: tint,
            fontSize: fontSize, alignment: alignment,
            maxRows: showsNext ? 2 : 1,
            // The capsule stretches for long lines up to a limit; past
            // it the line shrinks a little rather than losing its end.
            shrinkLimit: compact ? 0.72 : shrinkLimit,
            sweep: compact || lyrics.timing != .synced ? .smooth : sweep,
            drive: drive, strength: model.pulseStrength, motion: model.motionScale,
            swells: !compact, reduceMotion: reduceMotion)
    }

    /// Three dots filling up over the gap and bouncing on the beat. In the
    /// one-line capsule the upcoming line sits beside them.
    private func interludeRow(progress: Double, next: String, drive: Float, breath: Double, tint: LyricTint)
        -> some View
    {
        let side = max(fontSize * 0.42, 4)
        return HStack(spacing: side * 1.6) {
            InterludeDots(
                progress: progress, breath: breath, drive: drive, tint: tint, fontSize: fontSize,
                strength: model.pulseStrength, motion: model.motionScale)
            if !showsNext, !next.isEmpty {
                Text(next)
                    .font(.system(size: fontSize * 0.9, weight: .medium, design: .rounded))
                    .foregroundStyle(tint.upcoming.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(height: fontSize * 1.3)
    }

    private static var lineTransition: AnyTransition {
        AnyTransition.asymmetric(
            insertion: AnyTransition.move(edge: .bottom).combined(with: .opacity)
                .combined(with: .modifier(active: LyricBlur(radius: 5), identity: LyricBlur(radius: 0))),
            removal: AnyTransition.move(edge: .top).combined(with: .opacity)
                .combined(with: .modifier(active: LyricBlur(radius: 4), identity: LyricBlur(radius: 0)))
        )
    }
}

/// Shared by the lyric views: where in the track the lyrics are, and how
/// often to look.
@MainActor
enum LyricClock {
    static func rate(live: Bool, playing: Bool, renderRate: Double) -> Double {
        live ? min(max(renderRate, 20), 30) : (playing ? 15 : 1)
    }

    /// Track position (the smoothed clock, see `PlaybackClock`) plus the
    /// timing offset (positive: lyrics earlier).
    static func position(_ model: NotchViewModel) -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        let base = model.playbackClock.position(at: now) ?? model.nowPlaying?.elapsed(at: now) ?? 0
        let offset = model.lyricsOffset
        return base + (offset.isFinite ? offset : 0)
    }

    static func textAlignment(_ alignment: HorizontalAlignment) -> TextAlignment {
        alignment == .center ? .center : (alignment == .trailing ? .trailing : .leading)
    }

    static func horizontal(_ alignment: LyricAlignment, layoutDefault: HorizontalAlignment) -> HorizontalAlignment {
        switch alignment {
        case .automatic: return layoutDefault
        case .left: return .leading
        case .centre: return .center
        }
    }
}

/// The line being sung. Smooth: a dim copy underneath and a bright copy
/// masked by one soft edge on top (same text, same layout). Word by word:
/// each word fills on its own turn and rises, swells a touch and glows at
/// its crest, the turns overlapping so the wave rolls along the line. Both
/// ride the beat (lift, glow and, outside the capsule, a small swell).
struct SungLine: View {
    let text: String
    let progress: Double
    let tint: LyricTint
    let fontSize: CGFloat
    let alignment: HorizontalAlignment
    let maxRows: Int
    let shrinkLimit: CGFloat
    let sweep: LyricSweep
    let drive: Float
    let strength: Float
    let motion: Float
    /// Swell with the beat (not in the capsule, which swells itself).
    let swells: Bool
    let reduceMotion: Bool

    var body: some View {
        let glow = LyricPulse.glow(drive: drive, strength: strength, motion: motion)
        let scale = swells ? LyricPulse.scale(drive: drive, strength: strength, motion: motion) : 1
        Group {
            if sweep == .wordByWord {
                wordByWord
            } else {
                smooth
            }
        }
        .shadow(color: tint.glow.color.opacity(glow), radius: CGFloat(3 + 5 * glow))
        .scaleEffect(CGFloat(scale), anchor: alignment == .center ? .center : .leading)
        .offset(y: -CGFloat(LyricPulse.lift(drive: drive, strength: strength, motion: motion)))
    }

    private var smooth: some View {
        let stops = LyricPulse.sweep(progress: progress)
        return lineText(text)
            .foregroundStyle(tint.unsung.color)
            .overlay {
                lineText(text)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [tint.sung.color, tint.sungEnd.color],
                            startPoint: .leading, endPoint: .trailing)
                    )
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: stops.lit),
                                .init(color: .clear, location: stops.unlit),
                            ], startPoint: .leading, endPoint: .trailing)
                    }
            }
    }

    private func lineText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .lineLimit(maxRows)
            .minimumScaleFactor(shrinkLimit)
            .truncationMode(.tail)
            .multilineTextAlignment(LyricClock.textAlignment(alignment))
    }

    private var wordByWord: some View {
        let tokens = WordWave.tokens(in: text)
        let shares = WordWave.progress(of: tokens, lineProgress: progress)
        let space = fontSize * 0.27
        let lift = reduceMotion ? 0 : WordWave.lift(fontSize: Double(fontSize)) * Double(min(max(motion, 0), 1))
        return WordFlowLayout(
            gaps: tokens.map { $0.spaceAfter ? space : 0 }, alignment: alignment,
            maxRows: maxRows, shrinkLimit: shrinkLimit
        ) {
            ForEach(tokens.indices, id: \.self) { index in
                word(
                    tokens[index].text, progress: shares[index],
                    colourAt: tokens.count > 1 ? Double(index) / Double(tokens.count - 1) : 0, lift: lift)
            }
        }
    }

    private func word(_ text: String, progress: Double, colourAt fraction: Double, lift: Double) -> some View {
        let crest = WordWave.crest(progress)
        let stops = LyricPulse.sweep(progress: progress, softness: 0.35)
        let lit = tint.sung.mixed(with: tint.sungEnd, fraction: fraction).color
        return wordText(text)
            .foregroundStyle(tint.unsung.color)
            .overlay {
                wordText(text)
                    .foregroundStyle(lit)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: stops.lit),
                                .init(color: .clear, location: stops.unlit),
                            ], startPoint: .leading, endPoint: .trailing)
                    }
            }
            .shadow(
                color: tint.glow.color.opacity(reduceMotion ? 0 : 0.7 * crest), radius: fontSize * 0.22 * CGFloat(crest)
            )
            .scaleEffect(reduceMotion ? 1 : 1 + 0.04 * CGFloat(crest), anchor: .bottom)
            .offset(y: -CGFloat(lift * crest))
    }

    /// One word; it shrinks to whatever width the flow layout offers.
    private func wordText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.3)
    }
}

/// Lays words out in rows like text, shrinking them all by one factor
/// (down to `shrinkLimit`) until they fit `maxRows` rows. Each word shrinks
/// by being offered its scaled width (the words allow it with
/// `minimumScaleFactor`). Past the limit, extra rows are used rather than
/// cutting words off.
struct WordFlowLayout: Layout {
    /// Space after each word (0 before the next on the same row in CJK).
    let gaps: [CGFloat]
    let alignment: HorizontalAlignment
    let maxRows: Int
    let shrinkLimit: CGFloat

    struct Arrangement {
        var scale: CGFloat = 1
        var size: CGSize = .zero
        /// Per word: origin within the bounds and the offered size.
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(subviews, width: bounds.width)
        for index in subviews.indices where index < arrangement.origins.count {
            let origin = arrangement.origins[index]
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: ProposedViewSize(arrangement.sizes[index]))
        }
    }

    private func arrange(_ subviews: Subviews, width proposed: CGFloat?) -> Arrangement {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        guard !ideal.isEmpty else { return Arrangement() }
        let gaps = ideal.indices.map { $0 < self.gaps.count ? self.gaps[$0] : 0 }
        let natural = zip(ideal, gaps).reduce(CGFloat(0)) { $0 + $1.0.width + $1.1 } - (gaps.last ?? 0)
        let width = proposed.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? natural
        // A very long line may shrink a bit past the limit before it takes
        // an extra row (which would spill out of the space it was given).
        func fit(_ floor: CGFloat) -> Double? {
            WordWave.fitScale(
                widths: ideal.map { Double($0.width) }, gaps: gaps.map { Double($0) },
                maxWidth: Double(width), maxRows: max(maxRows, 1), minimumScale: Double(floor))
        }
        let scale = CGFloat(fit(shrinkLimit) ?? fit(shrinkLimit * 0.75) ?? Double(shrinkLimit * 0.75))
        let rowHeight = (ideal.map(\.height).max() ?? 0) * scale
        // Rows of indices at this scale (greedy, as `WordWave.rows`).
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for index in ideal.indices {
            let wordWidth = ideal[index].width * scale
            if x > 0, x + wordWidth > width + 0.5 {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append(index)
            x += wordWidth + gaps[index] * scale
        }
        var arrangement = Arrangement(scale: scale)
        arrangement.origins = Array(repeating: .zero, count: ideal.count)
        arrangement.sizes = ideal.map { CGSize(width: $0.width * scale, height: $0.height * scale) }
        var usedWidth: CGFloat = 0
        for (rowIndex, row) in rows.enumerated() {
            guard let last = row.last else { continue }
            let rowWidth =
                row.reduce(CGFloat(0)) { $0 + arrangement.sizes[$1].width + gaps[$1] * scale } - gaps[last] * scale
            usedWidth = max(usedWidth, rowWidth)
            var cursor: CGFloat
            switch alignment {
            case .center: cursor = (width - rowWidth) / 2
            case .trailing: cursor = width - rowWidth
            default: cursor = 0
            }
            cursor = max(cursor, 0)
            for index in row {
                arrangement.origins[index] = CGPoint(x: cursor, y: CGFloat(rowIndex) * rowHeight)
                cursor += arrangement.sizes[index].width + gaps[index] * scale
            }
        }
        arrangement.size = CGSize(width: proposed == nil ? usedWidth : width, height: rowHeight * CGFloat(rows.count))
        return arrangement
    }
}

/// Three dots filling up over a gap and bouncing on the beat.
struct InterludeDots: View {
    let progress: Double
    let breath: Double
    let drive: Float
    let tint: LyricTint
    let fontSize: CGFloat
    let strength: Float
    let motion: Float

    var body: some View {
        let side = max(fontSize * 0.42, 4)
        let kick = 1 + CGFloat(LyricPulse.lift(drive: drive, strength: strength, motion: motion)) * 0.12
        HStack(spacing: side * 0.8) {
            ForEach(0..<3, id: \.self) { slot in
                let dot = LyricPulse.dot(slot, progress: progress, breath: breath)
                Circle()
                    .fill(tint.sung.color.opacity(dot.opacity))
                    .frame(width: side, height: side)
                    .scaleEffect(CGFloat(dot.scale) * kick)
            }
        }
        .shadow(
            color: tint.glow.color.opacity(LyricPulse.glow(drive: drive, strength: strength, motion: motion) * 0.8),
            radius: 4)
    }
}

/// Lines come into focus as they arrive.
private struct LyricBlur: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.blur(radius: radius)
    }
}

/// Kept between frames: the laid-out sheet (rebuilt when the lyrics or size
/// change) and the last focused row, so a seek snaps instead of gliding.
/// Only used from the view's body.
final class LyricSheetMemory {
    private var lyrics: Lyrics?
    private var fontSize: CGFloat = 0
    private var showsSubs = false
    private var cached: LyricSheet?
    private var lastFocus: Int?
    private var lastJump = true

    func sheet(for lyrics: Lyrics, fontSize: CGFloat, showsSubs: Bool) -> LyricSheet {
        if let cached, fontSize == self.fontSize, showsSubs == self.showsSubs, lyrics == self.lyrics {
            return cached
        }
        let sheet = LyricSheet(
            lyrics: lyrics,
            rowHeight: Double(PanelLyricsSize.sheetRowHeight(fontSize: fontSize)),
            subHeight: Double(PanelLyricsSize.sheetSubHeight(fontSize: fontSize)),
            pauseHeight: Double(PanelLyricsSize.sheetPauseHeight(fontSize: fontSize)),
            gap: Double(PanelLyricsSize.sheetGap(fontSize: fontSize)),
            showsSubs: showsSubs)
        self.lyrics = lyrics
        self.fontSize = fontSize
        self.showsSubs = showsSubs
        cached = sheet
        lastFocus = nil
        return sheet
    }

    /// True for a seek or new lyrics, false for the next line. Same answer
    /// until the focus moves again (body runs more than once per frame).
    func isJump(to focus: Int) -> Bool {
        if focus == lastFocus { return lastJump }
        lastJump = LyricSheet.isJump(from: lastFocus, to: focus)
        lastFocus = focus
        return lastJump
    }
}

/// The open island's scrolling lyrics (Settings › Lyrics › Scrolling): the
/// whole song as a sheet, the sung line a little above the middle and the
/// others fading and shrinking with distance, under soft top and bottom
/// edges. When the line changes the sheet glides on a spring, rows further
/// away following a beat later, so it settles in a ripple; a seek snaps
/// straight there. Past lines stay lit. Click a line to play from it.
struct LyricSheetView: View {
    let model: NotchViewModel
    let lyrics: Lyrics
    let spectrum: SpectrumFrame
    let fontSize: CGFloat
    let alignment: HorizontalAlignment
    let overVisualizer: Bool
    let sweep: LyricSweep
    let showsSubs: Bool

    // Plain State storage, not @State (see HoverHighlight in GlassViews).
    var memoryStorage = State(initialValue: LyricSheetMemory())
    private var memory: LyricSheetMemory { memoryStorage.wrappedValue }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// About 1.6 Hz, nearly critically damped: quick to arrive, no wobble.
    private static let glide = Animation.spring(response: 0.6, dampingFraction: 0.86)

    var body: some View {
        let info = model.nowPlaying
        let playing = info?.isPlaying == true
        let live = playing && model.isAudioActive && !reduceMotion
        let rate = LyricClock.rate(live: live, playing: playing, renderRate: model.renderRate)
        let sheet = memory.sheet(for: lyrics, fontSize: fontSize, showsSubs: showsSubs)
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1 / rate)) { context in
                let position = LyricClock.position(model)
                let moment = lyrics.moment(at: position, duration: info?.duration)
                let drive = live ? BeatPulse.drive(beat: spectrum.beat, level: spectrum.level) : 0
                let breath = live ? context.date.timeIntervalSinceReferenceDate : 0
                let tint = overVisualizer ? model.lyricTint.overVisualizer : model.lyricTint
                if let focus = sheet.focus(for: moment) {
                    let jump = memory.isJump(to: focus) || reduceMotion
                    let shift = sheet.shift(focus: focus, viewport: Double(proxy.size.height))
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(sheet.window(around: focus)), id: \.self) { index in
                            let row = sheet.rows[index]
                            let distance = index - focus
                            let style = LyricSheet.style(distance: distance)
                            rowView(row, distance: distance, moment: moment, drive: drive, breath: breath, tint: tint)
                                .frame(
                                    width: proxy.size.width, height: CGFloat(row.height),
                                    alignment: Alignment(horizontal: alignment, vertical: .center)
                                )
                                .scaleEffect(CGFloat(style.scale), anchor: alignment == .center ? .center : .leading)
                                .opacity(style.opacity)
                                .offset(y: CGFloat(row.top + shift))
                                .animation(
                                    jump ? nil : Self.glide.delay(LyricSheet.delay(distance: distance)), value: focus
                                )
                                .transition(.opacity)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .modifier(LyricHalo(isOn: overVisualizer, fontSize: fontSize))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(moment.text.isEmpty ? "Instrumental" : moment.text)
                }
            }
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0), .init(color: .white, location: 0.16),
                    .init(color: .white, location: 0.84), .init(color: .clear, location: 1),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .clipped()
    }

    @ViewBuilder
    private func rowView(
        _ row: LyricSheet.Row, distance: Int, moment: LyricMoment, drive: Float, breath: Double,
        tint: LyricTint
    ) -> some View {
        switch row.kind {
        case .pause:
            let progress = distance == 0 ? (moment.interlude ?? 1) : (distance < 0 ? 1 : 0)
            InterludeDots(
                progress: progress, breath: distance == 0 ? breath : 0, drive: distance == 0 ? drive : 0,
                tint: tint, fontSize: fontSize, strength: model.pulseStrength, motion: model.motionScale)
        case .words:
            let line = lyrics.lines[row.line]
            VStack(alignment: alignment, spacing: 1) {
                if distance == 0, moment.interlude == nil {
                    SungLine(
                        text: line.text, progress: lyrics.timing == .synced ? moment.progress : 1, tint: tint,
                        fontSize: fontSize, alignment: alignment, maxRows: 1,
                        shrinkLimit: PanelLyricsSize.sheetMinimumScale,
                        sweep: lyrics.timing == .synced ? sweep : .smooth,
                        drive: drive, strength: model.pulseStrength, motion: model.motionScale,
                        swells: true, reduceMotion: reduceMotion)
                } else {
                    Text(line.text)
                        .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(distance < 0 ? tint.sung.color : Self.ahead(tint).color)
                        .lineLimit(1)
                        .minimumScaleFactor(PanelLyricsSize.sheetMinimumScale)
                        .truncationMode(.tail)
                }
                if row.hasSub {
                    Text(line.sub)
                        .font(.system(size: fontSize * PanelLyricsSize.subLineScale, weight: .medium, design: .rounded))
                        .foregroundStyle(tint.upcoming.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .truncationMode(.tail)
                }
            }
            .multilineTextAlignment(LyricClock.textAlignment(alignment))
            .onTapGesture { seek(to: line.time) }
            .allowsHitTesting(model.canSeek && distance != 0)
        }
    }

    /// Lines still to come: the unsung colour, but opaque enough to read
    /// once the row's own fade is applied.
    private static func ahead(_ tint: LyricTint) -> RGBAColor {
        RGBAColor(tint.unsung.red, tint.unsung.green, tint.unsung.blue, 0.85)
    }

    /// Plays from a line (the voice starts at its stamp; the timing offset
    /// is taken back out).
    private func seek(to time: Double) {
        guard model.canSeek else { return }
        model.actions.seek(max(time - model.lyricsOffset, 0))
    }
}

/// Horizontal volume bar with a speaker symbol: click or drag to set.
struct VolumeSlider: View {
    let level: Float
    let accent: Color
    let onChange: @MainActor (Float) -> Void

    // Plain State storage, not @State (see HoverHighlight in GlassViews).
    var dragStorage = State<Float?>(initialValue: nil)
    private var dragLevel: Float? {
        get { dragStorage.wrappedValue }
        nonmutating set { dragStorage.wrappedValue = newValue }
    }

    var body: some View {
        let shown = min(max(dragLevel ?? level, 0), 1)
        HStack(spacing: 6) {
            Image(systemName: Self.symbol(for: shown))
                .font(.system(size: 9, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 14)
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(dragLevel == nil ? 0.22 : 0.3))
                    Capsule()
                        .fill(accent)
                        .frame(width: max(width * CGFloat(shown), 4))
                        // Glides when the volume keys or Control Center move it.
                        .animation(dragLevel == nil ? .smooth(duration: 0.18) : nil, value: shown)
                }
                .frame(height: dragLevel == nil ? 4 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let fraction = Float(min(max(value.location.x / width, 0), 1))
                            dragLevel = fraction
                            onChange(fraction)
                        }
                        .onEnded { _ in dragLevel = nil }
                )
            }
            .frame(height: 14)
        }
        .foregroundStyle(.white.opacity(0.92))
        .animation(.smooth(duration: 0.15), value: dragLevel == nil)
        .help("Volume")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((shown * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(shown + 0.0625, 1))
            case .decrement: onChange(max(shown - 0.0625, 0))
            @unknown default: break
            }
        }
    }

    static func symbol(for level: Float) -> String {
        if level <= 0 { return "speaker.slash.fill" }
        if level < 0.34 { return "speaker.wave.1.fill" }
        return level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// Transport and volume over the artwork while the pointer is on it.
struct ArtworkControls: View {
    let model: NotchViewModel
    /// Large artwork: full transport row; small: play / pause only.
    let compact: Bool

    var body: some View {
        let info = model.nowPlaying
        ZStack {
            Color.black.opacity(compact ? 0.5 : 0.42)
            if compact {
                Image(systemName: (info?.isPlaying ?? false) ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            } else {
                VStack(spacing: 10) {
                    MediaControlsView(isPlaying: info?.isPlaying ?? false) { command in
                        model.actions.sendMediaCommand(command)
                    }
                    if let volume = model.outputVolume {
                        VolumeSlider(level: volume, accent: model.visualizerPalette.accent.color) { level in
                            model.actions.setVolume(level)
                        }
                        .padding(.horizontal, 12)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if compact { model.actions.sendMediaCommand(.togglePlayPause) }
        }
        .modifier(CompactPlayPauseAccessibility(compact: compact, isPlaying: info?.isPlaying ?? false) {
            model.actions.sendMediaCommand(.togglePlayPause)
        })
    }
}

private struct CompactPlayPauseAccessibility: ViewModifier {
    let compact: Bool
    let isPlaying: Bool
    let toggle: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if compact {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AccessibilityText.playPauseLabel(isPlaying: isPlaying))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { toggle() }
        } else {
            content
        }
    }
}

/// The open island's main area, as picked in Settings > Music > Open
/// island shows: the visualizer with the lyrics over it, the lyrics alone
/// (larger), or the visualizer alone. Without lyrics for the track it's
/// always the visualizer.
struct PanelStage: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter
    let lyricAlignment: HorizontalAlignment

    var body: some View {
        let content = model.resolvedPanelContent
        let lyrics = content.showsLyrics ? model.lyrics : nil
        ZStack {
            if content != .lyrics {
                // The whole space; dimmed under lyrics so they read.
                VisualizerContainer(model: model, spectrum: spectrum, meter: meter)
                    .opacity(model.visualizerIntensity * (lyrics == nil ? 1 : PanelBlend.visualizerUnderLyrics))
                    .transition(.opacity)
            }
            if let lyrics {
                let alone = content == .lyrics
                let size = PanelLyricsSize.fontSize(
                    alone: alone, size: model.lyricTextSize,
                    player: model.metrics.playerBodySize)
                let alignment = LyricClock.horizontal(model.lyricAlignment, layoutDefault: lyricAlignment)
                let scrolling = model.lyricLayout == .scrolling
                Group {
                    if scrolling {
                        LyricSheetView(
                            model: model, lyrics: lyrics, spectrum: spectrum, fontSize: size,
                            alignment: alignment, overVisualizer: !alone, sweep: model.lyricSweep,
                            showsSubs: model.showsTranslations)
                    } else {
                        LyricLinesView(
                            model: model, lyrics: lyrics, spectrum: spectrum, fontSize: size,
                            showsNext: true, alignment: alignment, overVisualizer: !alone,
                            shrinkLimit: PanelLyricsSize.shrinkLimit(for: model.lyricTextSize),
                            sweep: model.lyricSweep, showsSub: model.showsTranslations)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background {
                    if !alone {
                        // A light veil behind the words (the whole height for
                        // the scrolling sheet); the outline does the rest.
                        let edge = scrolling ? 0.12 : 0.25
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0), location: 0),
                                .init(color: .black.opacity(PanelBlend.veil), location: edge),
                                .init(color: .black.opacity(PanelBlend.veil), location: 1 - edge),
                                .init(color: .black.opacity(0), location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                        .padding(.vertical, -6)
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Clicks go through to the visualizer, except on the
                // scrolling sheet's lines when the player can seek.
                .allowsHitTesting(scrolling && model.canSeek)
                .transition(.opacity)
            }
        }
        .animation(NotchStyle.content, value: content)
    }
}

/// The immersive panel's artwork: large, breathing with the beat, with
/// the controls on hover.
struct HeroArtwork: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let side: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let radius: CGFloat = 14

    var body: some View {
        let accent = model.visualizerPalette.accent.color
        let image = model.largeArtwork ?? model.nowPlayingArtwork
        let pulses = model.isAudioActive && model.pulseStrength > 0 && !reduceMotion && model.renderRate > 0
        // The whole cover breathes with the beat: it swells, and its halo
        // grows and brightens. (Scaling the picture inside its clip, as
        // before, only zoomed the crop; the cover itself never moved.)
        TimelineView(
            .animation(minimumInterval: model.renderRate > 0 ? 1 / min(model.renderRate, 60) : nil, paused: !pulses)
        ) { _ in
            let drive = pulses ? BeatPulse.drive(beat: spectrum.beat, level: spectrum.level) : 0
            let strength = model.pulseStrength
            let glow = BeatPulse.glow(drive: drive, strength: strength, motion: model.motionScale)
            let spread = CGFloat(glow)
            cover(image)
                .background(
                    // Halo in the theme colour: an inflated translucent
                    // fill, not a shadow pass.
                    RoundedRectangle(cornerRadius: Self.radius + 4 + 4 * spread, style: .continuous)
                        .fill(accent.opacity(image == nil ? 0 : 0.16 + 0.4 * glow))
                        .padding(-(4 + 6 * spread))
                )
                .scaleEffect(BeatPulse.coverScale(drive: drive, strength: strength, motion: model.motionScale))
        }
        .frame(width: side, height: side)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ArtworkFrameKey.self, value: proxy.frame(in: .named(NotchStyle.panelSpace)))
            }
        )
        .animation(.smooth(duration: 0.18), value: model.isHoveringArtwork)
        .animation(.smooth(duration: 0.35), value: model.nowPlaying?.trackKey)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.nowPlaying.map { "Artwork for \($0.title)" } ?? "Artwork")
    }

    /// Artwork, hover controls, rounded clip and hairline edge.
    private func cover(_ image: NSImage?) -> some View {
        ZStack {
            artwork(image)
            if model.isHoveringArtwork {
                ArtworkControls(model: model, compact: false)
                    .transition(.opacity)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func artwork(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: side, height: side)
                .id(model.nowPlaying?.trackKey ?? "")
                .transition(.opacity)
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)],
                    startPoint: .top, endPoint: .bottom)
                if let icon = model.audioSourceIcon ?? model.nowPlayingSourceIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: side * 0.42, height: side * 0.42)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.28, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: side, height: side)
        }
    }
}

/// Title, artist and source, for the immersive panel.
struct TrackTitleBlock: View {
    let model: NotchViewModel

    var body: some View {
        let info = model.nowPlaying
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(info?.title ?? "Nothing Playing")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(info == nil ? 0.6 : 0.96))
                    .lineLimit(1)
                Text(NowPlayingView.subtitle(for: info))
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            .id(info?.trackKey ?? "none")
            .transition(
                .asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                )
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            if let icon = model.audioSourceIcon ?? model.nowPlayingSourceIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 14, height: 14)
                    .opacity(0.85)
                    .help(info?.sourceName ?? "Audio source")
            }
        }
        .animation(.smooth(duration: 0.35), value: info?.trackKey)
    }
}

/// Immersive open island: big artwork on the left, title and lyrics or
/// visualizer on the right, and any mod columns after that. Pointing at the
/// artwork brings up its controls and, along the bottom of the right side,
/// the progress bar; the rest of the time that space goes to the lyrics
/// and visualizer.
struct ImmersivePlayerView: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter
    let side: CGFloat
    let swipe: AnyGesture<Void>
    let mediaFrameReporter: AnyView
    let seekAction: (@MainActor (Double) -> Void)?

    var body: some View {
        let context = model.modContext
        let columns = ModSlot.sideColumns(of: model.mods, context: context)
        HStack(alignment: .center, spacing: NotchMetrics.modColumnSpacing) {
            HeroArtwork(model: model, spectrum: spectrum, side: side)

            VStack(alignment: .leading, spacing: 6) {
                TrackTitleBlock(model: model)
                    .contentShape(Rectangle())
                    .simultaneousGesture(swipe)
                ZStack(alignment: .topTrailing) {
                    PanelStage(model: model, spectrum: spectrum, meter: meter, lyricAlignment: .leading)
                    PanelChips(model: model)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(swipe)
            }
            .background(mediaFrameReporter)
            .overlay(alignment: .bottom) {
                if model.isHoveringArtwork, model.nowPlaying?.duration != nil {
                    NowPlayingProgressView(
                        info: model.nowPlaying, theme: model.visualizerPalette,
                        refreshInterval: model.nowPlayingRefreshInterval, onSeek: seekAction
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.55)))
                    .reportsHoverControlsFrame()
                    .transition(.opacity.combined(with: .offset(y: 6)))
                }
            }
            .animation(.smooth(duration: 0.2), value: model.isHoveringArtwork)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ForEach(columns) { column in
                column.sized
            }
        }
    }
}

/// Chips the mods put over the visualizer's top-left corner (timer, next
/// event...).
struct PanelChips: View {
    let model: NotchViewModel

    var body: some View {
        let context = model.modContext
        let chips = model.mods.compactMap { mod in mod.panelChips(context).map { ModSlot(id: mod.info.id, view: $0) } }
        HStack(spacing: 5) {
            ForEach(chips) { chip in
                chip.view
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(NotchStyle.content, value: chips.map(\.id))
    }
}

/// One mod's view in a slot.
struct ModSlot: Identifiable {
    let id: String
    let view: AnyView
    /// Declared width (`CoveMod.sideColumnWidth`); 0 means none declared.
    var width: CGFloat = 0

    /// The running mods' side columns, in order.
    @MainActor
    static func sideColumns(of mods: [any CoveMod], context: ModContext) -> [ModSlot] {
        mods.compactMap { mod in
            mod.sideColumn(context).map { ModSlot(id: mod.info.id, view: $0, width: mod.sideColumnWidth) }
        }
    }

    /// A side column at its declared width (the island was widened by
    /// exactly that, so it isn't squeezed and its labels don't wrap), or as
    /// before, sharing the player's room, when it declared none.
    @MainActor @ViewBuilder
    var sized: some View {
        if width > 0 {
            view.frame(width: width)
        } else {
            view
        }
    }
}

/// Makes a small, heavily blurred copy of the artwork for behind the open
/// island. Drawn scaled up, which is cheap, and the blur hides the scaling;
/// no live blur pass ever runs.
@MainActor
enum ArtworkBackdrop {
    /// One context for every backdrop: making one is costly, and Core
    /// Image contexts can be reused.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func make(from artwork: NSImage) -> NSImage? {
        guard let cgImage = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cgImage)
        let longest = max(input.extent.width, input.extent.height)
        guard longest > 0 else { return nil }
        let scale = 48 / longest
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = small.extent.integral
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 5).cropped(to: extent)
        guard let output = context.createCGImage(blurred, from: extent) else { return nil }
        return NSImage(cgImage: output, size: NSSize(width: extent.width, height: extent.height))
    }
}

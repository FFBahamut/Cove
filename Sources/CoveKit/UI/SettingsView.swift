import AppKit
import CoveCore
import SwiftUI

/// Settings window: every option in one place, with a live preview of the
/// closed capsule (lying down and standing up) and the open panel's
/// visualizer, drawn from the real audio. Mods built into this copy get a
/// switch each, plus their own options while switched on.
struct SettingsView: View {
    let model: NotchViewModel
    let settings: CoveSettings
    let registry: ModRegistry
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter
    let handler: StatusMenuHandling
    let onSettingsChange: () -> Void
    let onCheckForUpdates: () -> Void

    var body: some View {
        let bindings = Bindable(settings)
        VStack(spacing: 0) {
            SettingsPreview(model: model, spectrum: spectrum, meter: meter)
                .padding(.horizontal, 20)
                .padding(.top, 34)
                .padding(.bottom, 14)

            Form {
                Section("Visualizer") {
                    ChoiceRow(title: "Style") {
                        ForEach(VisualizerStyle.allCases, id: \.self) { style in
                            ChoiceChip(
                                label: style.displayName, symbol: style.symbolName,
                                selected: model.visualizerStyle == style
                            ) {
                                handler.chooseVisualizer(style)
                            }
                        }
                    }
                    ChoiceRow(title: "Colours") {
                        ForEach(VisualizerTheme.allCases, id: \.self) { theme in
                            ChoiceChip(
                                label: theme.displayName, swatch: theme.isDynamic ? nil : theme.stops,
                                symbol: theme.isDynamic ? "photo.fill" : nil,
                                selected: model.visualizerTheme == theme
                            ) {
                                handler.chooseTheme(theme)
                            }
                        }
                    }
                    Text(
                        "The closed capsule uses the same style and colours. Click the open panel's visualizer to switch styles."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Section("Island") {
                    ChoiceRow(title: "Background") {
                        ForEach(IslandBackground.allCases, id: \.self) { background in
                            ChoiceChip(
                                label: background.displayName, swatch: background.swatch,
                                selected: model.islandBackground == background
                            ) {
                                handler.chooseIslandBackground(background)
                            }
                        }
                    }
                    ChoiceRow(title: "Shape") {
                        ForEach(IslandStyle.allCases, id: \.self) { style in
                            ChoiceChip(label: style.displayName, selected: model.metrics.style == style) {
                                handler.chooseIslandStyle(style)
                            }
                        }
                    }
                    if model.metrics.style == .floating {
                        ChoiceRow(title: "Position") {
                            ForEach(IslandPlacement.presets.indices, id: \.self) { index in
                                let placement = IslandPlacement.presets[index]
                                ChoiceChip(
                                    label: placement.presetName ?? placement.orientationName,
                                    selected: model.metrics.placement == placement
                                ) {
                                    handler.chooseIslandPlacement(placement)
                                }
                            }
                        }
                        Text(
                            "Or drag the island anywhere by its top bar. Against the left or right edge it stands upright."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Picker("Display", selection: bindings.display) {
                        ForEach(DisplayPreference.allCases, id: \.self) { preference in
                            Text(preference.displayName).tag(preference)
                        }
                    }
                }

                Section("Music") {
                    ChoiceRow(title: "Playing capsule") {
                        ForEach(CapsuleContent.allCases, id: \.self) { content in
                            ChoiceChip(
                                label: content.displayName, symbol: content.symbolName,
                                selected: settings.capsuleContent == content
                            ) {
                                settings.capsuleContent = content
                            }
                        }
                    }
                    if settings.capsuleContent.showsLyrics {
                        if settings.lyrics {
                            Text(
                                "Lyrics need the floating island lying down, and lyrics for the track. Otherwise the capsule shows the visualizer."
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            LyricsOffWarning(
                                text:
                                    "Lyrics are turned off, so the capsule shows the visualizer. Turn on Lyrics for the capsule to show them."
                            ) {
                                settings.lyrics = true
                            }
                        }
                    }
                    ChoiceRow(title: "Open island") {
                        ForEach(PanelLayout.allCases, id: \.self) { layout in
                            ChoiceChip(label: layout.displayName, selected: settings.panelLayout == layout) {
                                settings.panelLayout = layout
                            }
                        }
                    }
                    ChoiceRow(title: "Open island size") {
                        ForEach(OpenIslandSize.allCases, id: \.self) { size in
                            ChoiceChip(label: size.displayName, selected: settings.islandSize == size) {
                                settings.islandSize = size
                            }
                        }
                    }
                    ChoiceRow(title: "Open island shows") {
                        ForEach(PanelContent.allCases, id: \.self) { content in
                            ChoiceChip(
                                label: content.displayName, symbol: content.symbolName,
                                selected: settings.panelContent == content
                            ) {
                                settings.panelContent = content
                            }
                        }
                    }
                    if settings.panelContent.showsLyrics, !settings.lyrics {
                        LyricsOffWarning(
                            text:
                                "Lyrics are turned off, so the open island shows the visualizer. Turn on Lyrics to see them there."
                        ) {
                            settings.lyrics = true
                        }
                    }
                    Picker("Pulse with the beat", selection: bindings.pulseStrength) {
                        ForEach(BeatPulse.strengths, id: \.self) { strength in
                            Text(BeatPulse.label(for: strength)).tag(strength)
                        }
                    }
                    Picker("React to", selection: bindings.reactTo) {
                        ForEach(AudioReactMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    Text(settings.reactTo.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LyricsSection(settings: settings)

                Section("Closed island") {
                    Toggle("Progress line along the capsule", isOn: bindings.capsuleProgress)
                    Toggle("Show the title when the track changes", isOn: bindings.trackTitles)
                    Picker("Hide when idle", selection: bindings.hideWhenIdle) {
                        ForEach(IdleHideTimer.choices.indices, id: \.self) { index in
                            let delay = IdleHideTimer.choices[index]
                            Text(delay == nil ? "Never" : "After \(IdleHideTimer.label(for: delay))")
                                .tag(delay ?? 0)
                        }
                    }
                    if settings.hideWhenIdle > 0 {
                        Text(
                            "With nothing playing, the island fades out after this long. Point at its spot, play something, or press ⌥N to bring it back."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                ModsSection(registry: registry)

                Section("Gentle mode") {
                    Toggle("Calmer at night (10 pm – 7 am)", isOn: bindings.calmAtNight)
                    Toggle("Save battery (lower frame rates when unplugged)", isOn: bindings.saveBattery)
                }

                Section("General") {
                    LabeledContent("Open at login") {
                        Button(settings.launchAtLogin ? "On" : "Off") { handler.toggleLaunchAtLogin() }
                    }
                    Toggle("Show in the Dock", isOn: bindings.showInDock)
                    if UpdateChecker.isConfigured {
                        Toggle("Check for updates daily", isOn: bindings.autoUpdateCheck)
                        LabeledContent("Version \(UpdateChecker.installedVersion)") {
                            Button("Check Now", action: onCheckForUpdates)
                        }
                    } else {
                        LabeledContent("Version", value: UpdateChecker.installedVersion)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 560, height: 720)
        .background(VisualEffectBlur(material: .sidebar))
        .onChange(of: settings.snapshot) { _, _ in
            onSettingsChange()
        }
    }
}

/// Settings › Lyrics: where they come from and how they look in the open
/// island.
struct LyricsSection: View {
    let settings: CoveSettings

    var body: some View {
        let bindings = Bindable(settings)
        Section("Lyrics") {
            Toggle("Lyrics", isOn: bindings.lyrics)
            if settings.lyrics {
                Text(
                    "Synced lyrics come from LRCLIB (lrclib.net); only the title, artist, album and length are sent. With Apple Music, its own lyrics are used when LRCLIB has none."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                ChoiceRow(title: "Open island lyrics") {
                    ForEach(LyricLayout.allCases, id: \.self) { layout in
                        ChoiceChip(
                            label: layout.displayName, symbol: layout.symbolName,
                            selected: settings.lyricLayout == layout
                        ) {
                            settings.lyricLayout = layout
                        }
                    }
                }
                Text(
                    settings.lyricLayout == .scrolling
                        ? "The lines before and after stay in view and the sheet glides on. Click a line to jump there (Spotify, Music, or any app the Now Playing reader can control)."
                        : "The sung line with the next one under it."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Picker("Light up", selection: bindings.lyricSweep) {
                    ForEach(LyricSweep.allCases, id: \.self) { sweep in
                        Text(sweep.displayName).tag(sweep)
                    }
                }
                Picker("Text size", selection: bindings.lyricTextSize) {
                    ForEach(LyricTextSize.allCases, id: \.self) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                Picker("Line position", selection: bindings.lyricAlignment) {
                    ForEach(LyricAlignment.allCases, id: \.self) { alignment in
                        Text(alignment.displayName).tag(alignment)
                    }
                }
                Toggle("Colour from the artwork", isOn: bindings.lyricsFromArtwork)
                Toggle("Show translations under the line", isOn: bindings.showTranslations)
                LabeledContent("Timing") {
                    Stepper(
                        LyricsTiming.label(settings.lyricsTiming),
                        value: Binding(
                            get: { settings.lyricsTiming },
                            set: { settings.lyricsTiming = LyricsTiming.clamped($0) }),
                        in: LyricsTiming.range, step: LyricsTiming.step
                    )
                    .monospacedDigit()
                }
                Text(
                    "For every song. One song off? Nudge just that one from the menu bar icon › Lyrics Timing for This Song. Size, position and Word by Word apply to the open island; the capsule keeps its one small line."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// One row per mod built into this copy: a switch, what it does, the
/// permissions it may ask for, and its own options while it's on. Without
/// any mods it says how to add them.
struct ModsSection: View {
    let registry: ModRegistry

    var body: some View {
        Section {
            if registry.all.isEmpty {
                Text(
                    "This copy of Cove is music only. Mods (System Monitor, Shelf, Alerts, Timer, Calendar) are added when building: ./build_app.sh --with shelf,timer"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            } else {
                ForEach(registry.all.indices, id: \.self) { index in
                    ModRow(registry: registry, mod: registry.all[index])
                }
            }
        } header: {
            Text("Mods")
        } footer: {
            if !registry.all.isEmpty {
                Text(
                    "Switched-off mods don't run at all. Other mods can be built in with ./build_app.sh --with <names>."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ModRow: View {
    let registry: ModRegistry
    let mod: any CoveMod

    var body: some View {
        let info = mod.info
        let enabled = registry.runningIDs.contains(info.id)
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { enabled }, set: { registry.setEnabled($0, for: mod) })) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: info.symbol)
                        .frame(width: 18)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.name)
                        Text(info.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !info.permissions.isEmpty {
                            Text("Uses: " + info.permissions.map(\.displayName).joined(separator: ", "))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            if enabled, let options = mod.settingsView() {
                options
                    .padding(.leading, 26)
            }
        }
        .padding(.vertical, 2)
    }
}

/// The capsule (both ways round) and a slice of the open panel, live.
struct SettingsPreview: View {
    let model: NotchViewModel
    let spectrum: SpectrumFrame
    let meter: FrameRateMeter

    var body: some View {
        let surface = model.islandBackground.surface(expanded: false, artwork: model.artworkPalette)
        let openSurface = model.islandBackground.surface(expanded: true, artwork: model.artworkPalette)
        HStack(alignment: .center, spacing: 18) {
            VStack(spacing: 14) {
                capsule(
                    surface: surface,
                    size: CGSize(width: NotchMetrics.floatingActivityWidth, height: NotchMetrics.floatingHeight),
                    vertical: false)
                ZStack {
                    PillChrome(
                        surface: openSurface,
                        shape: NotchPillShape(topRadius: 18, bottomRadius: 18, flare: 0),
                        notchMergeStop: nil, shadowOpacity: 0.3)
                    VisualizerSurface(
                        spectrum: spectrum, meter: nil, style: model.visualizerStyle,
                        palette: model.visualizerPalette, frameRate: model.renderRate,
                        beatScale: model.motionScale
                    )
                    .opacity(model.visualizerIntensity)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .frame(width: 380, height: 92)
            }
            capsule(surface: surface, size: CGSize(width: NotchMetrics.floatingHeight, height: 140), vertical: true)
        }
        .frame(maxWidth: .infinity)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live preview of the island")
    }

    private func capsule(surface: IslandSurface, size: CGSize, vertical: Bool) -> some View {
        let radius = min(size.width, size.height) / 2
        let artwork = model.nowPlayingArtwork ?? model.nowPlayingSourceIcon
        return ZStack {
            PillChrome(
                surface: surface, shape: NotchPillShape(topRadius: radius, bottomRadius: radius, flare: 0),
                notchMergeStop: nil, shadowOpacity: 0.3)
            let layout = vertical ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                CompactVisualizerView(
                    spectrum: spectrum, meter: meter, style: model.visualizerStyle,
                    theme: model.visualizerPalette, frameRate: model.renderRate,
                    beatScale: model.motionScale, vertical: vertical
                )
                .padding(vertical ? .horizontal : .vertical, 5)
                .opacity(model.visualizerIntensity)
            }
            .padding(vertical ? .top : .leading, 6)
            .padding(vertical ? .bottom : .trailing, 12)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Label on the left, wrapping chips on the right.
struct ChoiceRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            ChipFlow(spacing: 6) {
                content()
            }
        }
        .padding(.vertical, 2)
    }
}

/// A selectable chip: optional SF Symbol or colour swatch, then the name.
/// Red note under a lyrics choice while Lyrics is off, with a button that
/// turns it on.
struct LyricsOffWarning: View {
    let text: String
    let turnOn: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Turn On Lyrics", action: turnOn)
                .controlSize(.small)
        }
        .font(.caption)
        .foregroundStyle(.red)
        .accessibilityElement(children: .combine)
    }
}

struct ChoiceChip: View {
    let label: String
    var swatch: [RGBAColor]? = nil
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let swatch, !swatch.isEmpty {
                    let colors = swatch.map(\.color)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: colors.count == 1 ? colors + colors : colors,
                                startPoint: .leading, endPoint: .trailing)
                        )
                        .frame(width: 16, height: 9)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(label)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(selected ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.07))
            )
            .foregroundStyle(selected ? Color.white : Color.primary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Lays chips out left to right, wrapping onto new rows.
struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 480
        let rows = arrange(subviews, width: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for row in rows {
            for (index, x) in zip(row.indices, row.xs) {
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y),
                    proposal: .unspecified)
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var xs: [CGFloat] = []
        var y: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        var x: CGFloat = 0
        var y: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += row.height + spacing
                rows.append(row)
                row = Row(y: y)
                x = 0
            }
            row.indices.append(index)
            row.xs.append(x)
            row.height = max(row.height, size.height)
            x += size.width + spacing
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

/// Owns the Settings window.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let refreshTimer = MainRunLoopTimer()
    /// Every second while open (picks up permission changes).
    var onRefresh: (() -> Void)?
    /// The window opened (true) or closed (false).
    var onVisibilityChange: ((Bool) -> Void)?

    var isVisible: Bool { window?.isVisible ?? false }

    func show(content: @autoclosure () -> SettingsView) {
        onRefresh?()
        if window == nil {
            let hosting = NSHostingView(rootView: content())
            let newWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            newWindow.title = "Cove Settings"
            newWindow.titlebarAppearsTransparent = true
            newWindow.isReleasedWhenClosed = false
            newWindow.contentView = hosting
            newWindow.center()
            newWindow.setFrameAutosaveName("CoveSettings")
            newWindow.delegate = self
            window = newWindow
        }
        // See PermissionsWindowController: activation is cooperative.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        onVisibilityChange?(true)
        refreshTimer.schedule(interval: 1.0, tolerance: 0.2) { [weak self] in
            self?.onRefresh?()
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer.invalidate()
        onVisibilityChange?(false)
    }
}

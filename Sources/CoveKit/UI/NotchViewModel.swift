import AppKit
import CoveCore
import Foundation
import Observation

/// Callbacks from the SwiftUI layer back into the coordinator.
@MainActor
struct NotchActions {
    var sendMediaCommand: @MainActor (MediaCommand) -> Void = { _ in }
    var openPermissions: @MainActor () -> Void = {}
    /// A mod card or the artwork changed frame (panel-local coordinates).
    var layoutFramesChanged: @MainActor () -> Void = {}
    /// Visualizer clicked -> next style.
    var cycleVisualizer: @MainActor () -> Void = {}
    var selectVisualizer: @MainActor (VisualizerStyle) -> Void = { _ in }
    var selectTheme: @MainActor (VisualizerTheme) -> Void = { _ in }
    /// Click-drag swipe on the Now Playing area -> next / previous track.
    var skip: @MainActor (SkipDirection) -> Void = { _ in }
    /// Tap / drag on the progress bar -> jump to this position (seconds).
    var seek: @MainActor (Double) -> Void = { _ in }
    /// The top bar is being dragged: start or continue moving the island
    /// (the coordinator reads the pointer itself).
    var dragIsland: @MainActor () -> Void = {}
    /// The drag ended (the mouse-up monitor also ends it, whichever is first).
    var endIslandDrag: @MainActor () -> Void = {}
    /// Volume slider on the artwork (0...1).
    var setVolume: @MainActor (Float) -> Void = { _ in }
    /// The capsule moved on to another lyric line (nil: between lines), so
    /// the coordinator can stretch it to fit.
    var capsuleLyricLine: @MainActor (String?) -> Void = { _ in }
}

/// Scroll-for-volume just changed the output volume - drives the level chip.
struct VolumeFeedback: Equatable {
    let level: Float
    let serial: Int
}

/// A skip just happened (swipe or button) - drives the brief arrow chip.
struct SkipFeedback: Equatable {
    let direction: SkipDirection
    /// Increments per skip so two skips in the same direction still animate.
    let serial: Int
}

/// Low-frequency, observable UI state. High-frequency spectrum data lives in
/// the non-observable `SpectrumFrame` so 60 Hz updates never invalidate views.
@MainActor
@Observable
final class NotchViewModel {
    var state: NotchState = .dormant
    var metrics = NotchMetrics(notchSize: NotchGeometry.islandSize, hasHardwareNotch: false)
    var captureStatus: AudioCaptureStatus = .idle
    var isTestSignalEnabled = false
    var isAudioActive = false

    // Visualizer
    var visualizerStyle: VisualizerStyle = .bars
    var visualizerTheme: VisualizerTheme = .aurora
    /// Render clock rate from the pacer (fps; 0 = paused).
    var renderRate: Double = 0
    /// Detected tempo (0 = unknown).
    var tempo = 0
    /// Palette extracted from the current artwork (Album Art theme).
    var artworkPalette: VisualizerPalette?
    /// Island background theme; separate from the visualizer colours.
    var islandBackground: IslandBackground = .midnight
    /// Battery / Low Power Mode lowers the frame-rate caps.
    var powerProfile: PowerProfile = .normal
    /// Last swipe / skip, for the arrow chip.
    var skipFeedback: SkipFeedback?
    /// Last scroll-for-volume change, for the level chip.
    var volumeFeedback: VolumeFeedback?
    /// The current source supports seeking (Spotify / Music via AppleScript).
    var canSeek = false

    // Closed island extras
    /// Alert / volume / brightness banner the closed island is showing.
    var banner: IslandBanner?
    /// Changes with every banner update (drives the level-bar animation).
    var bannerSerial = 0
    /// Thin progress line along the capsule's edge.
    var showsCapsuleProgress = true
    /// Scroll the new track's title through the capsule for a moment.
    var showsTrackTitle = true

    // Music
    /// What the playing capsule shows (Settings › Music).
    var capsuleContent: CapsuleContent = .albumVisualizer
    /// Open island: immersive (big artwork) or classic.
    var panelLayout: PanelLayout = .immersive
    /// Open island: lyrics, the visualizer, or both.
    var panelContent: PanelContent = .lyricsVisualizer
    /// How much the island breathes with the beat (0 = off).
    var pulseStrength: Float = 1
    /// Lyrics for the current track (nil: off, loading, or none found).
    var lyrics: Lyrics?
    var lyricsEnabled = true
    // Settings › Lyrics
    var lyricLayout: LyricLayout = .lineAndNext
    var lyricAlignment: LyricAlignment = .automatic
    var lyricTextSize: LyricTextSize = .standard
    var lyricSweep: LyricSweep = .smooth
    var lyricsFromArtwork = true
    var showsTranslations = true
    /// Seconds the lyrics run ahead of the track (global timing plus this
    /// song's nudge; negative: behind).
    var lyricsOffset: Double = 0
    /// Smoothed track position for the lyrics (see `PlaybackClock`). Not
    /// observed: the lyric views read it on every tick.
    @ObservationIgnored var playbackClock = PlaybackClock()
    /// The idle island has faded out (Settings › Hide when idle).
    var isIdleHidden = false
    /// Icon of the app the audio is coming from, when that isn't the Now
    /// Playing source (a video in a browser while Music is paused...).
    var audioSourceIcon: NSImage?
    /// Large artwork for the immersive panel, and a blurred copy behind it.
    var largeArtwork: NSImage?
    var artworkBackdrop: NSImage?
    /// Pointer over the artwork: show the transport and volume controls.
    var isHoveringArtwork = false
    /// Output volume, followed live while the island is open (0 when muted,
    /// nil: the device has no software volume).
    var outputVolume: Float?

    /// Mods that are switched on (slots ask them for views).
    var mods: [any CoveMod] = []

    // Gentle mode
    /// Multiplies the beat pulse (and the glow riding on it): 1, or less at
    /// night with "Calmer at night" on.
    var motionScale: Float = 1
    /// Overall visualizer opacity (dimmer at night).
    var visualizerIntensity: Double = 1

    /// The colours every renderer uses: the theme's, or the artwork's when
    /// the Album Art theme is selected and artwork is known.
    var visualizerPalette: VisualizerPalette {
        if visualizerTheme.isDynamic, let artworkPalette { return artworkPalette }
        return visualizerTheme.palette
    }

    // Now Playing
    var nowPlaying: NowPlayingInfo?
    var nowPlayingArtwork: NSImage?
    var nowPlayingSourceIcon: NSImage?
    /// Seconds until the next Now Playing refresh (progress-bar easing).
    var nowPlayingRefreshInterval: TimeInterval = 1.5

    // Debug overlay
    var showsDebugOverlay = false
    /// Notch bounding box in panel-local, top-left-origin coordinates.
    var debugNotchRect: CGRect = .zero
    var debugText = ""

    @ObservationIgnored var actions = NotchActions()

    /// Panel-local frame of a mod's card while visible. Not observed: it
    /// changes on every frame while the springs run.
    @ObservationIgnored var cardFrame: CGRect?
    /// Panel-local frame of the artwork that shows controls on hover.
    @ObservationIgnored var artworkFrame: CGRect?
    /// Panel-local frame of the controls shown on artwork hover.
    @ObservationIgnored var hoverControlsFrame: CGRect?
    /// Panel-local frame of the Now Playing + visualizer column (swipe area).
    @ObservationIgnored var mediaFrame: CGRect?

    /// Lyric colours: the cover's, or the theme's when there's no artwork.
    var lyricTint: LyricTint {
        guard lyricsFromArtwork else { return .plain }
        let palette = artworkPalette ?? visualizerPalette
        if let cached = tintCache, cached.palette == palette { return cached.tint }
        let tint = LyricTint(palette: palette)
        tintCache = (palette, tint)
        return tint
    }
    /// Lyric lines redraw up to 30 times a second; the tint only changes
    /// with the artwork or theme.
    @ObservationIgnored private var tintCache: (palette: VisualizerPalette, tint: LyricTint)?

    /// What the open island shows after falling back for missing lyrics.
    var resolvedPanelContent: PanelContent {
        panelContent.resolved(hasLyrics: lyricsEnabled && lyrics != nil)
    }

    /// The capsule content after falling back for space and missing lyrics.
    var resolvedCapsuleContent: CapsuleContent {
        capsuleContent.resolved(
            floating: metrics.style == .floating, vertical: metrics.isVerticalCapsule,
            hasLyrics: lyricsEnabled && lyrics != nil)
    }

    /// What the mods' slot views get to know.
    var modContext: ModContext {
        ModContext(metrics: metrics, state: state, palette: visualizerPalette, isAudioActive: isAudioActive)
    }

    /// Artwork for the capsule: the track's, unless the sound comes from
    /// another app (then that app's icon).
    var capsuleArtwork: NSImage? {
        audioSourceIcon ?? nowPlayingArtwork ?? nowPlayingSourceIcon
    }

    var sourceLabel: String {
        if isTestSignalEnabled { return "Simulated" }
        switch captureStatus {
        case .running:
            guard isAudioActive else { return "Listening" }
            return tempo > 0 ? "Live · \(tempo) BPM" : "Live"
        case .starting: return "Starting…"
        case .permissionDenied: return "No Permission"
        case .failed: return "Audio Off"
        case .idle: return "Idle"
        case .standby: return "Standby"
        }
    }

    /// Standby is healthy: capture is merely parked until audio starts.
    var sourceIsHealthy: Bool {
        isTestSignalEnabled || captureStatus == .running || captureStatus == .standby
    }
}

/// Counts frames produced by the TimelineView render clock (debug overlay).
@MainActor
final class FrameRateMeter {
    private var framesInWindow = 0
    private var windowStart: TimeInterval = 0
    private var lastFrame: TimeInterval = 0
    private var measured: Double = 0

    func markFrame(at date: Date) {
        let t = date.timeIntervalSinceReferenceDate
        if windowStart == 0 { windowStart = t }
        framesInWindow += 1
        lastFrame = t
        let elapsed = t - windowStart
        if elapsed >= 1 {
            measured = Double(framesInWindow) / elapsed
            framesInWindow = 0
            windowStart = t
        }
    }

    /// Frames per second; 0 when the clock has been paused for > 1 s.
    func framesPerSecond(now: Date = Date()) -> Double {
        now.timeIntervalSinceReferenceDate - lastFrame > 1 ? 0 : measured
    }
}

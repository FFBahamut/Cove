# Architecture

A short tour of how Cove fits together. For building and testing, see
[CONTRIBUTING.md](../CONTRIBUTING.md); for writing a mod, see
[Mods/README.md](../Mods/README.md).

## Targets

| Target | Folder | What it does |
| --- | --- | --- |
| **CCove** | `Sources/CCove` | A tiny C shim: acquire/release atomics for the lock-free ring buffer, and Mach / libproc calls Swift can't import directly. Allocation-free and lock-free, so it's safe on the audio thread. |
| **CoveCore** | `Sources/CoveCore` | All the logic that doesn't need AppKit, and the part that's unit tested: FFT analysis, beat detection, level dynamics, the ring buffer, render pacing, the island state machine, notch and placement geometry, lyrics parsing and timing, Now Playing parsing and source priority, settings values. It builds on Linux too (Accelerate is used only when present). |
| **CoveKit** | `Sources/CoveKit` | The app: AppKit, SwiftUI, Core Audio, ScreenCaptureKit and Metal. It holds audio capture, the notch window, the views, the menu, settings, services (Now Playing, lyrics, updates, permissions), and the mod kit (`App/ModKit.swift`). |
| **Cove** | `Sources/Cove` | The executable: `main.swift` registers the mods that were built in and starts `CoveLauncher`. |
| **CoveMod\<Name\>** | `Mods/<Name>/Sources/CoveMod<Name>` | One optional mod (Monitor, Shelf, Alerts, Timer, Calendar), built on CoveKit. It's compiled only when asked for (`--with` / `COVE_MODS`). |
| **CoveMod\<Name\>Core** | `Mods/<Name>/Sources/CoveMod<Name>Core` | A mod's testable logic, depending on CoveCore only. Optional. |
| **CoveTests**, **CoveMod\<Name\>Tests** | `Tests/CoveTests`, `Mods/<Name>/Tests/…` | Swift Testing suites. |
| *Now Playing reader* | `Helpers/NowPlaying` | Not a SwiftPM target: a C library plus a Perl loader that `build_app.sh` builds into the app bundle. `/usr/bin/perl` loads it to read the system Now Playing on macOS 15.4+. |

```mermaid
graph LR
    CCove --> CoveCore
    CoveCore --> CoveKit
    CoveKit --> Cove
    CoveCore --> ModCore["CoveMod&lt;Name&gt;Core (optional)"]
    ModCore --> Mod["CoveMod&lt;Name&gt;"]
    CoveKit --> Mod
    Mod -. "only with --with" .-> Cove
```

## Audio pipeline

The visualizer and the beat pulse come from system audio. The capture
callback runs on a real-time thread, which never locks or allocates. It only
writes samples into a lock-free single-producer, single-consumer ring buffer.
Everything after that runs on the main actor, on a timer that `RenderPacer`
sets.

```mermaid
flowchart LR
    subgraph RT["Real-time audio thread"]
        TAP["CoreAudioTapCapture<br/>(Core Audio tap, macOS 14.2+)"]
        SCK["SystemAudioCapture<br/>(ScreenCaptureKit, 14.0–14.1)"]
        RS["LinearResampler<br/>to 48 kHz"]
        TAP --> RS
    end
    RS --> RING[("SPSCRingBuffer<br/>lock-free, CCove atomics")]
    SCK --> RING
    subgraph MAIN["Main actor: AudioPipeline.tick"]
        GATE["ActivityGate<br/>RMS only, 8 Hz probe"]
        FFT["SpectrumAnalyzer<br/>512-point vDSP FFT,<br/>log-spaced bands"]
        DYN["LevelDynamics<br/>per-song floor, auto-gain"]
        BEAT["BeatDetector<br/>pulse + tempo"]
        FRAME["SpectrumFrame"]
        GATE -- "sound" --> FFT --> DYN --> FRAME
        FFT --> BEAT --> FRAME
    end
    RING --> GATE
    FRAME --> METAL["MetalVisualizer<br/>(open island, ≤ 2 draw calls)"]
    FRAME --> CANVAS["Canvas views<br/>(capsule bars; Metal fallback)"]
    FRAME --> LYR["Lyric pulse,<br/>capsule swell"]
    PACER["RenderPacer<br/>0 / 30 / 60 fps,<br/>lower on battery"] -. "tick rate" .-> MAIN
    STANDBY["CaptureStandbyPolicy<br/>tap removed after 20 s silence"] -. "stop / start" .-> TAP
    OUT["OutputActivityMonitor<br/>+ player 'playing' notices"] -. "wake" .-> STANDBY
```

- **Closed and silent:** no FFT and no drawing. The gate checks the level
  8 times a second. After 20 s of silence the tap is removed entirely, and a
  Core Audio listener (or Spotify / Music announcing "playing") brings it
  back.
- **Frame rates:** at most 60 fps with the island open and 30 for the
  capsule. On battery that drops to 40 / 20, and in Low Power Mode to
  30 / 15 (`RenderPacer`).
- **No permission?** The menu's *Simulated Test Signal* feeds a
  `TestSignalGenerator` into the same ring buffer, so the drawing can be
  checked on its own.

## Island state machine

`NotchStateMachine` (CoveCore) turns raw signals into one of four states.
Each signal is debounced with separate rise and fall delays, so a pointer
resting on the edge or a short gap in the music doesn't make the island
flap. `NotchSession` wraps the machine together with the geometry and the
pointer. `AppCoordinator` feeds it events and applies each change to the
window.

```mermaid
stateDiagram-v2
    [*] --> Dormant
    Dormant --> AmbientPulse: audio (debounced)<br/>or shelf has items
    AmbientPulse --> Dormant: silence (debounced)
    Dormant --> HoverTelemetry: pointer in hot zone<br/>or Option-N
    AmbientPulse --> HoverTelemetry: pointer in hot zone<br/>or Option-N
    HoverTelemetry --> AmbientPulse: pointer leaves,<br/>still playing
    HoverTelemetry --> Dormant: pointer leaves,<br/>nothing playing
    HoverTelemetry --> ActiveShelf: drag near the top,<br/>shelf opened,<br/>or shelf has items
    Dormant --> ActiveShelf: file drag near the top
    ActiveShelf --> HoverTelemetry: drag ends / shelf closed
    ActiveShelf --> Dormant: drag ends, nothing else
```

| State | Shows |
| --- | --- |
| **Dormant** | Nothing beyond the notch (or the resting capsule); render loop and FFT paused |
| **Ambient Pulse** | The playing capsule: cover, compact visualizer or lyric line |
| **Hover Telemetry** | The open island: player, lyrics / visualizer, mod chips and buttons |
| **Active Drop Shelf** | The open island with the shelf tray (Shelf mod) |

The rule is in `NotchStateMachine.resolve`. A drag, an opened shelf, or
hovering with items on the shelf gives *Active Drop Shelf*. Otherwise
hovering or Option-N gives *Hover Telemetry*. Otherwise audio (or staged
shelf items) gives *Ambient Pulse*. Anything else is *Dormant*. Separate
timers hide the island when idle (`IdleHideTimer`) and put it in standby.

## The notch window

```mermaid
flowchart TB
    SCREEN["NSScreen<br/>(safe-area inset, auxiliary areas)"] --> SGP["ScreenGeometryProvider"]
    SGP --> GEO["NotchGeometry<br/>notch rect, or a top-centre slot<br/>on displays without a notch"]
    PREF["Settings: shape, position,<br/>display"] --> PLACE["IslandPlacement / NotchMetrics<br/>floating or attached, presets,<br/>upright at side edges"]
    GEO --> PLACE
    PLACE --> CTRL["NotchPanelController"]
    CTRL --> PANEL["NotchPanel<br/>borderless, non-activating NSPanel<br/>one level above the status bar,<br/>on all Spaces and over full screen"]
    PANEL --> HOST["NotchHostingView<br/>SwiftUI: NotchRootView → PillView,<br/>MusicViews, MetalVisualizer"]
    MON["InteractionMonitor<br/>global + local mouse monitors"] --> SESSION["NotchSession"]
    HK["HotKeyManager<br/>Option-N (Carbon hot key)"] --> SESSION
    SESSION --> CTRL
    CTRL -- "ignoresMouseEvents<br/>outside the content" --> PANEL
```

- The panel never takes focus, and it lets clicks pass through everywhere
  except over the visible island, so it doesn't get in the way of the menu
  bar.
- The pointer is tracked with NSEvent mouse monitors, and Option-N is a
  Carbon hot key. Neither needs Accessibility.
- Display choice (*Automatic*, *Main Display*, *Follow the Mouse*) and the
  geometry rules are in CoveCore and unit tested
  (`NotchGeometryTests`, `IslandPlacementTests`).

## Mod system

Mods are chosen **at build time**. A mod that isn't built in isn't compiled,
so the app carries none of its code, permissions or usage strings.

```mermaid
flowchart LR
    WITH["./build_app.sh --with shelf,timer"] -- "COVE_MODS=shelf,timer" --> PKG["Package.swift<br/>adds CoveModShelf(+Core),<br/>CoveModTimer(+Core)"]
    PKG --> MAIN["Sources/Cove/main.swift<br/>#if canImport(CoveModShelf)<br/>mods.append(ShelfMod())"]
    MAIN --> LAUNCH["CoveLauncher.run(mods:)"]
    LAUNCH --> REG["ModRegistry<br/>on/off per mod (Settings › Mods)"]
    REG --> COORD["AppCoordinator<br/>(implements ModHost)"]
    COORD -- "start(host:) / stop()" --> MOD["CoveMod"]
    MOD -- "slots: capsuleBadge, panelChips,<br/>headerButton, sideColumn, tray,<br/>card, settingsView, menuItems" --> UI["Island views, menu,<br/>Settings"]
    COORD -- "hooks: islandStateChanged,<br/>pointerMoved, drops, …" --> MOD
    MOD -- "host.post(banner),<br/>revealIsland(), toggleTray(), …" --> COORD
```

- `CoveMod` is a `@MainActor` protocol. Every slot and hook has a default,
  so a mod implements only what it uses. Making the mod `@Observable` makes
  the island redraw when its state changes.
- A switched-off mod is stopped and doesn't run at all.
- `build_app.sh` also adds per-mod bundle entries, for example the Calendar
  usage string and entitlement, only when that mod is built in.
- **Known limitation:** `main.swift` takes a mod in when `canImport` finds
  its module. SwiftPM keeps every module it has built in one place, so a
  build with *fewer* mods than an earlier one in the same build folder would
  reference mods it doesn't link, and fail with "symbol(s) not found".
  `build_app.sh` therefore builds each mod selection in its own folder
  (`.build-mods/music`, `.build-mods/shelf+timer`, …), and `verify.sh` builds
  Cove Music alone in `.build-mods/music`. If you run `swift build` by hand,
  switching to fewer mods, clear `.build` first. The planned fix is for
  `Package.swift` to define a flag for each mod that's switched on, and for
  `main.swift` to check that flag instead of `canImport`.

The full API (slots, hooks, the host, shared styles) is in
[Mods/README.md](../Mods/README.md).

## Now Playing and lyrics

```mermaid
flowchart LR
    READER["Now Playing reader<br/>(perl + C, macOS 15.4+)"] --> NPS["NowPlayingService"]
    MR["MediaRemote<br/>(older macOS)"] --> NPS
    AS["AppleScript<br/>Spotify, Music, browsers"] --> NPS
    CA["Core Audio: which apps<br/>are making sound"] --> NPS
    NPS -- "source priority:<br/>music > video > tabs > apps > calls > system" --> TRACK["Current track,<br/>artwork, palette"]
    TRACK --> LS["LyricsService<br/>LRCLIB, then Music's lyrics"]
    LS --> CLOCK["PlaybackClock<br/>smoothed position"]
    CLOCK --> VIEWS["Lyric views<br/>(capsule and open island)"]
```

Polling runs only while something plays or the island is open. Spotify and
Music push their changes, and otherwise the poll interval is 1.5 to 5 s.
Lyrics are fetched once per track and cached for the session, with
`Retry-After` respected.

<p align="center">
  <a href="https://ffbahamut.github.io/Cove/"><img src="docs/images/logo.png" width="128" alt="Cove app icon: a gradient C with a sound wave"></a>
</p>

<h1 align="center">Cove</h1>

<p align="center">
  <strong>A music island for the Mac's menu bar: cover art, a live Metal visualizer, and synced lyrics under the menu bar or the notch.</strong>
</p>

<p align="center">
  <a href="https://ffbahamut.github.io/Cove/"><strong>Website</strong></a> · <a href="https://github.com/FFBahamut/Cove/releases/latest"><strong>Download the latest release</strong></a>
</p>

<p align="center">
  <a href="#requirements"><img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+"></a>
  <a href="https://www.swift.org"><img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
  <a href="https://github.com/FFBahamut/Cove/actions/workflows/macos.yml"><img src="https://github.com/FFBahamut/Cove/actions/workflows/macos.yml/badge.svg" alt="CI"></a>
</p>

<p align="center">
  <a href="https://ffbahamut.github.io/Cove/"><img src="docs/images/readme/banner.svg" width="100%" alt="The Cove island open under the notch: cover art, a lyric line filling in, and a live visualizer. Demo track and lyrics."></a>
</p>

## What it is

Cove floats a small capsule just below the menu bar or attaches it to the MacBook notch. While audio plays, the capsule displays cover art, a live audio visualizer, synced lyrics, and a subtle pulse on the beat. Hover over it or press **Option-N** to open the full player.

<p align="center">
  <img src="docs/images/readme/feature-visualizer.svg" width="49%" alt="Live Metal visualizer: Bars, Mirror, Wave or LED Meter, in eight colour themes, one of them taken from the album art.">
  <img src="docs/images/readme/feature-lyrics.svg" width="49%" alt="Synced lyrics: from LRCLIB, lit line by line. Adjust the timing for any song. Falls back to Apple Music lyrics.">
  <br>
  <img src="docs/images/readme/feature-island.svg" width="49%" alt="At the notch or floating: four capsule modes. Opens Immersive or Classic, Large or Standard. Drag it to a side edge to stand it up.">
  <img src="docs/images/readme/feature-mods.svg" width="49%" alt="Optional mods: Monitor, Shelf, Alerts, Timer and Calendar. Build in only the ones you want.">
</p>

**Cove Music** is the core app. Optional extras (Monitor, Shelf, Alerts, Timer, Calendar) live in [`Mods/`](Mods) and are compiled in only if you pass `--with` when building.

## Features

- **Four closed capsule modes:** Album + Visualizer, Visualizer, Lyrics, and Album + Lyrics. Lyrics in the closed capsule require the floating horizontal shape (attached or upright side-edge placements show the visualizer).
- **Open island:** *Immersive* (large artwork over a blurred colour wash) or *Classic* layout, in *Large* (new-install default) or *Standard* size, displaying Lyrics + Visualizer, Lyrics, or Visualizer alone.
- **Synced lyrics:** Fetched from [LRCLIB](https://lrclib.net) with smooth word/line sweeps, album-art colours, scrolling sheet, translation lines, and per-song timing adjustment. Falls back to Apple Music's own plain lyrics when Music is playing and LRCLIB has no match.
- **Metal visualizer:** Bars, Mirror, Wave, and LED Meter in 8 colour themes (`Aurora`, `Sunset`, `Neon`, `Ocean`, `Ember`, `Prism`, `Mono`, and dynamic `Album Art`).
- **Seven island backgrounds:** `Midnight`, `Glass`, `Metallic`, `Chrome`, `Graphite`, `Aurora`, and `Album`.
- **Track sources:** Spotify, Apple Music, and media tabs in Safari, Chrome, Arc, Brave, Edge, and Vivaldi. System audio capture listens to local output, so the visualizer reacts to any audio.
- **Idle & battery conscious:** Pauses rendering when closed and silent, releases the audio tap after 20 s of silence (`CaptureStandbyPolicy`), and hides when idle after 5 s by default (configurable).
- **Placement:** Attached to the notch or floating anywhere on your chosen display (*Automatic*, *Main Display*, or *Follow the Mouse*); dragging against a left or right screen edge stands the capsule upright.

## Screenshots

<!-- Capture screenshots on a Mac with music playing and save them in docs/images/:
![Closed capsule playing a song with album art and visualizer](docs/images/collapsed-pill.png)
![Open immersive island showing synced lyrics over the live visualizer](docs/images/open-island.png)
![Closed capsule and scrolling lyrics view](docs/images/lyrics.png)
![Four Metal visualizer styles: Bars, Mirror, Wave, and LED Meter](docs/images/visualizer-styles.png)
![Short demo showing capsule pulsing, hover expand, and collapse](docs/images/demo.gif)
-->

> **Screenshots pending:** Screenshot placeholders (`docs/images/collapsed-pill.png`, `docs/images/open-island.png`, `docs/images/lyrics.png`, `docs/images/visualizer-styles.png`, `docs/images/demo.gif`) are ready in `docs/images/` once captured on a real Mac.

## Requirements

- macOS 14 Sonoma or later (Apple Silicon or Intel).
- **System Audio Recording** for the visualizer requires macOS 14.2 or later; macOS 14.0 and 14.1 use Screen Recording (`ScreenCaptureKit`) instead.
- Building from source requires Swift 6 (Xcode 16+ or macOS Command Line Tools; universal builds require full Xcode). No third-party Swift dependencies.

> **Tested on macOS 27.2.1 (Apple Silicon) only.** CI runs tests and builds on `macos-15` (Apple Silicon) and `macos-15-intel` (Intel); macOS 14 and other macOS versions are supported in code but haven't been verified by hand on physical hardware.

## Install

| You want | Download / Method | Mods included |
| --- | --- | --- |
| Just Cove Music | `Cove-<version>.zip` from [Releases](https://github.com/FFBahamut/Cove/releases) | None |
| Cove with optional mods | Clone and build with `./build_app.sh --with ...` | Your choice |

1. Download `Cove-<version>.zip` from the [Releases page](https://github.com/FFBahamut/Cove/releases).
2. Double-click the zip if your browser didn't extract it, then drag **Cove.app** to **Applications**.
3. Open Cove the first time:
   - **macOS 14:** Right-click (or Control-click) `Cove.app`, choose **Open**, then confirm **Open**.
   - **macOS 15 and later:** Double-click `Cove.app`, dismiss the Gatekeeper notice, then open **System Settings › Privacy & Security** and click **Open Anyway**.
4. If macOS reports **"Cove is damaged and can't be opened"**, clear the quarantine attribute in Terminal and open it again:

   ```zsh
   xattr -dr com.apple.quarantine /Applications/Cove.app
   ```

> **Note:** Prebuilt release downloads are ad-hoc signed and not Apple-notarized (hence the first-launch step above). Release zips are produced by [`.github/workflows/release.yml`](.github/workflows/release.yml) and haven't been tested from a public release download yet.

### With mods

```zsh
git clone https://github.com/FFBahamut/Cove.git
cd Cove
./build_app.sh --with monitor,timer
open dist/Cove.app
```

Run `./build_app.sh --list` to list available mods, or `--with all` to include every mod in [`Mods/`](Mods).

## Permissions

Cove requests each permission only when its feature is used (`com.cove.app`):

| Permission | Used for | How to grant | Reset command | If declined |
| --- | --- | --- | --- | --- |
| **System Audio Recording** (macOS 14.2+) | Visualizer and beat pulse via Core Audio tap (processed locally, never recorded or sent) | Click **Allow** when prompted, or enable Cove under **System Settings › Privacy & Security › Screen & System Audio Recording › System Audio Recording Only** | `tccutil reset AudioCapture com.cove.app` | Visualizer stays idle ("No Permission"); menu offers **Simulated Test Signal** |
| **Screen Recording** (macOS 14.0–14.1) | Same audio capture via `ScreenCaptureKit` (no screen video is recorded or stored) | **System Settings › Privacy & Security › Screen Recording** | `tccutil reset ScreenCapture com.cove.app` | Same as above |
| **Automation** | Track metadata, Apple Music lyrics, and transport controls for Spotify, Music, and supported browsers when the helper can't read Now Playing | Click **Allow** when prompted, or enable under **System Settings › Privacy & Security › Automation › Cove** | `tccutil reset AppleEvents com.cove.app` | Falls back to Now Playing helper if available; otherwise controls fall back to media keys |
| **Accessibility** *(optional)* | Posting hardware media key events (and optional key takeover in Alerts mod) | **System Settings › Privacy & Security › Accessibility** | `tccutil reset Accessibility com.cove.app` | Spotify and Apple Music controls still work via Automation |
| **Calendars** *(Calendar mod only)* | Next meeting countdown chip in the open island | Asked when you switch the Calendar mod on in Settings › Mods | `tccutil reset Calendar com.cove.app` | Calendar chip stays empty |

On macOS 15.4+, Apple restricts MediaRemote read access to entitled apps. Cove bundles a small C/CoreFoundation helper (`Helpers/NowPlaying/`) loaded via `/usr/bin/perl` while polling so Now Playing detection and active browser-tab controls still work without extra permissions; if unavailable, Cove falls back to AppleScript Automation.

## Controls & Gestures

| Shortcut | Action | Notes |
| --- | --- | --- |
| **Option-N** | Open / pin the island open (press again to close; also brings Cove back if hidden) | Global Carbon hotkey (no Accessibility needed). Skipped silently if another app already owns `Option-N`. |
| **⌘,** | Open Cove Settings | Available from Cove's menu bar icon |

| Pointer / Trackpad gesture | Action | Where |
| --- | --- | --- |
| **Hover** | Expand closed capsule to open island; close on move-away | Over the closed capsule / notch zone |
| **Two-finger horizontal swipe / click-drag** | Next track (left) / previous track (right) | Over the Now Playing / visualizer area |
| **Vertical scroll** | Adjust system output volume | Over the open player |
| **Click or drag progress bar** | Seek within the track | Open player progress bar |
| **Drag top header bar** | Reposition the floating island on screen | Top bar of the floating open island |

## Troubleshooting

<details>
<summary>Visualizer doesn't move</summary>

1. Check the audio status in Cove's menu bar menu. If permission is needed, choose **Permissions › Permission Status… › Reset Permission…**, start audio playback, and click **Allow** (or run `tccutil reset AudioCapture com.cove.app`, or `ScreenCapture` on macOS 14.0–14.1, then reopen Cove).
2. Enable **Simulated Test Signal** in the menu to confirm Metal rendering works independently of audio capture, then click **Retry Audio Capture**.
3. Run **Audio Diagnostics…** while music plays to write `~/Library/Logs/Cove/diagnostics.txt` (or run `open -n -W /Applications/Cove.app --args --diagnose`).
4. If **React to: Music only** is active, non-music audio (calls, games, system alerts) is excluded; switch temporarily to **Any audio** to check.

</details>

<details>
<summary>No track info or lyrics</summary>

- Confirm **Now Playing from Spotify, Music & Browsers** is checked in Cove's menu. If **Allow Access for …** appears, click it to enable Automation access.
- Verify **Settings › Lyrics › Lyrics** is on and you are online. Lyrics come from LRCLIB (and not all songs are indexed); Apple Music tracks fall back to Music's own plain lyrics.
- Closed-capsule lyrics require the floating horizontal shape (not notch-attached or upright side-edge).
- Firefox doesn't expose its tabs via AppleScript, so browser tab titles from Firefox aren't shown (the visualizer still reacts to Firefox audio).
- Adjust per-song offset via **Lyrics Timing for This Song** in the menu, or global offset in **Settings › Lyrics › Timing**.

</details>

<details>
<summary>Permissions ask again after rebuilding or updating</summary>

Ad-hoc signed builds change code signature identity across builds, so macOS may treat the new build as untrusted for TCC even if the switch still appears on in System Settings. Reset and re-grant:

```zsh
tccutil reset AudioCapture com.cove.app
tccutil reset AppleEvents com.cove.app
```

When building locally, run `./Tools/make_signing_identity.sh` once so `build_app.sh` signs with a persistent local certificate (`Cove Local Signing`) and preserves permissions across local rebuilds.

</details>

## Build from source

<details>
<summary>Build commands, verification, and testing</summary>

Requirements: macOS 14+ and Swift 6 (`swift --version`), from Xcode 16+ or Apple Command Line Tools (`xcode-select --install`).

```zsh
git clone https://github.com/FFBahamut/Cove.git
cd Cove
./build_app.sh
open dist/Cove.app
```

| Command | What it does |
| --- | --- |
| `./build_app.sh` | Builds release `dist/Cove.app` (Cove Music alone) for the host architecture |
| `UNIVERSAL=1 ./build_app.sh` | Builds a universal arm64 + x86_64 `.app` (requires full Xcode) |
| `./build_app.sh --with shelf,timer` | Builds in selected mods (`--with all` includes every mod in `Mods/`) |
| `./build_app.sh --list` | Lists available mods in `Mods/` |
| `CONFIG=debug ./build_app.sh` | Debug bundle build |
| `./verify.sh` | Strict-concurrency builds (base + all mods), tests + coverage, bundle checks, Metal offscreen self-test, Now Playing reader check, `codesign --verify` |
| `SANITIZE=1 ./verify.sh` | Same as above plus ThreadSanitizer and AddressSanitizer runs |
| `./Tools/test.sh` | Runs Cove Music tests (handles Command Line Tools `TestingMacros` path) |
| `COVE_MODS=all ./Tools/test.sh` | Runs all tests including all mods |
| `./Tools/make_signing_identity.sh` | Creates the one-time `Cove Local Signing` certificate so local rebuilds retain macOS permissions |

</details>

## Mods

| Mod | Adds | Permissions requested |
| --- | --- | --- |
| [Monitor](Mods/README.md) | CPU & memory rings in the open island + busiest processes popover | None |
| [Shelf](Mods/README.md) | Drag-and-drop file/link/text tray (up to 24 items, references only, AirDrop & pinning) | None |
| [Alerts](Mods/README.md) | Volume, brightness, charger, and headphone banners | Accessibility (optional, for key takeover) |
| [Timer](Mods/README.md) | Menu countdowns, island chip, and completion banner | None |
| [Calendar](Mods/README.md) | Next event chip with meeting join link | Calendars (only when toggled on) |

To add an external mod archive (`Cove-Mod-<Name>.zip`), run:

```zsh
./Tools/add_mod.sh ~/Downloads/Cove-Mod-Shelf.zip
./build_app.sh --with shelf
```

See [`Mods/README.md`](Mods/README.md) for the host API (`CoveMod`).

## Privacy

<p align="center">
  <img src="docs/images/readme/privacy.svg" width="100%" alt="Privacy: no analytics, crash reporting, accounts or telemetry. Audio is processed on your Mac. With lyrics on, only the title, artist, album and duration go to lrclib.net.">
</p>

Cove has no analytics, crash reporting, accounts, or telemetry.

| When | Destination | Data sent |
| --- | --- | --- |
| Playing a track with lyrics enabled | `lrclib.net` | Track title, artist, album, and duration (cached per session; nothing sent when Lyrics are off) |
| Loading track artwork | URL supplied by player / `i.ytimg.com` | Standard HTTPS image fetch |
| Manual/daily update check | Embedded `CoveUpdateFeedURL` | Feed JSON request (only enabled when built with `COVE_UPDATE_FEED_URL`; empty by default in `build_app.sh` and GitHub releases) |

## Credits

- **[LRCLIB](https://lrclib.net):** Free, open timestamped lyrics database.
- **[mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)** by ungive (BSD-3-Clause): Inspiration for loading a small `/usr/bin/perl` helper to read MediaRemote on macOS 15.4+ (Cove's implementation in `Helpers/NowPlaying/` is written from scratch in C).
- **[LyricalWidget](https://github.com/9headache/LyricalWidget)** by Rishabh Verma (9headache): Inspiration for scrolling lyrics, sweep timing, translations, and per-song offset.
- **[Spicetify](https://spicetify.app):** Inspiration for beat-reactive sung lyrics styling.

## License

MIT — see [LICENSE](LICENSE).

## More

- [CHANGELOG.md](CHANGELOG.md)
- [CONTRIBUTING.md](CONTRIBUTING.md)
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)

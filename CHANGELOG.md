# Changelog

All notable changes to Cove are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and Cove uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Versions before 2.3.8 were never published as GitHub Releases, so they have no
tags. Their dates are the dates of their commits.

## [Unreleased]

## [2.4.0] - 2026-12-15

### Added

- VoiceOver accessibility labels and actions across icon-only controls, compact playback controls, and the closed capsule.
- An **Open Island** (`⌥N`) item in the menu bar menu so the island can be opened and closed from the menu as well as the shortcut.
- A project code of conduct (`CODE_OF_CONDUCT.md`), linked from the contributing guide.

### Changed

- Audio Diagnostics now says capture is ready but nothing was playing, instead of asking you to send a report. The report request is kept for real capture errors.
- CI runs the test suite once per run (inside `verify.sh`) instead of repeating it ten more times, so checks finish much sooner.

## [2.3.9] - 2026-12-03

### Added

- Hidden diagnostic sync logger (`COVE_SYNC_LOG=<path>`), writing anonymized 20 Hz timing CSV rows while music plays with zero work or file access when unset, plus `Tests/Harness/live_sync.sh` and `Tests/Harness/compare_sync.py`.
- A large open island (Settings › Music › Open island size): 600 × 230 pt
  floating, 660 pt or more wide (`max(notch + 460, 660) × (notch + 200)` pt)
  attached (standard: 440 × 190 / 500). Bigger artwork, lyrics and visualizer;
  the closed capsule, banners and what opens and closes the island are unchanged.
  New installs start with Large; settings from earlier versions keep Standard.
  On a screen too small for it, the island opens at the standard size.
- Lyrics in the open island scale with it: base size × the player's size
  against the standard one (clamped to 0.85–1.3) × Smaller / Standard /
  Larger, held between 12 and 28 pt. The standard island's sizes are
  unchanged.

- Tests for every user-facing setting in all pairs of values
  (`SettingsCombinationTests`), stress tests for the Shelf mod, and a test
  for installing mods with `Tools/add_mod.sh` (`Tests/ModInstall/`).
- A comparison harness and golden tests that record behaviour, so later
  changes can be checked against this version (`ComparisonHarness`,
  `GoldenBehaviorTests`). The stress tests take a `COVE_STRESS_SEED`.
- `Tests/Harness/measure.sh`, which measures CPU, wakeups, memory, launch
  time and size on a Mac.
- The open island gets wider for mod columns such as Monitor's CPU and RAM
  rings, so the title, artist and rings keep their full size instead of
  being cut off or wrapped. Without such mods it's exactly as before. Mods
  give the width with the new `CoveMod.sideColumnWidth`
  (`ModColumnsWidthTests`).
- README: a "Which download?" table and a "With mods" section. Releases
  have only the app without mods; for mods, clone and build.
- Repository documents: `docs/ARCHITECTURE.md`, `SECURITY.md`,
  `CODE_OF_CONDUCT.md`, `RELEASING.md`, READMEs for `Tools/`, `Tests/` and `Helpers/`,
  and a release workflow (`.github/workflows/release.yml`).

### Changed

- The README was rewritten: install, permissions, usage, troubleshooting and
  privacy.
- Test and optimization reports moved to `docs/reports/`.
- Source files without a header comment got a one-line one.
- CI no longer uses the `macos-14` runner, which GitHub retired in November
  2026.
- Internal: the visualizer's bar layout uses one shared peak helper instead
  of two copies of the same loop. Behaviour is identical.

### Removed

- Internal: two declarations nothing used (`UpdateChecker.Outcome` and
  `AudioPipeline.activityThreshold`). No visible change.

### Fixed

- Crash on first launch when asking for System Audio Recording permission.
- Lyrics sync accuracy across wake, source selection, track versions, playback speeds and closed-capsule lyrics:
  - System Now Playing refreshes immediately after waking from sleep and anchors wall-clock MediaRemote timestamps once onto monotonic `systemUptime` so sleep gaps and clock changes cannot jump the lyric position (`NowPlayingBridgeState`, `NowPlayingReader`, `NowPlayingService`, `PlaybackClock`).
  - When Spotify or Apple Music is playing, Cove queries its direct AppleScript `player position` instead of short-circuiting on the coarser system Now Playing session, while still keeping MediaRemote artwork (`NowPlayingArbiter`, `NowPlayingService`).
  - LRCLIB search matching now decodes `albumName` and prefers album-matched records within the duration tolerance; per-song timing nudges include track duration in the key while still loading and migrating legacy `title|artist` nudges (`LyricsQuery`, `LyricsNudges`, `IslandExtras`).
  - `NowPlayingInfo`, `PlaybackClock` and `sameApartFromClock` preserve non-1.0x playback rates (`0.5x`, `2.0x`, etc.) instead of drifting at 1.0x between polls.
  - `PlaybackClock` detects whole-second quantized sources and interpolates within the 1 s window instead of pulling behind each integer tick, dampens unconfirmed 0.5–1.2 s backward spikes, and cancels unfinished backward slews when repeated stale timestamps arrive.
  - Closed-capsule polling tightens to 2 s only while floating capsule lyrics are visibly shown, keeping visualizer and idle polling unchanged (`NowPlayingRefresh`, `NowPlayingService`).
- `MeshTests.testMeshBuildCostFitsTheFrameBudget` now allows sanitizer
  instrumentation overhead (`8.0 ms` under ThreadSanitizer/AddressSanitizer
  vs `2.0 ms` normally), matching `StressTests`.
- Lyrics no longer lag (or sit on the intro dots) when a player reports
  "playing" without a playback rate: Cove counts it as normal speed.
- After a track change with no position yet, the first real position is
  taken at once instead of being eased in over a few seconds.
- Lyrics look-up waits 0.2 s after a track change (was 0.45 s), and not
  at all when the track is already under way.
- The player no longer re-runs lyrics, palette and backdrop work on every
  poll when only the reader's timestamp changed.
- Monitor: rows that would read "0.0%" are hidden; values just under 10
  read "10%", never "10.0%".
- Alerts: the brightness check pauses while the displays sleep.
- The process card no longer appears in a stale spot after a display or
  island-size change.
- Switching a column mod off no longer clips the island while it shrinks.
- On very narrow displays, mod columns are narrowed so the open island
  fits on screen.
- Album backdrops share one Core Image context.
- `Tools/test.sh` adds the Testing plugin path only for the Command Line
  Tools' own `swift`, not another toolchain on `PATH`.
- Settings: "click a line to jump" now names every player it works with.

- Lyrics could show the intro dots (• • •) while the song was already
  being sung. A Now Playing report without a position, which players send
  now and then (most often right after a track change), reset the lyrics
  clock to the start until a report with a position came. Now the clock
  keeps running through such a report, and a new track that starts while
  one was playing is counted from 0 straight away.
- Plain lyrics (spread over the track because they have no timestamps) no
  longer show the dots at all: their intro, up to 15 s, was only a guess.
  The first line waits on screen instead.
- Monitor: the CPU process list showed each app in percent of one core
  (Spotify "210%") under a system-wide header ("46%"), so the numbers
  didn't add up. Rows now show each app's share of the whole Mac, on the
  same scale as the header (Spotify 21% on a 10-core Mac). The values no
  longer roll their digits, which drew old and new digits on top of each
  other, and rows fade instead of sliding, which drew rows over each other.
- Tests failed to build with only the Command Line Tools and Swift 6.4:
  "plugin for module 'TestingMacros' not found", on some runs and not
  others. The new `Tools/test.sh` runs `swift test` with the path to Swift
  Testing's macros, and `verify.sh` uses it. `verify.sh` also shows a
  summary line for each test target, since Swift 6.4 runs them separately.
- Code blocks in the READMEs, `CONTRIBUTING.md` and `RELEASING.md` no longer
  have `#` comments after commands. zsh, the Mac's default shell, doesn't
  treat them as comments when pasted, so they were passed on as arguments.
- `Tools/add_mod.sh` run twice at the same time could copy one mod into the
  other's half-made folder. Mods are now copied aside first and swapped in
  under a lock.
- `build_app.sh` treated any folder in `Mods/` as a mod. It now uses the same
  rule as `Package.swift` (`Mods/<Name>/Sources/CoveMod<Name>`).
- `verify.sh` reported the Now Playing reader as failing on a working app. It
  gave `/usr/bin/perl` a relative path, which macOS refuses for hardened
  programs; it now uses an absolute path, as the app does.
- Building with fewer mods than before (for example `./build_app.sh --with all`
  and then `./build_app.sh`, or a second run of `verify.sh`) failed to link
  with "symbol(s) not found": modules left from the larger build made
  `main.swift` take in mods that weren't linked. `build_app.sh` now builds
  each mod selection in its own folder under `.build-mods/`, and `verify.sh`
  builds Cove Music alone there too.
- `build_app.sh` with the Calendar mod stopped before signing ("Key path not
  found com.apple.security.personal-information.calendars"): `plutil` read
  the dots in the entitlement's name as a key path. It's now added with
  `PlistBuddy`.

## [2.3.8] - 2026-11-28

### Fixed

- **Lyrics that drop out come back.** Lyrics could vanish mid-song and stay
  gone, leaving the open island on the visualizer whatever mode was picked.
  Several ways in, all closed:
  - When players disagreed on a song's length (115 s from one, 0 from
    another while it loads), each change counted as a new track: the lyrics
    blanked and the lookup started over. The same song with a slightly
    different length now keeps its lyrics.
  - If the exact lookup found nothing and the looser search then failed on
    the network, "no lyrics" was remembered for the rest of the session. A
    search that doesn't get through is now retried instead.
  - After four failed retries Cove meant to wait for the next play, but
    nothing asked again. Resuming playback now does.

### Changed

- **Picking a lyrics mode asks again.** Choosing Lyrics or Lyrics +
  Visualizer (or a lyrics capsule), or opening the island in one of those
  modes, looks the song up again if it has no lyrics. A "none" from earlier
  is forgotten first, and it waits at least 15 s between tries.

## [2.3.7] - 2026-11-28

### Added

- **Separate downloads.** Cove Music is now a download of its own
  (`Cove-Music.zip`), and each mod is another (`Cove-Mod-Shelf.zip`, …), so
  you only download what you want. `Tools/add_mod.sh` puts a downloaded mod
  in `Mods/`, `./build_app.sh --with …` builds it in, and every mod has a
  README saying what it adds and what it asks for.
  `Tools/package_downloads.sh` makes the downloads.

### Fixed

- `build_app.sh` works with no mods present at all (macOS's bash 3.2
  stopped on the empty list), and mentions mods in `Mods/` that you didn't
  build in.
- `build_app.sh` and `verify.sh` read Package.swift fresh each time
  (`--manifest-cache none`), so a mod you just added is never left out by
  SwiftPM's cache.

## [2.3.6] - 2026-11-28

### Changed

- **Steadier lyric timing.** Lyrics jumped to every position the player
  reported, and those reports are a little off each time (Spotify only
  answers every few seconds, and the answer was dated to when Cove asked,
  not when it arrived). So a line could be sung twice, and the sweep would
  rush and then drag. Lyrics now follow a clock of their own that leans
  towards each report: small differences are eased in over half a second or
  so without ever running backwards, while real seeks and skips are
  followed at once.

### Fixed

- **Positions are dated when they're read.** Spotify, Music and browser
  positions are timed to the middle of the call that fetched them, and the
  system Now Playing position to the moment it's worked out, so they no
  longer run ahead.
- After seeking from the island, the lyrics stay where you dropped them
  instead of briefly snapping back while the player catches up.

## [2.3.5] - 2026-11-28

### Changed

- **Immersive: progress bar on hover.** The time and progress bar show along
  the bottom while you point at the cover (and while you're on the bar, to
  seek), giving the lyrics and visualizer the full height the rest of the
  time.
- Shorter lyric comments and credits in the source.

### Fixed

- **Lyrics and visualizer both show.** With Lyrics + Visualizer the bars
  were dimmed to 40 % under a dark band, so they all but vanished. The bars
  now stay at 78 % behind a light veil, and the words get their own dark
  outline and halo, so both read clearly.
- **The classic volume bar stays while you use it.** It used to vanish the
  moment the pointer left the cover on its way to the bar. Controls that
  appear on hover now stay while the pointer is on them, with a short grace
  for crossing the gap.

## [2.3.4] - 2026-11-28

### Added

- **Settings › Lyrics.** A section of its own, with the Lyrics switch and:
  - *Open island lyrics:* Line + Next (as before) or **Scrolling**: the
    whole song as a sheet, the sung line a little above the middle, the
    lines around it fading and shrinking with distance under soft edges. The
    sheet glides to each new line on a spring, rows further away following a
    moment later; seeking snaps instead of scrolling the whole way. Click a
    line to play from it (Spotify and Music). Long breaks get a row of
    filling dots.
  - *Light up:* Smooth (as before) or **Word by Word**: each word fills on
    its turn and rises, swells a touch and glows at its crest, the turns
    overlapping. Long lines wrap and shrink together to fit.
  - *Text size* (Smaller / Standard / Larger, all checked against the
    smallest lyric area) and *Line position* (Automatic / Left / Centre).
  - *Colour from the artwork* (off: white lyrics).
  - *Show translations under the line.*
  - *Timing:* every song's lyrics up to 2 s earlier or later.
- **Lyrics Timing for This Song** in the menu bar menu: 0.25 s earlier or
  later, remembered per song (the last 200).

### Fixed

- **Translated lyric files show the original.** When two lines share a
  timestamp, the second (usually a translation) used to replace the first.
  They're now one line with a sub-line.

## [2.3.3] - 2026-11-28

### Changed

- **Bigger lyrics in the open island.** Over the visualizer the lines are
  17 pt instead of 13, and 20 pt instead of 16 when the island shows lyrics
  alone. The next line grows with them, and the dark halo behind the words
  scales with the text. A long line that wraps to two rows still fits: when
  lyrics are alone it shrinks a little rather than being cut off.

## [2.3.2] - 2026-11-28

### Added

- **Now Playing reader.** Cove now reads the system's Now Playing, which
  knows which app or tab is really playing, through a small reader that
  `/usr/bin/perl` loads (`Helpers/NowPlaying`). macOS 15.4 and later only
  allow Apple's own programs to read it. Play, pause, skip and seek go to
  whatever is actually playing, browser tabs included. If the reader can't
  run, Cove falls back to AppleScript as before.

### Fixed

- **The island shows the song you're hearing.** With several media tabs open
  (or a song in one tab and a video in another), Cove could show the wrong
  tab's title, artwork and colours, and the capsule and the open island
  could even disagree, because browsers don't tell AppleScript which tab is
  playing. Without the reader, Cove now stays on the tab it picked instead
  of jumping to whichever media tab is in front.
- **Artwork follows the track.** A new cover the same size as the old one
  replaced it only on a track change, and a track's cover could flash to the
  app icon while its artwork was still on the way.
- **Wave and Bars no longer sit full on loud music.** Loud, dense masters
  kept every band near the top. Levels are now measured from each song's own
  floor (its quieter bands over the last second or so), so a loud track
  rests low and its peaks stand out. The open island's bars get the same
  treatment as the capsule, which 2.3.1 left out.

## [2.3.1] - 2026-11-28

### Fixed

- **Lyrics read clearly over the visualizer.** In the open island the
  album-coloured lyrics were drawn over bars in the same colours and all but
  disappeared. Over the visualizer they now use a much lighter version of
  the album tint (still its hue), the line still to come and the next line
  are more opaque, the words get a soft dark halo, the band behind them is
  darker, and the bars under the lyrics are dimmer. Lyrics on their own are
  unchanged.
- **The capsule visualizer no longer fills up on loud music.** Loud songs are
  judged against themselves: steady loud sound rests around a third of the
  height whatever the volume, and if the strip stays fuller than about a
  third for more than half a second (dense, loud tracks where something is
  always hitting), it's scaled back down. Single hits still jump to the top.

## [2.3.0] - 2026-11-28

### Added

- **Open island shows Lyrics + Visualizer, Lyrics, or Visualizer**
  (Settings > Music). Works with both Immersive and Classic. Lyrics alone
  are larger. Without lyrics for the track it shows the visualizer.
- **Red warning when Lyrics is off.** If you pick a lyrics mode for the
  capsule or the open island while Lyrics is off, Settings says so in red,
  with a button that turns Lyrics on.

### Changed

- **Lyrics centred in the capsule.** The line sits in the middle of the
  capsule instead of hugging the left, so short lines no longer look off.
- **Long lines fit.** A line that wouldn't fit stretches the capsule (up to
  560 pt) so the whole line shows, then it settles back to the usual length.
  The window doesn't move or resize while it does.
- **Lyrics in the album's colours.** The sung part of a line is swept in the
  cover's two most vivid colours (lightened until they read on the dark
  island), the rest of the line and the next one are softer versions of
  them, and the glow on the beat is the cover's strongest colour. Without
  artwork, the visualizer theme's colours are used.
- **The capsule visualizer moves with the music instead of filling the
  space.** Sustained sound now sits around two thirds of the height, and
  hits (kicks, snares, new chords) jump to the top at once and fall back
  within about a third of a second. The beat lifts the middle bars most.
  Before, any real mix kept every bar near the top.
- **The volume bar follows the system volume in real time.** Volume keys,
  Control Center, AirPods, other apps: the bar over the cover moves as the
  volume changes (and drops to zero when muted), and follows the new output
  when you switch devices. It only listens while the island is open.

## [2.2.0] - 2026-11-28

### Added

- **The cover pulses with the beat.** In the open island the album cover
  itself now swells on each kick (up to 9 %), and its halo grows and
  brightens in the theme colour. Before, only the picture zoomed inside its
  frame, which was hard to notice. Follows Settings > Music > Pulse with the
  beat and Gentle mode.
- **New icon.** A glowing "C", the curve of a cove, with the island resting
  in it.

### Changed

- **The visualizer fills its height at any volume.** The bars now adjust to
  how loud the music actually is: a quiet master, a player at 40 % or music
  that macOS turns down during a call reaches the top instead of hovering in
  the lower half. Louder audio takes the boost back at once, quieter audio
  earns it over a few seconds, and silence between songs never gets blown up
  into noise.
- **Bigger visualizer in Immersive.** It takes the whole space beside the
  cover, with lyrics laid over it on a soft dark band, instead of a thin
  strip under the lyrics.
- **The island hides after 5 seconds of idle by default** (it used to be
  Never). Change it, or turn it off, in Settings > Closed island > Hide when
  idle. If you had it on Never, it moves to 5 seconds once; pick Never again
  and it stays.

### Fixed

- **The visualizer comes back after a long pause.** After 20 s of silence
  the audio capture rests to save power. It used to wake only when Core
  Audio noticed sound, which some setups never reported, so a song resumed
  minutes later left the visualizer flat. Spotify and Music announcing
  "playing" now wake it too, even while the island is closed and Now Playing
  isn't polling.
- Reopening the island quickly could leave the visualizer frozen on one
  frame.
- **Dragging the island no longer lags.** While you drag within one part of
  the screen only the window moves; the island is laid out again only when
  it crosses into a part where it opens another way, and once when you let
  go.
- **Opening and closing quickly no longer stutters.** The Calendar mod read
  the calendar store on every open (now at most every 30 s; changes still
  arrive at once), the volume was written to the view on every open even
  when unchanged, and a quick reopen built a new Metal view each time (two
  are kept now).

## [2.1.0] - 2026-11-28

### Added

- **Beat-reactive lyrics, Spicetify-style.** The current line lights up left
  to right as it's sung, lifts and glows in the theme colour on each kick,
  and the next line slides up into focus. Follows "Pulse with the beat" and
  Gentle mode; Reduce Motion turns the movement off.
- **Interludes.** Intros, instrumental breaks and outros show three dots
  that fill up until the voice returns, with the upcoming line beside them,
  instead of a lone note. (A track whose lyrics end early, like many with
  long outros, looked as if it had none.)

### Changed

- **The source icon follows the player you're listening to.** When Spotify
  or Music report that they're playing, that's believed over Core Audio's
  "is this app outputting" flag. A call app that keeps its audio open
  (WhatsApp, Zoom, Teams) no longer takes the icon from the music, and a
  paused player hands over at once.
- **Faster updates.** A play/pause or track change that arrived while Now
  Playing was mid-refresh was dropped until the next poll; it now triggers
  another refresh right away. Apps starting or stopping sound also refresh
  Now Playing immediately.
- Lyrics that couldn't be fetched (offline, timeout, rate limit) are tried
  again after 10, 20, 40 and 80 seconds instead of waiting for the next play.
- The call's voice stays out of the visualizer while music plays, so the
  bars and the lyric pulse follow the song.

### Fixed

- When a call switches Bluetooth headphones to headset mode or changes the
  output's sample rate, the capture adapts in place (new rate and channel
  layout, no gap) instead of feeding the visualizer audio at the wrong rate.
- If the output device disappears mid-call, or macOS silently stops
  delivering audio to the tap, the capture rebuilds itself (backing off from
  4 s to about a minute if it keeps failing).
- An ambiguous `#selector(perform(_:))` in the mod menu builder, and implicit
  strong captures in the update checker.

## [2.0.0] - 2026-11-28

Cove is now **Cove Music**, a music island, with everything else moved into
optional mods.

### Added

- **Pulses with the music.** The closed capsule swells and glows a little on
  each beat. Off, Subtle, Normal or Strong.
- **Lyrics.** Synced lyrics from LRCLIB, with Apple Music's own lyrics as a
  fallback. Shown in the capsule and the open island; can be turned off.
- **Immersive open island.** A large cover over a blurred wash of its
  colours, with title, lyrics or visualizer beside it. The previous layout
  is still there as Classic.
- **Four capsule modes:** Album + Visualizer, Visualizer, Lyrics,
  Album + Lyrics.
- **Controls on the cover.** Hover the artwork for play/pause, skip and a
  volume slider.
- **Hide when idle.** The island fades out after a delay you choose once
  nothing plays, and comes back with sound, the pointer or Option-N.
- **React to music only or any audio.** "Music only" keeps calls, games and
  system sounds out of the visualizer (macOS 14.2+). The capsule shows the
  icon of the app it's following.
- **Source priority.** When several apps play at once, music wins over video,
  browser tabs, other apps, calls and system sounds, and the track info and
  artwork follow it without flipping back and forth.
- A small mod kit (`CoveMod`, `ModHost`, slots and hooks) so you can write
  your own. See `Mods/README.md`.
- `verify.sh` builds Cove Music alone and with every mod, and runs every
  test. CI builds and uploads both a Cove Music app and an all-mods app.
- `Tools/release.sh --with` for releases with mods.

### Changed

- System Monitor, Shelf, Alerts, Timer and Calendar are now separate projects
  in `Mods/`. Build them in with `./build_app.sh --with …` and switch each on
  or off in Settings > Mods. A base build carries none of their code or
  permissions (no Calendar usage string or entitlement unless the calendar
  mod is in).
- Now Playing isn't polled at all while nothing plays and the island is
  closed.

### Fixed

- Scripts are executable in git again.

## [1.1.0] - 2026-11-28

The first version in this repository. It included placement presets and
dragging, the side-docked upright capsule, seven island backgrounds, the
Core Audio tap (no Screen Recording on macOS 14.2+), audio diagnostics, a
local signing identity, update checks, and many fixes.

# Cove mods

Cove Music is the base app. A mod adds something else to the island (a
chip, a column in the open panel, a tray, menu items, banners) and lives
here as its own small project. Nothing in Cove Music depends on a mod, so
any of them can be left out, and you can write your own.

| Mod | Folder | Build flag | Adds | Asks for |
| --- | --- | --- | --- | --- |
| System Monitor | `Monitor/` | `--with monitor` | CPU and memory rings in the open island; hover a ring for the busiest processes. | Nothing |
| Shelf | `Shelf/` | `--with shelf` | A tray for files, links, and text dropped on the island; drag them out later with thumbnails, pinning, and AirDrop. | Nothing |
| Alerts | `Alerts/` | `--with alerts` | Volume, brightness, charger, and headphone banners in the closed island. | Accessibility (optional, to take over volume/brightness keys) |
| Timer | `Timer/` | `--with timer` | Countdowns started from the menu bar icon, a chip in the open island while running, and a completion banner. | Nothing |
| Calendar | `Calendar/` | `--with calendar` | Your next event as a chip in the open island; click to join the call (off until switched on in Settings › Mods). | Calendars (added by `build_app.sh` only when built in; prompted when toggled on) |

To remove a mod from future builds, omit its flag or remove `Mods/<Name>/`. Built-in mods can also be toggled off individually in Settings › Mods.

## Building with mods

Mod names are folder names, in any case. Build some or all of them in,
and run every test, mods included:

```bash
./build_app.sh --with shelf,timer
./build_app.sh --with all
COVE_MODS=all Tools/test.sh
```

Each mod is also a download of its own (`Cove-Mod-<Name>.zip`, made by
`Tools/package_downloads.sh`), so people get Cove Music and only the mods
they want. `Tools/add_mod.sh <zip>` puts one in this folder.

Plain `./build_app.sh` / `swift build` builds Cove Music alone. If you call
`swift` yourself right after adding or removing a mod, add
`--manifest-cache none` once: SwiftPM may reuse its last reading of
Package.swift, which doesn't notice changes in this folder.
(`build_app.sh` and `verify.sh` always do this.) Package.swift
finds every folder here laid out as below and only compiles the ones you ask
for. Built-in mods can still be switched off in Settings > Mods.

## Layout

```
Mods/Clock/
  Sources/CoveModClock/          required: the mod itself (AppKit / SwiftUI)
  Sources/CoveModClockCore/      optional: logic with no UI, testable on any OS
  Tests/CoveModClockTests/       optional: Swift Testing suites for the Core
```

The names matter: the folder name `Clock` becomes the module `CoveModClock`,
and `--with clock` selects it. The Kit module depends on `CoveKit` (and its
Core, if there is one); the Core depends only on `CoveCore`; the tests
depend on the Core.

## Writing one

A mod is a `@MainActor` class conforming to `CoveMod`, with a public
`init()`. Every slot has a default, so you implement only what you use.
Make it `@Observable` and the island redraws when its state changes.

`Mods/Clock/Sources/CoveModClock/ClockMod.swift`:

```swift
import CoveCore
import CoveKit
import Observation
import SwiftUI

/// A chip in the open island with the time in another city.
@MainActor
@Observable
public final class ClockMod: CoveMod {
    public let info = ModInfo(
        id: "clock",
        name: "World Clock",
        summary: "The time in Tokyo, as a chip in the open island.",
        symbol: "globe.asia.australia"
    )

    private(set) var showSeconds = false
    @ObservationIgnored private weak var host: (any ModHost)?

    public init() {}

    public func start(host: any ModHost) { self.host = host }
    public func stop() { host = nil }

    public func panelChips(_ context: ModContext) -> AnyView? {
        AnyView(ClockChip(showSeconds: showSeconds, accent: context.accent))
    }

    public func menuItems() -> [ModMenuItem] {
        [ModMenuItem("World Clock Seconds", checked: showSeconds) { [weak self] in
            self?.showSeconds.toggle()
            self?.host?.layoutChanged()
        }]
    }
}

struct ClockChip: View {
    let showSeconds: Bool
    let accent: Color

    private var format: Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.hour().minute()
        if showSeconds { style = style.second() }
        style.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        return style
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(context.date, format: format)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(GlassCapsule(tint: accent))
        }
    }
}
```

Then register it in `Sources/Cove/main.swift`. The five bundled mods are
already there; add yours the same way, so it's picked up when built in and
ignored when it isn't:

```swift
#if canImport(CoveModClock)
import CoveModClock
#endif
// ...inside MainActor.assumeIsolated, before CoveLauncher.run:
#if canImport(CoveModClock)
mods.append(ClockMod())
#endif
```

Build it with `./build_app.sh --with clock`. To hand it out on its own,
`Tools/package_downloads.sh` makes a `Cove-Mod-Clock.zip` for it too. Note
that people need the `main.swift` lines above in their Cove Music for it
to load, so a mod of your own is best shared as a fork or a pull request.

## What a mod can use

**Slots** (each returns `AnyView?`; `nil` shows nothing):

| Slot | Where |
| --- | --- |
| `capsuleBadge` | The closed island, while no audio plays (the shelf's item count) |
| `panelChips` | Small chips over the top-left of the open island's visualizer |
| `headerButton` | A button in the open island's top bar |
| `sideColumn` | A column to the right of the player. Also set `sideColumnWidth` to the column's width: the open island grows by that much, so the player isn't squeezed (with no mods it stays as it was). Left at 0, the column shares the player's width as before |
| `tray` | A tray that slides out of the open island (`host.toggleTray()`) |
| `card` | A card beside the open island; it stays open while pointed at |
| `settingsView` | The mod's options in Settings > Mods |
| `menuItems` | Entries in the menu-bar menu (`ModMenuItem`, nested, `.separator`) |

**Hooks:** `islandStateChanged`, `pointerMoved`, `powerSourceChanged`,
`refreshPermissions`, and for drag-and-drop `acceptsDrops`,
`dropTargetChanged`, `performDrop(from:)`.

**The host** (`ModHost`, passed to `start`; keep it `weak`):
`post(_:)` shows an `IslandBanner` in the closed island; `revealIsland()`
brings it back if hidden; `setHasStagedContent(_:)` keeps the closed island
in its activity form; `toggleTray()`; `layoutChanged()` after your views
change size; and read-only `islandState`, `isOverlayVisible`, `panelFrame`,
`pointer`, `cardFrame`, `isTrayOpen`.

**Shared look:** `GlassCapsule`, `PressableButtonStyle`, `NotchStyle`
animations, `MainRunLoopTimer`, and `ModContext` (metrics, state, the
visualizer palette and `accent`).

## Ground rules

- Everything runs on the main actor. Do slow work (disk, network, process
  lists) off it and hop back with the result.
- Do nothing while switched off: `stop()` must cancel every timer, observer
  and listener `start` set up. The island idles at well under 0.1% CPU, so
  poll only while you're visible (`islandStateChanged`).
- A permission belongs to the mod that needs it. Declare it in
  `ModInfo.permissions` so Settings can show it, and don't ask until the
  user turns the feature on. Usage strings a base build doesn't need go in
  `build_app.sh` (see how the calendar mod adds its own).
- Put logic in the Core target and test it there; CI runs `verify.sh`
  (every test once with all mods, on Apple Silicon and Intel, plus ThreadSanitizer and AddressSanitizer on Apple Silicon).

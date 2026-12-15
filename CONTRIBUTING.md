# Contributing

Thanks for taking a look. Cove is small on purpose, so the bar for adding
things to Cove Music itself is "does it make the music island better?".
Anything else is a great fit for a mod (see [`Mods/README.md`](Mods/README.md)).

By taking part, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Build

You need macOS 14+ and Swift 6: Xcode 16 or later, or the Command Line
Tools (`xcode-select --install`). Check with `swift --version`.

`./build_app.sh` builds Cove Music alone into `dist/Cove.app`;
`./build_app.sh --with all` builds it with every mod in `Mods/`:

```bash
./build_app.sh --with all
open dist/Cove.app
```

Run `./Tools/make_signing_identity.sh` once. Without it, every rebuild is
signed ad-hoc and macOS asks for the audio permission again.

## Run the tests

| Command | Runs |
| --- | --- |
| `Tools/test.sh` | Cove Music's tests (`swift test`, see below) |
| `COVE_MODS=all Tools/test.sh` | Every test, mods included |
| `./verify.sh` | What CI runs, minus the 10x repeat |
| `SANITIZE=1 ./verify.sh` | The same, plus ThreadSanitizer and AddressSanitizer |

`verify.sh` builds Cove Music alone *and* with every mod under complete
strict concurrency, so a change in CoveKit that breaks a mod shows up. It
runs every test and checks the app bundle: Mach-O, plist, icon, signature
and a Metal self-test. Logs go to `.verify-logs/`.

`build_app.sh` builds each mod selection in its own folder under
`.build-mods/`. If you run `swift build` by hand with **fewer** mods than the
last build (say `COVE_MODS=all`, then none) and it fails with
"symbol(s) not found", run `rm -rf .build` and build again. The reason is in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#mod-system).

The tests use Swift Testing, because the Command Line Tools don't include
XCTest. Suites live in `Tests/CoveTests/` and `Mods/*/Tests/`.

## Add a mod

1. Make `Mods/<Name>/Sources/CoveMod<Name>/`. `Package.swift` and
   `build_app.sh` find any folder laid out that way.
2. Write a `@MainActor` class that conforms to `CoveMod` and has a public
   `init()`. Implement only the slots and hooks you need.
3. Put logic that doesn't need AppKit in
   `Mods/<Name>/Sources/CoveMod<Name>Core/`, with tests in
   `Mods/<Name>/Tests/CoveMod<Name>Tests/`.
4. Register it in `Sources/Cove/main.swift` behind
   `#if canImport(CoveMod<Name>)`, like the others.
5. Add the new mod to the table in [`Mods/README.md`](Mods/README.md): what it adds and what permissions it asks for.
6. Build it in with `./build_app.sh --with <name>`, then run
   `COVE_MODS=all Tools/test.sh` and `./verify.sh`.

[`Mods/README.md`](Mods/README.md) has a complete example, plus the slots,
hooks and host API.

## Before you open a pull request

- `./verify.sh` passes.
- New logic goes in `CoveCore` (or a mod's Core target) with tests. Those
  build on any platform, so keep AppKit, SwiftUI and Core Audio out of them.
- No `@State` property wrapper: views keep `State(initialValue:)` storage so
  the Command Line Tools can build them (`verify.sh` checks).
- Nothing allocates or locks on the audio thread.
- Mind the budget: the closed, silent island sits well under 0.1% CPU.
  Poll only while something is visible, and stop everything in `stop()`.
- The Now Playing reader (`Helpers/NowPlaying`) is plain C plus
  CoreFoundation, built universal by `build_app.sh` because `/usr/bin/perl`
  may run as either architecture. Its output format is parsed in
  `CoveCore/NowPlaying/NowPlayingBridge.swift`; change both together.
- Keep comments short and about *why*.
- Add a line under `## [Unreleased]` in [`CHANGELOG.md`](CHANGELOG.md).

## Report a bug

Open an issue with the **Bug report** template. It asks for:

- your macOS version and Mac model;
- the music app (Spotify, Music, which browser);
- the permission status (Cove menu › Permissions shows it);
- the Cove version (at the bottom of Settings) and the mods you built in.

For anything audio-related, attach `~/Library/Logs/Cove/diagnostics.txt`
(menu › Audio Diagnostics… while music plays).

Security problems shouldn't go in a public issue. See [SECURITY.md](SECURITY.md).

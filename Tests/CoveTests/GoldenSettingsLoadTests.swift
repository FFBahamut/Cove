#if canImport(CoveKit)
    import Foundation
    import Testing
    @testable import CoveCore
    @testable import CoveKit

    /// Golden test for the real Settings loader. It lives in its own file
    /// because it needs CoveKit (AppKit), so it only builds on the Mac; the
    /// portable goldens are in GoldenBehaviorTests.swift.
    extension CoveSuite {
        struct GoldenSettingsLoadTests {
            /// The real Settings loader (CoveKit, so Mac only): a fresh install,
            /// and a file left by 2.1 (idle hide saved as the old "Never"
            /// default, a pulse strength Settings no longer offers, a capsule
            /// mode that no longer exists, lyrics timing out of range).
            @MainActor @Test func testOldSavedSettingsLoadTheSameWay() throws {
                let suiteName = "cove.golden.\(UUID().uuidString)"
                let defaults = try #require(UserDefaults(suiteName: suiteName))
                defer { defaults.removePersistentDomain(forName: suiteName) }

                let fresh = CoveSettings()
                fresh.load(from: defaults)
                XCTAssertEqual(
                    fresh.snapshot,
                    CoveSettings.Snapshot(
                        capsuleContent: .albumVisualizer, panelLayout: .immersive, panelContent: .lyricsVisualizer,
                        islandSize: .large, pulseStrength: 1, lyrics: true, lyricLayout: .lineAndNext,
                        lyricAlignment: .automatic,
                        lyricTextSize: .standard, lyricSweep: .smooth, lyricsFromArtwork: true, showTranslations: true,
                        lyricsTiming: 0, hideWhenIdle: 5, reactTo: .anyAudio, capsuleProgress: true, trackTitles: true,
                        calmAtNight: false, saveBattery: false, showInDock: false, autoUpdateCheck: true,
                        display: .automatic))

                let oldName = "cove.golden.old.\(UUID().uuidString)"
                let old = try #require(UserDefaults(suiteName: oldName))
                defer { old.removePersistentDomain(forName: oldName) }
                old.set(0.0, forKey: "Cove.hideWhenIdle")
                old.set(0.7, forKey: "Cove.beatPulse")
                old.set("waveform", forKey: "Cove.capsuleContent")
                old.set(7.5, forKey: "Cove.lyricsTiming")
                old.set("centre", forKey: "Cove.lyricAlignment")
                old.set("followMouse", forKey: "Cove.display")
                old.set(true, forKey: "Cove.calmAtNight")
                old.set(false, forKey: "Cove.trackTitles")
                let migrated = CoveSettings()
                migrated.load(from: old)
                XCTAssertEqual(
                    migrated.snapshot,
                    CoveSettings.Snapshot(
                        capsuleContent: .albumVisualizer, panelLayout: .immersive, panelContent: .lyricsVisualizer,
                        islandSize: .standard, pulseStrength: 0.5, lyrics: true, lyricLayout: .lineAndNext,
                        lyricAlignment: .centre,
                        lyricTextSize: .standard, lyricSweep: .smooth, lyricsFromArtwork: true, showTranslations: true,
                        lyricsTiming: 2, hideWhenIdle: 5, reactTo: .anyAudio, capsuleProgress: true, trackTitles: false,
                        calmAtNight: true, saveBattery: false, showInDock: false, autoUpdateCheck: true,
                        display: .followMouse))

                // The move to 5 s happens once: "Never" picked after that sticks.
                old.set(0.0, forKey: "Cove.hideWhenIdle")
                let again = CoveSettings()
                again.load(from: old)
                XCTAssertEqual(again.hideWhenIdle, 0)
            }

            /// A settings file left by 2.3.8 (before the large island) loads
            /// exactly as it did: every choice the same, the open island
            /// standard, and nothing stored changes except the size being
            /// written down. Also the shortest history: a version that ran once
            /// and saved nothing but its hide-timer flag.
            @MainActor @Test func testSettingsFromBeforeTheLargeIslandKeepStandard() throws {
                let name = "cove.golden.238.\(UUID().uuidString)"
                let old = try #require(UserDefaults(suiteName: name))
                defer { old.removePersistentDomain(forName: name) }
                let stored: [String: Any] = [
                    "Cove.capsuleContent": "albumLyrics", "Cove.panelLayout": "classic", "Cove.panelContent": "lyrics",
                    "Cove.beatPulse": 1.6, "Cove.lyrics": true, "Cove.lyricLayout": "scrolling",
                    "Cove.lyricAlignment": "left", "Cove.lyricTextSize": "larger", "Cove.lyricSweep": "wordByWord",
                    "Cove.lyricsFromArtwork": false, "Cove.showTranslations": false, "Cove.lyricsTiming": -0.5,
                    "Cove.hideWhenIdle": 30.0, "Cove.hideWhenIdle.default5": true, "Cove.reactTo": "musicOnly",
                    "Cove.capsuleProgress": false, "Cove.trackTitles": true, "Cove.calmAtNight": true,
                    "Cove.saveBattery": true, "Cove.display": "main", "Cove.showInDock": true,
                    "Cove.autoUpdateCheck": false,
                ]
                for (key, value) in stored { old.set(value, forKey: key) }
                let loaded = CoveSettings()
                loaded.load(from: old)
                XCTAssertEqual(
                    loaded.snapshot,
                    CoveSettings.Snapshot(
                        capsuleContent: .albumLyrics, panelLayout: .classic, panelContent: .lyrics,
                        islandSize: .standard,
                        pulseStrength: 1.6, lyrics: true, lyricLayout: .scrolling, lyricAlignment: .left,
                        lyricTextSize: .larger, lyricSweep: .wordByWord, lyricsFromArtwork: false,
                        showTranslations: false,
                        lyricsTiming: -0.5, hideWhenIdle: 30, reactTo: .musicOnly, capsuleProgress: false,
                        trackTitles: true,
                        calmAtNight: true, saveBattery: true, showInDock: true, autoUpdateCheck: false, display: .main))
                for (key, value) in stored {
                    XCTAssertTrue((old.object(forKey: key) as? NSObject)?.isEqual(value) == true, "\(key) untouched")
                }
                XCTAssertEqual(old.string(forKey: "Cove.islandSize"), "standard", "written down, so it stays")
                // Saving and loading again changes nothing.
                loaded.save(to: old)
                let again = CoveSettings()
                again.load(from: old)
                XCTAssertEqual(again.snapshot, loaded.snapshot)

                let onceName = "cove.golden.once.\(UUID().uuidString)"
                let once = try #require(UserDefaults(suiteName: onceName))
                defer { once.removePersistentDomain(forName: onceName) }
                once.set(true, forKey: "Cove.hideWhenIdle.default5")
                let fromOnce = CoveSettings()
                fromOnce.load(from: once)
                XCTAssertEqual(fromOnce.islandSize, .standard)

                // Large picked later (or Standard picked on a new install) sticks.
                once.set("large", forKey: "Cove.islandSize")
                let picked = CoveSettings()
                picked.load(from: once)
                XCTAssertEqual(picked.islandSize, .large)
            }
        }
    }
#endif

import Foundation
import Testing

@testable import CoveCore

// Tests for Now Playing refresh intervals and battery / Low Power frame-rate caps.
extension CoveSuite {
    /// Now Playing refresh intervals and the power profile -> frame cap mapping,
    /// checked for every combination.
    struct RefreshPowerTests {
        private func info(_ kind: NowPlayingSourceKind) -> NowPlayingInfo {
            NowPlayingInfo(title: "T", sourceName: "S", kind: kind, playback: .playing)
        }

        @Test func testRefreshIntervalAllCombinations() {
            let kinds: [NowPlayingSourceKind?] = [nil, .system, .app, .browser]
            for kind in kinds {
                for enabled in [false, true] {
                    let interval = NowPlayingRefresh.interval(for: kind.map(info), playerNotificationsEnabled: enabled)
                    if kind == .app && enabled {
                        XCTAssertEqual(
                            interval, NowPlayingRefresh.notifyingPlayerInterval,
                            "\(String(describing: kind)) \(enabled)")
                    } else {
                        XCTAssertEqual(
                            interval, NowPlayingRefresh.standardInterval, "\(String(describing: kind)) \(enabled)")
                    }
                    XCTAssertTrue(interval.isFinite && interval >= 1 && interval <= 5)
                }
            }
        }

        @Test func testPlayerNotificationNamesAreDistinctAndNonEmpty() {
            let names = NowPlayingRefresh.playerNotificationNames
            XCTAssertEqual(Set(names).count, names.count)
            XCTAssertTrue(names.allSatisfy { !$0.isEmpty })
            XCTAssertTrue(names.contains("com.spotify.client.PlaybackStateChanged"))
            XCTAssertTrue(names.contains("com.apple.Music.playerInfo"))
        }

        @Test func testPowerProfileMappingAndMonotonicCaps() {
            XCTAssertEqual(PowerProfile(onBattery: false, lowPowerMode: false), .normal)
            XCTAssertEqual(PowerProfile(onBattery: true, lowPowerMode: false), .battery)
            XCTAssertEqual(PowerProfile(onBattery: false, lowPowerMode: true), .lowPower)
            XCTAssertEqual(PowerProfile(onBattery: true, lowPowerMode: true), .lowPower)
            let demands: [RenderDemand] = [.none, .ambient, .full]
            for demand in demands {
                let normal = RenderPacer.cap(for: demand, power: .normal)
                let battery = RenderPacer.cap(for: demand, power: .battery)
                let low = RenderPacer.cap(for: demand, power: .lowPower)
                XCTAssertGreaterThanOrEqual(normal, battery, "\(demand)")
                XCTAssertGreaterThanOrEqual(battery, low, "\(demand)")
                XCTAssertEqual(normal, RenderPacer.cap(for: demand), "\(demand)")
            }
            XCTAssertEqual(RenderPacer.cap(for: .full, power: .battery), 40)
            XCTAssertEqual(RenderPacer.cap(for: .ambient, power: .lowPower), 15)
            for profile in PowerProfile.allCases { XCTAssertFalse(profile.label.isEmpty) }
        }
    }
}

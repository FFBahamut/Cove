import Foundation
import Testing

@testable import CoveCore

// Tests for island features: upright side-docked capsule, panel room, banners.
extension CoveSuite {
    /// The closed capsule (orientation, compact visualizer), the Live /
    /// Listening gate, banners, countdowns, the shelf pins, display choice,
    /// gentle mode and update versions.
    struct IslandFeatureTests {
        static let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        static let layout = NotchLayout(
            screenFrame: screen,
            notchRect: CGRect(x: 1512 / 2 - 100, y: 982 - 32, width: 200, height: 32),
            hasHardwareNotch: true,
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950))

        private func floating(_ placement: IslandPlacement) -> NotchMetrics {
            NotchMetrics(layout: Self.layout, style: .floating, placement: placement)
        }

        private func assertInside(_ rect: CGRect, _ size: CGSize, _ context: String) {
            let eps: CGFloat = 1e-6
            XCTAssertTrue(
                rect.minX >= -eps && rect.minY >= -eps && rect.maxX <= size.width + eps
                    && rect.maxY <= size.height + eps,
                "\(context): \(rect) outside \(size)")
            XCTAssertTrue(rect.width >= 0 && rect.height >= 0 && rect.minX.isFinite && rect.minY.isFinite, context)
        }

        // MARK: Orientation

        @Test func testSideDockedCapsuleStandsUpright() {
            for placement in [
                IslandPlacement.leftSide, .rightSide,
                IslandPlacement(horizontal: .left, vertical: .bottom, x: 0, y: 0.3),
                IslandPlacement(horizontal: .right, vertical: .top, x: 1, y: 0.5),
            ] {
                XCTAssertTrue(placement.isSideDocked, "\(placement)")
                let m = floating(placement)
                XCTAssertTrue(m.isVerticalCapsule)
                XCTAssertEqual(m.pillSize(for: .dormant), CGSize(width: 30, height: 124))
                XCTAssertEqual(m.pillSize(for: .ambientPulse), CGSize(width: 30, height: 228))
                XCTAssertEqual(m.bannerPillSize, CGSize(width: 30, height: NotchMetrics.floatingBannerWidth))
                XCTAssertEqual(m.cornerRadii(for: .ambientPulse).top, 15, "a capsule: radius = half the thickness")
                // The open panel is the same as anywhere else.
                XCTAssertEqual(m.pillSize(for: .hoverTelemetry), floating(.topCenter).pillSize(for: .hoverTelemetry))
            }
        }

        @Test func testCornersTopAndBottomStayLyingDown() {
            for placement in IslandPlacement.presets where placement != .leftSide && placement != .rightSide {
                XCTAssertFalse(placement.isSideDocked, "\(placement.orientationName)")
                XCTAssertEqual(floating(placement).pillSize(for: .ambientPulse), CGSize(width: 228, height: 30))
            }
            // Near the side but not against it: lying down.
            XCTAssertFalse(IslandPlacement(horizontal: .left, vertical: .top, x: 0.02, y: 0.5).isSideDocked)
            // Attached ignores the placement entirely.
            let attached = NotchMetrics(layout: Self.layout, style: .attached, placement: .leftSide)
            XCTAssertFalse(attached.isVerticalCapsule)
            XCTAssertEqual(attached.pillSize(for: .dormant), Self.layout.notchSize)
        }

        @Test func testUprightCapsuleHangsOffItsAnchorAndHoverZonesFollow() {
            for placement in [IslandPlacement.leftSide, .rightSide] {
                let m = floating(placement)
                let anchor = m.anchorPoint(in: Self.layout)
                let capsule = m.contentRect(for: .ambientPulse, in: Self.layout)
                XCTAssertEqual(capsule.size, CGSize(width: 30, height: 228))
                XCTAssertEqual(capsule.maxY, anchor.y, accuracy: 1e-9, "top edge stays at the anchor")
                if placement.horizontal == .left {
                    XCTAssertEqual(capsule.minX, anchor.x, accuracy: 1e-9)
                } else {
                    XCTAssertEqual(capsule.maxX, anchor.x, accuracy: 1e-9)
                }
                let collapsed = NotchInteraction.hotZone(for: .ambientPulse, metrics: m, layout: Self.layout)
                let expanded = NotchInteraction.hotZone(for: .hoverTelemetry, metrics: m, layout: Self.layout)
                XCTAssertTrue(
                    collapsed.minX <= capsule.minX && collapsed.maxX >= capsule.maxX
                        && collapsed.minY <= capsule.minY && collapsed.maxY >= capsule.maxY, "zone covers the capsule")
                XCTAssertTrue(
                    expanded.minX <= collapsed.minX && expanded.maxX >= collapsed.maxX
                        && expanded.minY <= collapsed.minY && expanded.maxY >= collapsed.maxY,
                    "expanded zone contains collapsed")
                let panel = m.panelFrame(in: Self.layout)
                let open = m.contentRect(for: .activeShelf, in: Self.layout)
                XCTAssertTrue(
                    open.minX >= panel.minX && open.maxX <= panel.maxX && open.minY >= panel.minY
                        && open.maxY <= panel.maxY,
                    "open island fits the panel")
                let banner = NotchMetrics.rect(of: m.bannerPillSize, at: anchor, placement: placement)
                XCTAssertTrue(banner.minY >= panel.minY && banner.maxY <= panel.maxY, "banner fits the panel")
            }
        }

        @Test func testDraggingAgainstASideEdgeMakesItUpright() {
            let base = floating(.topCenter)
            let area = NotchMetrics.placementArea(in: Self.layout)
            let open = base.pillSize(for: .hoverTelemetry)
            // Dropped 10 pt from the left edge, around the middle height.
            let rect = CGRect(x: area.minX + 10, y: area.midY - 20, width: open.width, height: open.height)
            let placement = IslandMover.placement(forContentRect: rect, metrics: base, layout: Self.layout)
            XCTAssertEqual(placement.horizontal, .left)
            XCTAssertEqual(placement.x, 0, "snapped to the edge")
            XCTAssertTrue(placement.isSideDocked)
            // Dropped into the top-left corner: lying down.
            let corner = CGRect(
                x: area.minX + 5, y: area.maxY - open.height - 5, width: open.width, height: open.height)
            let cornerPlacement = IslandMover.placement(forContentRect: corner, metrics: base, layout: Self.layout)
            XCTAssertFalse(cornerPlacement.isSideDocked)
            XCTAssertEqual(IslandPlacement(persisted: IslandPlacement.leftSide.persistedValue), .leftSide)
            XCTAssertEqual(IslandPlacement.leftSide.presetName, "Left Side")
        }

        @Test func testOpenPanelHasRoomForTheBiggerVisualizer() {
            for style in IslandStyle.allCases {
                let m = NotchMetrics(layout: Self.layout, style: style)
                XCTAssertGreaterThanOrEqual(m.expandedPillSize.height - m.headerHeight, 160)
                XCTAssertTrue(m.detailCardFits, "\(style)")
            }
        }

        // MARK: Compact visualizer

        @Test func testCompactVisualizerEveryStyleBothOrientationsStaysInside() {
            let n = VisualizerGeometry.compactBarCount
            let patterns: [[Float]] = [
                Array(repeating: 0, count: n), Array(repeating: 1, count: n), Array(repeating: .nan, count: n),
                Array(repeating: -2, count: n), Array(repeating: .infinity, count: n),
                (0..<n).map { Float($0) / Float(n) }, (0..<n).map { $0 % 2 == 0 ? 1 : 0 },
            ]
            let sizes = [
                CGSize(width: 180, height: 20), CGSize(width: 100, height: 20), CGSize(width: 8, height: 3),
                CGSize(width: 1, height: 1), CGSize(width: 600, height: 40),
            ]
            var checked = 0
            for style in VisualizerStyle.allCases {
                for lying in sizes {
                    for vertical in [false, true] {
                        let size = vertical ? CGSize(width: lying.height, height: lying.width) : lying
                        for levels in patterns {
                            let layout = CompactVisualizer.layout(
                                style: style, levels: levels, size: size, vertical: vertical)
                            let context = "\(style) \(size) vertical=\(vertical)"
                            XCTAssertFalse(layout.isEmpty, context)
                            for rect in layout.primary + layout.secondary { assertInside(rect, size, context) }
                            for point in layout.curve + layout.peakCurve {
                                XCTAssertTrue(
                                    point.x >= -1e-6 && point.x <= size.width + 1e-6
                                        && point.y >= -1e-6 && point.y <= size.height + 1e-6, "\(context) \(point)")
                            }
                            for level in layout.primaryLevels { XCTAssertTrue((0...1).contains(level), context) }
                            switch style {
                            case .bars, .mirror: XCTAssertEqual(layout.primary.count, n, context)
                            case .wave:
                                XCTAssertEqual(layout.curve.count, n + 2, context)
                                XCTAssertEqual(layout.peakCurve.count, n + 2, context)
                            case .led:
                                XCTAssertEqual((layout.primary.count + layout.secondary.count) % n, 0, context)
                                XCTAssertGreaterThanOrEqual(
                                    layout.primary.count, n, "middle row always lit: \(context)")
                            }
                            checked += 1
                        }
                    }
                }
            }
            XCTAssertEqual(checked, VisualizerStyle.allCases.count * sizes.count * 2 * patterns.count)
            XCTAssertTrue(
                CompactVisualizer.layout(
                    style: .bars, levels: [], size: CGSize(width: 100, height: 20), vertical: false
                ).isEmpty)
            XCTAssertTrue(
                CompactVisualizer.layout(style: .wave, levels: [1], size: CGSize(width: 0, height: 20), vertical: true)
                    .isEmpty)
        }

        @Test func testUprightCompactVisualizerIsTheSamePictureTransposed() {
            let n = VisualizerGeometry.compactBarCount
            let levels = (0..<n).map { Float(($0 * 7) % 11) / 10 }
            for style in VisualizerStyle.allCases {
                let lying = CompactVisualizer.layout(
                    style: style, levels: levels, size: CGSize(width: 180, height: 20), vertical: false)
                let upright = CompactVisualizer.layout(
                    style: style, levels: levels, size: CGSize(width: 20, height: 180), vertical: true)
                XCTAssertEqual(lying.primary.count, upright.primary.count)
                for (a, b) in zip(lying.primary, upright.primary) {
                    XCTAssertEqual(a.minX, b.minY, accuracy: 1e-9)
                    XCTAssertEqual(a.minY, b.minX, accuracy: 1e-9)
                    XCTAssertEqual(a.width, b.height, accuracy: 1e-9)
                }
                for (a, b) in zip(lying.curve, upright.curve) {
                    XCTAssertEqual(a.x, b.y, accuracy: 1e-9)
                    XCTAssertEqual(a.y, b.x, accuracy: 1e-9)
                }
            }
            // Upright, the first bar is at the top and the run goes downwards.
            let upright = CompactVisualizer.layout(
                style: .bars, levels: levels, size: CGSize(width: 20, height: 180), vertical: true)
            for (a, b) in zip(upright.primary, upright.primary.dropFirst()) { XCTAssertLessThan(a.midY, b.midY) }
        }

        @Test func testCompactStylesReactToLevel() {
            let n = VisualizerGeometry.compactBarCount
            let size = CGSize(width: 180, height: 20)
            let quiet = Array(repeating: Float(0.1), count: n)
            let loud = Array(repeating: Float(0.95), count: n)
            let mirrorQuiet = CompactVisualizer.layout(style: .mirror, levels: quiet, size: size, vertical: false)
            let mirrorLoud = CompactVisualizer.layout(style: .mirror, levels: loud, size: size, vertical: false)
            for (q, l) in zip(mirrorQuiet.primary, mirrorLoud.primary) {
                XCTAssertLessThan(q.height, l.height)
                XCTAssertEqual(l.maxY, size.height, accuracy: 1e-9, "rises from the floor")
            }
            let waveQuiet = CompactVisualizer.layout(style: .wave, levels: quiet, size: size, vertical: false)
            let waveLoud = CompactVisualizer.layout(style: .wave, levels: loud, size: size, vertical: false)
            let middle = n / 2 + 1
            XCTAssertLessThan(
                waveQuiet.peakCurve[middle].y - waveQuiet.curve[middle].y,
                waveLoud.peakCurve[middle].y - waveLoud.curve[middle].y)
            let ledQuiet = CompactVisualizer.layout(
                style: .led, levels: Array(repeating: 0, count: n), size: size, vertical: false)
            let ledLoud = CompactVisualizer.layout(style: .led, levels: loud, size: size, vertical: false)
            XCTAssertEqual(ledQuiet.primary.count, n, "silence: one dotted line")
            XCTAssertGreaterThan(ledLoud.primary.count, ledQuiet.primary.count)
            XCTAssertEqual(CompactVisualizer.ledRows(dot: 3, gap: 1.8, height: 23), 5)
            XCTAssertEqual(
                CompactVisualizer.ledRows(dot: 3, gap: 1.8, height: 20), 3, "5 rows need 22.2 pt; never even")
            XCTAssertEqual(CompactVisualizer.ledRows(dot: 1, gap: 1, height: 200), 5, "at most 5")
            XCTAssertEqual(CompactVisualizer.ledRows(dot: 4, gap: 2.4, height: 12), 1)
            XCTAssertEqual(CompactVisualizer.ledRows(dot: 0, gap: 1, height: 20), 1)
        }

        // MARK: Live / Listening

        @Test func testActivityGateIgnoresShortGapsAndQuietPassages() {
            var gate = ActivityGate()
            var t: TimeInterval = 0
            func feed(_ level: Float, for seconds: TimeInterval, step: TimeInterval = 1.0 / 30) -> [Bool] {
                var states: [Bool] = []
                let end = t + seconds
                while t < end {
                    states.append(gate.update(level: level, now: t))
                    t += step
                }
                return states
            }
            XCTAssertFalse(feed(0, for: 1).contains(true))
            _ = feed(0.05, for: 0.3)
            XCTAssertTrue(gate.isActive, "music starts")
            // A 2 s gap between songs, and quiet passages hovering around the
            // threshold: never drops out.
            XCTAssertFalse(feed(0, for: 2).contains(false))
            XCTAssertFalse(feed(0.0025, for: 5).contains(false), "between off and on level counts as playing")
            var flips = 0
            var last = gate.isActive
            for i in 0..<600 {
                let state = gate.update(level: i % 3 == 0 ? 0.004 : 0.0001, now: t)
                if state != last {
                    flips += 1
                    last = state
                }
                t += 1.0 / 30
            }
            XCTAssertEqual(flips, 0, "flickering level never flips the status")
            // Real silence: off after the hold.
            let tail = feed(0, for: 3)
            XCTAssertTrue(tail.first == true && tail.last == false)
            // A single loud blip doesn't turn it on.
            _ = gate.update(level: 0.2, now: t)
            t += 0.03
            _ = gate.update(level: 0, now: t)
            XCTAssertFalse(gate.isActive)
            XCTAssertFalse(gate.update(level: .nan, now: t + 1))
            gate.reset()
            XCTAssertFalse(gate.isActive)
        }

        /// Random levels at random tick rates (8 Hz probe to 60 Hz): the
        /// gate only turns on after `riseDelay` of continuous signal, only off
        /// after `fallDelay` of continuous quiet, and gaps shorter than the
        /// hold never drop it.
        @Test func testActivityGateStress() {
            var rng = SystemRandomNumberGenerator()
            for round in 0..<40 {
                var gate = ActivityGate()
                var t: TimeInterval = Double(round)
                var loudStart: TimeInterval?
                var quietStart: TimeInterval?
                var transitions = 0
                for _ in 0..<4_000 {
                    let step = [1.0 / 60, 1.0 / 30, 1.0 / 8].randomElement(using: &rng)!
                    let roll = Float.random(in: 0...1, using: &rng)
                    let level: Float =
                        roll < 0.45
                        ? 0 : (roll < 0.6 ? 0.0028 : (roll < 0.62 ? .nan : Float.random(in: 0.004...0.5, using: &rng)))
                    let before = gate.isActive
                    let after = gate.update(level: level, now: t)
                    let finite = level.isFinite ? level : 0
                    if finite > gate.onLevel { loudStart = loudStart ?? t } else { loudStart = nil }
                    if finite < gate.offLevel { quietStart = quietStart ?? t } else { quietStart = nil }
                    if !before && after {
                        transitions += 1
                        XCTAssertNotNil(loudStart)
                        XCTAssertGreaterThanOrEqual(t - (loudStart ?? t), gate.riseDelay - 1e-9)
                        loudStart = nil
                    } else if before && !after {
                        transitions += 1
                        XCTAssertNotNil(quietStart)
                        XCTAssertGreaterThanOrEqual(t - (quietStart ?? t), gate.fallDelay - 1e-9)
                        quietStart = nil
                    }
                    t += step
                }
                XCTAssertGreaterThan(transitions, 0, "round \(round) exercised the gate")
            }

            // An album: songs with 0-2.4 s gaps, probe-rate ticks in the gaps.
            var gate = ActivityGate()
            var t: TimeInterval = 0
            var drops = 0
            for song in 0..<30 {
                for _ in 0..<(60 * 20) {
                    if !gate.update(level: 0.03, now: t) && t > 0.2 && song > 0 { drops += 1 }
                    t += 1.0 / 60
                }
                let gap = Double(song % 5) * 0.6
                var g = 0.0
                while g < gap {
                    if !gate.update(level: 0, now: t) { drops += 1 }
                    t += 1.0 / 8
                    g += 1.0 / 8
                }
            }
            XCTAssertEqual(drops, 0, "Listening never shows between songs")
        }

        /// Garbage in (NaN, infinity, negatives, huge, odd sizes): every
        /// compact layout stays finite and inside its box.
        @Test func testCompactVisualizerFuzz() {
            var rng = SystemRandomNumberGenerator()
            let specials: [Float] = [.nan, .infinity, -.infinity, -3, 0, 1, 7, .leastNonzeroMagnitude]
            for _ in 0..<400 {
                let count = Int.random(in: 0...64, using: &rng)
                let levels = (0..<count).map { _ in
                    Bool.random(using: &rng)
                        ? specials.randomElement(using: &rng)! : Float.random(in: 0...1, using: &rng)
                }
                let size = CGSize(
                    width: CGFloat.random(in: 0...400, using: &rng), height: CGFloat.random(in: 0...40, using: &rng))
                for style in VisualizerStyle.allCases {
                    for vertical in [false, true] {
                        let box = vertical ? CGSize(width: size.height, height: size.width) : size
                        let layout = CompactVisualizer.layout(
                            style: style, levels: levels, size: box, vertical: vertical)
                        for rect in layout.primary + layout.secondary {
                            assertInside(rect, box, "\(style) vertical \(vertical) \(box)")
                        }
                        for point in layout.curve + layout.peakCurve {
                            XCTAssertTrue(point.x.isFinite && point.y.isFinite)
                            XCTAssertTrue(
                                point.x >= -1e-6 && point.x <= box.width + 1e-6
                                    && point.y >= -1e-6 && point.y <= box.height + 1e-6,
                                "\(style) \(point) outside \(box)")
                        }
                    }
                }
            }
        }

        /// Exactly what Tools/release.sh writes (Python's json.dump, indent 2,
        /// escaped quotes and newlines in the notes).
        @Test func testReleaseScriptFeedParses() throws {
            let text = """
                {
                  "version": "1.1.0",
                  "url": "https://x.example/Cove-1.1.0.zip",
                  "sha256": "\(String(repeating: "a", count: 64))",
                  "notes": "Line \\"one\\"\\ntwo"
                }

                """
            let feed = try #require(UpdateFeed(json: Data(text.utf8)))
            XCTAssertEqual(feed.version.description, "1.1.0")
            XCTAssertEqual(feed.notes, "Line \"one\"\ntwo")
            XCTAssertEqual(feed.downloadURL.absoluteString, "https://x.example/Cove-1.1.0.zip")
            XCTAssertTrue(feed.isNewer(than: "1.0.0"))
            XCTAssertFalse(feed.isNewer(than: "1.1"))
        }

        // MARK: Banners

        @Test func testBannerQueueUpdatesLevelsInPlaceAndQueuesAlerts() {
            var queue = BannerQueue()
            queue.post(.volume(level: 0.5, muted: false), now: 0)
            XCTAssertEqual(queue.current, .volume(level: 0.5, muted: false))
            let serial = queue.serial
            queue.post(.volume(level: 0.56, muted: false), now: 1)
            XCTAssertEqual(queue.current, .volume(level: 0.56, muted: false), "same kind updates in place")
            XCTAssertGreaterThan(queue.serial, serial)
            XCTAssertEqual(queue.hideAt, 1 + 1.6, accuracy: 1e-9, "and stays longer")
            queue.post(.charging(percent: 80), now: 1.2)
            XCTAssertEqual(queue.pending, [.charging(percent: 80)], "alerts wait behind the meter")
            queue.post(.charging(percent: 81), now: 1.3)
            XCTAssertEqual(queue.pending, [.charging(percent: 81)], "newest of a kind only")
            XCTAssertFalse(queue.expire(now: 2))
            XCTAssertTrue(queue.expire(now: 2.7))
            XCTAssertEqual(queue.current, .charging(percent: 81))
            // A key press interrupts the alert, which comes back afterwards.
            queue.post(.brightness(level: 0.3), now: 3)
            XCTAssertEqual(queue.current, .brightness(level: 0.3))
            XCTAssertEqual(queue.pending.first, .charging(percent: 81))
            XCTAssertTrue(queue.expire(now: 4.7))
            XCTAssertEqual(queue.current, .charging(percent: 81))
            XCTAssertTrue(queue.expire(now: 10))
            XCTAssertNil(queue.current)
            XCTAssertNil(queue.nextDeadline)
            for i in 0..<10 { queue.post(.timerFinished(label: "\(i)"), now: 20) }
            XCTAssertTrue(queue.pending.count <= BannerQueue.maximumPending)
            queue.clear()
            XCTAssertNil(queue.current)
            XCTAssertTrue(queue.pending.isEmpty)
        }

        @Test func testBannerTextAndSymbols() {
            XCTAssertEqual(IslandBanner.volume(level: 0.5, muted: false).title, "50%")
            XCTAssertEqual(IslandBanner.volume(level: 0.5, muted: true).title, "Muted")
            XCTAssertEqual(IslandBanner.volume(level: 0.5, muted: true).level, 0)
            XCTAssertEqual(IslandBanner.volume(level: 0, muted: false).symbolName, "speaker.slash.fill")
            XCTAssertEqual(IslandBanner.volume(level: 0.9, muted: false).symbolName, "speaker.wave.3.fill")
            XCTAssertEqual(IslandBanner.brightness(level: .nan).level, 0)
            XCTAssertEqual(IslandBanner.brightness(level: 3).title, "100%")
            XCTAssertEqual(IslandBanner.charging(percent: 42).title, "Charging · 42%")
            XCTAssertEqual(IslandBanner.charging(percent: nil).title, "Charging")
            XCTAssertNil(IslandBanner.charging(percent: 1).level)
            XCTAssertEqual(
                IslandBanner.audioDevice(name: "Test AirPods Pro", isHeadphones: true).symbolName, "airpodspro")
            XCTAssertEqual(IslandBanner.audioDevice(name: "AirPods Max", isHeadphones: true).symbolName, "airpodsmax")
            XCTAssertEqual(IslandBanner.audioDevice(name: "WH-1000XM5", isHeadphones: true).symbolName, "headphones")
            XCTAssertEqual(IslandBanner.audioDevice(name: "HomePod", isHeadphones: false).subtitle, "Connected")
            XCTAssertEqual(IslandBanner.timerFinished(label: "5 Minute Timer").subtitle, "Done")
        }

        // MARK: Calendar and timer

        @Test func testScreenFollowerWaitsAndNeverMovesAnOpenIsland() {
            let frames = [
                CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: -200, width: 2560, height: 1440),
            ]
            var follower = ScreenFollower(delay: 0.45)
            follower.settle(on: 0)
            XCTAssertNil(follower.update(pointer: CGPoint(x: 100, y: 100), frames: frames, islandOpen: false, now: 0))
            XCTAssertNil(follower.update(pointer: CGPoint(x: 2000, y: 100), frames: frames, islandOpen: false, now: 1))
            XCTAssertEqual(follower.pendingDeadline ?? 0, 1.45, accuracy: 1e-9)
            XCTAssertNil(
                follower.update(pointer: CGPoint(x: 2000, y: 100), frames: frames, islandOpen: false, now: 1.3))
            XCTAssertEqual(
                follower.update(pointer: CGPoint(x: 2100, y: 300), frames: frames, islandOpen: false, now: 1.5), 1)
            follower.settle(on: 1)
            // Crossing back briefly: no move.
            XCTAssertNil(follower.update(pointer: CGPoint(x: 10, y: 10), frames: frames, islandOpen: false, now: 2))
            XCTAssertNil(follower.update(pointer: CGPoint(x: 2000, y: 10), frames: frames, islandOpen: false, now: 2.6))
            XCTAssertNil(follower.update(pointer: CGPoint(x: 10, y: 10), frames: frames, islandOpen: true, now: 3))
            XCTAssertNil(follower.update(pointer: CGPoint(x: 10, y: 10), frames: frames, islandOpen: true, now: 9))
            XCTAssertNil(follower.update(pointer: CGPoint(x: -500, y: 10), frames: frames, islandOpen: false, now: 10))
            XCTAssertEqual(
                ScreenFollower.screenIndex(containing: CGPoint(x: 1512, y: 10), in: frames), 0, "shared edge: first")
            XCTAssertEqual(DisplayPreference(persisted: "followMouse"), .followMouse)
            XCTAssertEqual(DisplayPreference(persisted: "nope"), .automatic)
        }

        // MARK: Gentle mode

        @Test func testGentlePolicy() {
            let off = GentlePolicy()
            XCTAssertEqual(off.motionScale(hour: 23), 1)
            XCTAssertEqual(off.effectiveProfile(.battery), .battery)
            let calm = GentlePolicy(calmAtNight: true, nightStartHour: 22, nightEndHour: 7, saveBattery: true)
            XCTAssertTrue(calm.isNight(hour: 23))
            XCTAssertTrue(calm.isNight(hour: 0))
            XCTAssertTrue(calm.isNight(hour: 6))
            XCTAssertFalse(calm.isNight(hour: 7))
            XCTAssertFalse(calm.isNight(hour: 12))
            XCTAssertTrue(calm.isNight(hour: -1), "wraps")
            XCTAssertLessThan(calm.motionScale(hour: 2), 1)
            XCTAssertLessThan(calm.intensity(hour: 2), 1)
            XCTAssertEqual(calm.motionScale(hour: 14), 1)
            XCTAssertEqual(calm.effectiveProfile(.battery), .lowPower)
            XCTAssertEqual(calm.effectiveProfile(.normal), .normal)
            XCTAssertFalse(GentlePolicy(calmAtNight: true, nightStartHour: 5, nightEndHour: 5).isNight(hour: 5))
            XCTAssertTrue(GentlePolicy(calmAtNight: true, nightStartHour: 1, nightEndHour: 5).isNight(hour: 3))
            XCTAssertEqual(GentlePolicy(nightStartHour: 99, nightEndHour: -4).nightStartHour, 23)
        }

        // MARK: Updates

        @Test func testVersionsAndUpdateFeed() {
            XCTAssertTrue(AppVersion("1.0.0")! < AppVersion("1.0.1")!)
            XCTAssertTrue(AppVersion("1.9")! < AppVersion("1.10")!)
            XCTAssertTrue(AppVersion("v2.0")! == AppVersion("2")!)
            XCTAssertTrue(AppVersion("1.2.0-beta")! == AppVersion("1.2")!)
            XCTAssertNil(AppVersion("one"))
            XCTAssertNil(AppVersion("1..2"))
            XCTAssertNil(AppVersion(""))
            let sum = String(repeating: "ab", count: 32)
            let good =
                #"{"version":"1.1.0","url":"https://example.com/Cove-1.1.0.zip","sha256":"\#(sum)","notes":"Faster"}"#
            let feed = UpdateFeed(json: Data(good.utf8))
            XCTAssertEqual(feed?.version.description, "1.1.0", "shown as written")
            XCTAssertTrue(AppVersion("1.1.0")! == AppVersion("1.1")!, "but compared with zero padding")
            XCTAssertFalse(AppVersion("1.1.0")! < AppVersion("1.1")!)
            XCTAssertEqual(feed?.notes, "Faster")
            XCTAssertEqual(feed?.isNewer(than: "1.0.0"), true)
            XCTAssertEqual(feed?.isNewer(than: "1.1"), false)
            XCTAssertEqual(feed?.isNewer(than: "2.0"), false)
            XCTAssertNil(
                UpdateFeed(json: Data(good.replacingOccurrences(of: "https://", with: "http://").utf8)), "https only")
            XCTAssertNil(
                UpdateFeed(json: Data(good.replacingOccurrences(of: sum, with: "abc").utf8)), "needs a checksum")
            XCTAssertNil(UpdateFeed(json: Data("not json".utf8)))
            let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
            XCTAssertTrue(UpdateFeed.isCheckDue(lastCheck: nil, now: now))
            XCTAssertFalse(UpdateFeed.isCheckDue(lastCheck: now.addingTimeInterval(-3600), now: now))
            XCTAssertTrue(UpdateFeed.isCheckDue(lastCheck: now.addingTimeInterval(-90_000), now: now))
            XCTAssertTrue(
                UpdateFeed.isCheckDue(lastCheck: now.addingTimeInterval(3600), now: now), "clock went backwards")
        }
    }
}

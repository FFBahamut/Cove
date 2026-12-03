import Foundation
import Testing

@testable import CoveCore

// Tests for visualizer auto-gain and for dragging the island.
extension CoveSuite {
    /// 2.2: the visualizer filling its height at any volume, dragging
    /// without relayout, and the idle island's default delay.
    struct LevelAndDragTests {
        // MARK: AutoGain

        @Test func testAutoGainStartsAtZeroAndRisesSlowly() {
            var gain = AutoGain()
            XCTAssertEqual(gain.boost, 0)
            // Peak 30 dB under the ceiling wants the full 24 dB - over 4 s.
            for _ in 0..<2 { gain.update(peakDecibels: -40, ceiling: -10, deltaTime: 0.5) }
            XCTAssertEqual(gain.boost, AutoGain.release, accuracy: 1e-4)
            for _ in 0..<20 { gain.update(peakDecibels: -40, ceiling: -10, deltaTime: 0.5) }
            XCTAssertEqual(gain.boost, AutoGain.maximumBoost, accuracy: 1e-4)
        }

        @Test func testAutoGainSettlesWithHeadroom() {
            var gain = AutoGain()
            for _ in 0..<100 { gain.update(peakDecibels: -24, ceiling: -10, deltaTime: 0.1) }
            // -24 lifted by 10 lands headroom (4 dB) under the -10 ceiling.
            XCTAssertEqual(gain.boost, 10, accuracy: 1e-4)
        }

        @Test func testAutoGainDropsAtOnceForLouderAudio() {
            var gain = AutoGain()
            for _ in 0..<100 { gain.update(peakDecibels: -40, ceiling: -10, deltaTime: 0.1) }
            XCTAssertEqual(gain.boost, 24, accuracy: 1e-4)
            gain.update(peakDecibels: -12, ceiling: -10, deltaTime: 1.0 / 60)
            XCTAssertEqual(gain.boost, 0, accuracy: 1e-4)
        }

        @Test func testAutoGainFreezesInSilenceAndIgnoresGarbage() {
            var gain = AutoGain()
            for _ in 0..<20 { gain.update(peakDecibels: -30, ceiling: -10, deltaTime: 0.1) }
            let held = gain.boost
            XCTAssertGreaterThan(held, 0)
            gain.update(peakDecibels: -90, ceiling: -10, deltaTime: 5)
            gain.update(peakDecibels: .nan, ceiling: -10, deltaTime: 0.1)
            gain.update(peakDecibels: -30, ceiling: -10, deltaTime: .infinity)
            gain.update(peakDecibels: -30, ceiling: -10, deltaTime: 0)
            gain.update(peakDecibels: -30, ceiling: -10, deltaTime: -1)
            XCTAssertEqual(gain.boost, held)
        }

        @Test func testAutoGainCapsLongGaps() {
            var gain = AutoGain()
            // A stalled clock (sleep, a hitch) reporting 10 s still only
            // earns half a second's worth.
            gain.update(peakDecibels: -40, ceiling: -10, deltaTime: 10)
            XCTAssertEqual(gain.boost, AutoGain.release * 0.5, accuracy: 1e-4)
            gain.reset()
            XCTAssertEqual(gain.boost, 0)
        }

        // MARK: Analyzer with AutoGain

        private func quietTone(_ analyzer: SpectrumAnalyzer, seconds: Double) {
            let frames = Int(seconds * 60)
            var phase = 0.0
            let step = 2 * Double.pi * 1_000 / 48_000
            for _ in 0..<frames {
                var chunk = [Float](repeating: 0, count: 800)
                for i in chunk.indices {
                    chunk[i] = 0.01 * Float(sin(phase))
                    phase += step
                }
                chunk.withUnsafeBufferPointer { analyzer.push($0) }
                analyzer.analyze(deltaTime: 1.0 / 60)
            }
        }

        @Test func testQuietMusicFillsTheHeightOnlyWithAutoGain() throws {
            let plain = try SpectrumAnalyzer(configuration: SpectrumConfiguration())
            let gained = try SpectrumAnalyzer(configuration: SpectrumConfiguration(autoGain: true))
            quietTone(plain, seconds: 6)
            quietTone(gained, seconds: 6)
            let plainPeak = plain.bands.max() ?? 0
            let gainedPeak = gained.bands.max() ?? 0
            XCTAssertEqual(plain.gain.boost, 0)
            XCTAssertGreaterThan(gained.gain.boost, 10)
            XCTAssertGreaterThan(gainedPeak, plainPeak + 0.2)
            XCTAssertLessThanOrEqual(gainedPeak, 1)
            for value in gained.bands {
                XCTAssertTrue(value.isFinite && value >= 0 && value <= 1)
            }
            // The same band peaks either way: gain moves the window, not the shape.
            XCTAssertEqual(plain.bands.firstIndex(of: plainPeak), gained.bands.firstIndex(of: gainedPeak))
            gained.reset()
            XCTAssertEqual(gained.gain.boost, 0)
        }

        @Test func testSilenceDoesNotEarnBoost() throws {
            let analyzer = try SpectrumAnalyzer(configuration: SpectrumConfiguration(autoGain: true))
            for _ in 0..<600 {
                analyzer.pushSilence(count: 800)
                analyzer.analyze(deltaTime: 1.0 / 60)
            }
            XCTAssertEqual(analyzer.gain.boost, 0)
            XCTAssertTrue(analyzer.bands.allSatisfy { $0 == 0 })
        }

        // MARK: Dragging

        static let plainScreen: ScreenDescriptor = {
            let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            return ScreenDescriptor(
                frame: frame,
                visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
        }()

        @Test func testDragWithinOneRegionKeepsTheLocalLayout() {
            let layout = NotchGeometry.layout(for: Self.plainScreen)
            for length in [CGFloat(228), 320] {
                let a = NotchMetrics(
                    layout: layout, style: .floating,
                    placement: IslandPlacement(horizontal: .center, vertical: .top, x: 0.5, y: 0.9)
                )
                .with(activityLength: length)
                let b = a.with(placement: IslandPlacement(horizontal: .center, vertical: .top, x: 0.47, y: 0.85))
                XCTAssertTrue(a.sharesLocalLayout(with: a, in: layout))
                XCTAssertTrue(b.sharesLocalLayout(with: a, in: layout), "\(length)")
                XCTAssertNotEqual(a.panelFrame(in: layout).origin, b.panelFrame(in: layout).origin)
                XCTAssertEqual(a.panelFrame(in: layout).size, b.panelFrame(in: layout).size)
            }
        }

        @Test func testCrossingIntoAnotherRegionNeedsRelayout() {
            let layout = NotchGeometry.layout(for: Self.plainScreen)
            let center = NotchMetrics(
                layout: layout, style: .floating,
                placement: IslandPlacement(horizontal: .center, vertical: .top, x: 0.5, y: 0.9))
            for other in [
                IslandPlacement(horizontal: .left, vertical: .top, x: 0.2, y: 0.9),
                IslandPlacement(horizontal: .center, vertical: .bottom, x: 0.5, y: 0.1),
                IslandPlacement.leftSide, IslandPlacement.rightSide,
            ] {
                XCTAssertFalse(center.with(placement: other).sharesLocalLayout(with: center, in: layout), "\(other)")
            }
            // A capsule of another length is never "the same picture".
            XCTAssertFalse(center.with(activityLength: 320).sharesLocalLayout(with: center, in: layout))
            // Nor is the attached style.
            let attached = NotchMetrics(layout: layout, style: .attached)
            XCTAssertFalse(attached.sharesLocalLayout(with: center, in: layout))
        }

        // MARK: Album pulse

        @Test func testCoverPulsesHarderThanTheCapsuleButStaysBounded() {
            for strength in BeatPulse.strengths where strength > 0 {
                let cover = BeatPulse.coverScale(drive: 0.7, strength: strength, motion: 1)
                let capsule = BeatPulse.scale(drive: 0.7, strength: strength, motion: 1)
                XCTAssertGreaterThan(cover, capsule)
            }
            XCTAssertEqual(BeatPulse.coverScale(drive: 0.7, strength: 1, motion: 1), 1.0525, accuracy: 1e-6)
            XCTAssertLessThanOrEqual(BeatPulse.coverScale(drive: 1, strength: 9, motion: 1), 1.09)
            XCTAssertEqual(BeatPulse.coverScale(drive: 1, strength: 0, motion: 1), 1)
            XCTAssertEqual(BeatPulse.coverScale(drive: 1, strength: 1, motion: 0), 1)
            XCTAssertEqual(BeatPulse.coverScale(drive: .nan, strength: 1, motion: 1), 1)
        }

        // MARK: Idle hide

        @Test func testIdleHideDefaultsToFiveSeconds() {
            XCTAssertEqual(IdleHideTimer.defaultDelay, 5)
            XCTAssertTrue(IdleHideTimer.choices.contains(IdleHideTimer.defaultDelay))
            var timer = IdleHideTimer(delay: IdleHideTimer.defaultDelay)
            timer.update(idle: true, now: 100)
            XCTAssertFalse(timer.isHidden)
            timer.update(idle: true, now: 104.9)
            XCTAssertFalse(timer.isHidden)
            timer.update(idle: true, now: 105)
            XCTAssertTrue(timer.isHidden)
        }
    }
}

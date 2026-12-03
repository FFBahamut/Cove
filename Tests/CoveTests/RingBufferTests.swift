import CCove
import Dispatch
import Foundation
import Testing

@testable import CoveCore

// Tests for the lock-free SPSC ring buffer and its C atomics shim.
extension CoveSuite {
    struct RingBufferTests {
        // MARK: - Helpers

        private func write(_ values: [Float], to ring: SPSCRingBuffer) -> Int {
            values.withUnsafeBufferPointer { ring.write($0) }
        }

        private func read(_ count: Int, from ring: SPSCRingBuffer) -> [Float] {
            var out = [Float](repeating: -1, count: count)
            let n = out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: count) }
            return Array(out.prefix(n))
        }

        private func readLatest(_ count: Int, from ring: SPSCRingBuffer) -> [Float] {
            var out = [Float](repeating: -1, count: count)
            let n = out.withUnsafeMutableBufferPointer { ring.readLatest(into: $0.baseAddress!, maxCount: count) }
            return Array(out.prefix(n))
        }

        // MARK: - Basics

        @Test func testAtomicsShimLinks() {
            XCTAssertEqual(cove_atomics_abi_version_proxy(), 1)
        }

        @Test func testCapacityRoundsUpToPowerOfTwo() {
            XCTAssertEqual(SPSCRingBuffer(minimumCapacity: 1).capacity, 2)
            XCTAssertEqual(SPSCRingBuffer(minimumCapacity: 5).capacity, 8)
            XCTAssertEqual(SPSCRingBuffer(minimumCapacity: 1024).capacity, 1024)
            XCTAssertEqual(SPSCRingBuffer(minimumCapacity: 1025).capacity, 2048)
            XCTAssertEqual(SPSCRingBuffer(minimumCapacity: -10).capacity, 2)
        }

        @Test func testFIFOOrder() {
            let ring = SPSCRingBuffer(minimumCapacity: 16)
            XCTAssertEqual(write([1, 2, 3, 4, 5], to: ring), 5)
            XCTAssertEqual(ring.availableToRead, 5)
            XCTAssertEqual(ring.availableToWrite, 11)
            XCTAssertEqual(read(3, from: ring), [1, 2, 3])
            XCTAssertEqual(read(10, from: ring), [4, 5])
            XCTAssertEqual(ring.availableToRead, 0)
        }

        @Test func testWrapAroundReadsAndWrites() {
            let ring = SPSCRingBuffer(minimumCapacity: 8)
            XCTAssertEqual(write([1, 2, 3, 4, 5, 6], to: ring), 6)
            XCTAssertEqual(read(6, from: ring), [1, 2, 3, 4, 5, 6])
            // Physical slots 6,7,0,1,2,3 - crosses the end of storage.
            XCTAssertEqual(write([7, 8, 9, 10, 11, 12], to: ring), 6)
            XCTAssertEqual(read(4, from: ring), [7, 8, 9, 10])
            XCTAssertEqual(write([13, 14, 15, 16], to: ring), 4)
            XCTAssertEqual(read(8, from: ring), [11, 12, 13, 14, 15, 16])
        }

        @Test func testManyWrapCyclesKeepOrder() {
            let ring = SPSCRingBuffer(minimumCapacity: 8)
            var next: Float = 0
            var expected: Float = 0
            for cycle in 0..<1_000 {
                let chunk = (cycle % 7) + 1
                let values = (0..<chunk).map { _ -> Float in
                    defer { next += 1 }
                    return next
                }
                XCTAssertEqual(write(values, to: ring), chunk)
                for value in read(chunk, from: ring) {
                    XCTAssertEqual(value, expected)
                    expected += 1
                }
            }
        }

        // MARK: - Overflow / underflow

        @Test func testOverflowDropsNewestAndCounts() {
            let ring = SPSCRingBuffer(minimumCapacity: 8)
            let values = (1...12).map(Float.init)
            XCTAssertEqual(write(values, to: ring), 8)
            XCTAssertEqual(ring.droppedSampleCount, 4)
            XCTAssertEqual(ring.availableToWrite, 0)
            XCTAssertEqual(write([99], to: ring), 0)
            XCTAssertEqual(ring.droppedSampleCount, 5)
            XCTAssertEqual(read(8, from: ring), (1...8).map(Float.init), "unread data must never be overwritten")
        }

        @Test func testUnderflowReturnsZeroAndLeavesDestinationUntouched() {
            let ring = SPSCRingBuffer(minimumCapacity: 8)
            var destination: [Float] = [42, 42, 42]
            let n = destination.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: 3) }
            XCTAssertEqual(n, 0)
            XCTAssertEqual(destination, [42, 42, 42])
            let latest = destination.withUnsafeMutableBufferPointer {
                ring.readLatest(into: $0.baseAddress!, maxCount: 3)
            }
            XCTAssertEqual(latest, 0)
            XCTAssertEqual(destination, [42, 42, 42])
        }

        @Test func testZeroAndNegativeCountsAreNoOps() {
            let ring = SPSCRingBuffer(minimumCapacity: 8)
            var sample: Float = 1
            XCTAssertEqual(ring.write(&sample, count: 0), 0)
            XCTAssertEqual(ring.write(&sample, count: -3), 0)
            XCTAssertEqual(ring.read(into: &sample, count: 0), 0)
            XCTAssertEqual(ring.readLatest(into: &sample, maxCount: -1), 0)
            XCTAssertEqual(ring.write(UnsafeBufferPointer<Float>(start: nil, count: 0)), 0)
            XCTAssertEqual(ring.availableToRead, 0)
        }

        @Test func testReadLatestSkipsOlderSamples() {
            let ring = SPSCRingBuffer(minimumCapacity: 16)
            _ = write((1...10).map(Float.init), to: ring)
            XCTAssertEqual(readLatest(4, from: ring), [7, 8, 9, 10])
            XCTAssertEqual(ring.availableToRead, 0)
            _ = write([11, 12], to: ring)
            XCTAssertEqual(readLatest(4, from: ring), [11, 12])
        }

        @Test func testReadLatestAcrossWrapBoundary() {
            let ring = SPSCRingBuffer(minimumCapacity: 8)
            _ = write([0, 0, 0, 0, 0, 0], to: ring)
            _ = read(6, from: ring)
            _ = write([1, 2, 3, 4, 5, 6, 7], to: ring)  // wraps physically
            XCTAssertEqual(readLatest(5, from: ring), [3, 4, 5, 6, 7])
        }

        @Test func testDiscardAll() {
            let ring = SPSCRingBuffer(minimumCapacity: 8)
            _ = write([1, 2, 3], to: ring)
            ring.discardAll()
            XCTAssertEqual(ring.availableToRead, 0)
            XCTAssertEqual(ring.availableToWrite, 8)
            _ = write([4], to: ring)
            XCTAssertEqual(read(4, from: ring), [4])
        }

        // MARK: - Concurrency stress

        /// Single producer, single consumer, 250 000 sequential samples through a
        /// small buffer (constant wrap-around and back-pressure).
        /// Every sample must arrive exactly once, in order, uncorrupted.
        @Test func testConcurrentProducerConsumerStressPreservesSequence() {
            let total = 250_000
            let ring = SPSCRingBuffer(minimumCapacity: 1_024)
            let result = StressResult()
            let group = DispatchGroup()

            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                var chunk = [Float](repeating: 0, count: 61)
                var next = 0
                while next < total {
                    let n = min(chunk.count, total - next)
                    for i in 0..<n { chunk[i] = Float(next + i) }
                    var offset = 0
                    while offset < n {
                        let written = chunk.withUnsafeBufferPointer { buffer in
                            ring.write(buffer.baseAddress! + offset, count: n - offset)
                        }
                        offset += written
                        if written == 0 { sched_yield() }
                    }
                    next += n
                }
            }

            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                var buffer = [Float](repeating: 0, count: 97)
                var expected = 0
                var errors = 0
                while expected < total {
                    let n = buffer.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: $0.count) }
                    if n == 0 {
                        sched_yield()
                        continue
                    }
                    for i in 0..<n where buffer[i] != Float(expected + i) { errors += 1 }
                    expected += n
                }
                result.received = expected
                result.errors = errors
            }

            XCTAssertEqual(group.wait(timeout: .now() + 60), .success, "stress test deadlocked or timed out")
            XCTAssertEqual(result.received, total)
            XCTAssertEqual(result.errors, 0)
            XCTAssertEqual(ring.availableToRead, 0)
        }

        /// Producer never waits (drops on overflow), consumer uses readLatest.
        /// Every window must be a contiguous ascending run -> no torn reads.
        @Test func testConcurrentReadLatestNeverReturnsTornWindows() {
            let total = 200_000
            let ring = SPSCRingBuffer(minimumCapacity: 2_048)
            let result = StressResult()
            let done = AtomicFlag()
            let group = DispatchGroup()

            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                var chunk = [Float](repeating: 0, count: 128)
                var next = 0
                while next < total {
                    for i in 0..<chunk.count { chunk[i] = Float(next + i) }
                    // Only advance by what was accepted so values stay unique.
                    let written = chunk.withUnsafeBufferPointer { ring.write($0) }
                    next += written
                    if written == 0 { sched_yield() }
                }
                done.set()
            }

            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                var window = [Float](repeating: 0, count: 512)
                var errors = 0
                var lastSeen: Float = -1
                var windows = 0
                while true {
                    let finished = done.isSet
                    let n = window.withUnsafeMutableBufferPointer {
                        ring.readLatest(into: $0.baseAddress!, maxCount: $0.count)
                    }
                    if n > 0 {
                        windows += 1
                        if window[0] <= lastSeen { errors += 1 }
                        for i in 1..<n where window[i] != window[i - 1] + 1 { errors += 1 }
                        lastSeen = window[n - 1]
                    } else if finished {
                        break
                    } else {
                        sched_yield()
                    }
                }
                result.errors = errors
                result.received = windows
                result.lastValue = lastSeen
            }

            XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
            XCTAssertEqual(result.errors, 0)
            XCTAssertGreaterThan(result.received, 0)
            // The producer stops after writing at least `total` values (its last
            // chunk may overshoot by < 128); the consumer must see the very last one.
            XCTAssertGreaterThanOrEqual(result.lastValue, Float(total - 1))
            XCTAssertLessThan(result.lastValue, Float(total + 128))
        }
    }
}

/// Results written by exactly one worker thread and read only after
/// `DispatchGroup.wait` (which establishes happens-before).
private final class StressResult: @unchecked Sendable {
    var received = 0
    var errors = 0
    var lastValue: Float = 0
}

/// Minimal release/acquire flag for the test harness (uses the same C shim).
private final class AtomicFlag: @unchecked Sendable {
    private let storage = UnsafeMutablePointer<Int64>.allocate(capacity: 1)
    init() { storage.initialize(to: 0) }
    deinit { storage.deallocate() }
    func set() { cove_atomic_store_release(storage, 1) }
    var isSet: Bool { cove_atomic_load_acquire(storage) == 1 }
}

private func cove_atomics_abi_version_proxy() -> Int32 {
    cove_atomics_abi_version()
}

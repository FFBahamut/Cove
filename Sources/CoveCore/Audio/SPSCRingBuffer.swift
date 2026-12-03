import CCove

/// Lock-free single-producer / single-consumer ring of Float samples.
///
/// Capacity is a power of two. The read/write counters are 64-bit and never
/// wrap in practice; the producer publishes with a release store and the
/// consumer reads with an acquire load (and vice versa for freeing space).
/// Each counter sits on its own 128-byte line to avoid false sharing.
///
/// `write` and `read` never allocate, lock or call into ObjC, so `write` is
/// safe on the audio thread. When full, new samples are dropped and counted
/// rather than overwriting unread data.
///
/// One producer thread and one consumer thread only - that's the reason for
/// `@unchecked Sendable`. In the app the SCK sample queue writes and the main
/// thread reads.
public final class SPSCRingBuffer: @unchecked Sendable {
    /// Usable capacity in samples (always a power of two, >= 2).
    public let capacity: Int

    private let mask: Int64
    private let storage: UnsafeMutablePointer<Float>
    private let writeIndex: UnsafeMutablePointer<Int64>
    private let readIndex: UnsafeMutablePointer<Int64>
    private let dropped: UnsafeMutablePointer<Int64>

    private static let cacheLine = 128
    private static let maximumCapacity = 1 << 26

    /// - Parameter minimumCapacity: requested capacity; rounded up to the next
    ///   power of two and clamped to `2 ... 2^26` samples.
    public init(minimumCapacity: Int) {
        let requested = min(max(minimumCapacity, 2), Self.maximumCapacity)
        var cap = 2
        while cap < requested { cap <<= 1 }
        capacity = cap
        mask = Int64(cap - 1)

        storage = UnsafeMutablePointer<Float>.allocate(capacity: cap)
        storage.initialize(repeating: 0, count: cap)

        writeIndex = Self.allocateCounter()
        readIndex = Self.allocateCounter()
        dropped = Self.allocateCounter()
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
        Self.deallocateCounter(writeIndex)
        Self.deallocateCounter(readIndex)
        Self.deallocateCounter(dropped)
    }

    // MARK: - Introspection

    /// Samples currently readable. Exact from the consumer's point of view,
    /// a lower bound from the producer's.
    public var availableToRead: Int {
        let w = cove_atomic_load_acquire(writeIndex)
        let r = cove_atomic_load_acquire(readIndex)
        return Int(max(0, min(w - r, Int64(capacity))))
    }

    /// Free slots. Exact from the producer's point of view.
    public var availableToWrite: Int {
        capacity - availableToRead
    }

    /// Total samples rejected because the buffer was full.
    public var droppedSampleCount: Int {
        Int(cove_atomic_load_relaxed(dropped))
    }

    // MARK: - Producer (real-time safe)

    /// Copies up to `count` samples into the buffer.
    /// - Returns: number of samples actually written (`< count` on overflow).
    @discardableResult
    @inline(__always)
    public func write(_ source: UnsafePointer<Float>, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let w = cove_atomic_load_relaxed(writeIndex)  // producer owns writeIndex
        let r = cove_atomic_load_acquire(readIndex)  // see consumer's freed slots
        let free = capacity - Int(w - r)
        let n = min(count, max(free, 0))
        if n < count {
            _ = cove_atomic_fetch_add_relaxed(dropped, Int64(count - n))
        }
        guard n > 0 else { return 0 }

        let start = Int(w & mask)
        let first = min(n, capacity - start)
        (storage + start).update(from: source, count: first)
        if n > first {
            storage.update(from: source + first, count: n - first)
        }
        cove_atomic_store_release(writeIndex, w + Int64(n))  // publish
        return n
    }

    /// Convenience overload for buffer pointers.
    @discardableResult
    public func write(_ source: UnsafeBufferPointer<Float>) -> Int {
        guard let base = source.baseAddress else { return 0 }
        return write(base, count: source.count)
    }

    // MARK: - Consumer (real-time safe)

    /// Reads up to `count` of the oldest samples (FIFO order).
    /// - Returns: number of samples copied into `destination`.
    @discardableResult
    @inline(__always)
    public func read(into destination: UnsafeMutablePointer<Float>, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let r = cove_atomic_load_relaxed(readIndex)  // consumer owns readIndex
        let w = cove_atomic_load_acquire(writeIndex)  // see producer's samples
        let available = Int(w - r)
        let n = min(count, available)
        guard n > 0 else { return 0 }
        copyOut(from: r, count: n, into: destination)
        cove_atomic_store_release(readIndex, r + Int64(n))  // free the slots
        return n
    }

    /// Reads the newest `maxCount` samples, discarding anything older.
    /// Ideal for visualizers that only care about the most recent window.
    /// - Returns: number of samples copied (0 if nothing new arrived).
    @discardableResult
    @inline(__always)
    public func readLatest(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        guard maxCount > 0 else { return 0 }
        let r = cove_atomic_load_relaxed(readIndex)
        let w = cove_atomic_load_acquire(writeIndex)
        let available = Int(w - r)
        guard available > 0 else { return 0 }
        let n = min(available, maxCount)
        let start = r + Int64(available - n)
        copyOut(from: start, count: n, into: destination)
        cove_atomic_store_release(readIndex, w)
        return n
    }

    /// Drops every readable sample (consumer side).
    public func discardAll() {
        let w = cove_atomic_load_acquire(writeIndex)
        cove_atomic_store_release(readIndex, w)
    }

    // MARK: - Private

    @inline(__always)
    private func copyOut(from logicalIndex: Int64, count n: Int, into destination: UnsafeMutablePointer<Float>) {
        let start = Int(logicalIndex & mask)
        let first = min(n, capacity - start)
        destination.update(from: storage + start, count: first)
        if n > first {
            (destination + first).update(from: storage, count: n - first)
        }
    }

    private static func allocateCounter() -> UnsafeMutablePointer<Int64> {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: cacheLine, alignment: cacheLine)
        let counter = raw.bindMemory(to: Int64.self, capacity: 1)
        counter.initialize(to: 0)
        return counter
    }

    private static func deallocateCounter(_ counter: UnsafeMutablePointer<Int64>) {
        counter.deinitialize(count: 1)
        UnsafeMutableRawPointer(counter).deallocate()
    }
}

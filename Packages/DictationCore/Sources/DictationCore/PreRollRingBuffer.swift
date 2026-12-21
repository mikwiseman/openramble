import Foundation

/// Thread-safe, lock-protected circular `Float` PCM ring buffer for pre-roll
/// audio capture (default 400 ms at 16 kHz = 6,400 samples).
///
/// The backing array is allocated once in `init`; `append(_:)` performs zero
/// heap allocations on the real-time audio callback path.
public final class PreRollRingBuffer: @unchecked Sendable {
    public static let defaultSampleRate = 16_000
    public static let defaultDurationSeconds: TimeInterval = 0.4

    public let capacity: Int
    public let sampleRate: Int

    private let lock = NSLock()
    private var storage: [Float]
    private var writeIndex: Int = 0
    private var validCount: Int = 0
    private var writtenTotal: UInt64 = 0

    public init(capacity: Int, sampleRate: Int = defaultSampleRate) {
        let clampedCapacity = max(0, capacity)
        self.capacity = clampedCapacity
        self.sampleRate = max(1, sampleRate)
        self.storage = [Float](repeating: 0, count: clampedCapacity)
    }

    public convenience init(
        duration: TimeInterval = defaultDurationSeconds,
        sampleRate: Int = defaultSampleRate
    ) {
        let clampedRate = max(1, sampleRate)
        let samples = max(0, Int((max(0, duration) * Double(clampedRate)).rounded()))
        self.init(capacity: samples, sampleRate: clampedRate)
    }

    public var count: Int {
        lock.withLock { validCount }
    }

    public var durationSeconds: TimeInterval {
        Double(count) / Double(sampleRate)
    }

    public var totalWrittenSamples: UInt64 {
        lock.withLock { writtenTotal }
    }

    /// Writes samples into the circular buffer without allocating on the heap.
    public func append(_ samples: UnsafeBufferPointer<Float>) {
        guard capacity > 0, let sourceBase = samples.baseAddress, samples.count > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        let incomingCount = samples.count
        writtenTotal &+= UInt64(incomingCount)

        if incomingCount >= capacity {
            let tailStart = incomingCount - capacity
            storage.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                dstBase.update(from: sourceBase.advanced(by: tailStart), count: capacity)
            }
            writeIndex = 0
            validCount = capacity
            return
        }

        let firstChunk = min(incomingCount, capacity - writeIndex)
        let secondChunk = incomingCount - firstChunk
        storage.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            dstBase.advanced(by: writeIndex).update(from: sourceBase, count: firstChunk)
            if secondChunk > 0 {
                dstBase.update(from: sourceBase.advanced(by: firstChunk), count: secondChunk)
            }
        }
        writeIndex = (writeIndex + incomingCount) % capacity
        validCount = min(capacity, validCount + incomingCount)
    }

    public func append(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { append($0) }
    }

    /// Returns chronological samples (oldest to newest) without clearing the buffer.
    public func snapshot(maxSamples: Int? = nil) -> [Float] {
        lock.withLock {
            readLocked(maxSamples: maxSamples, clearAfterRead: false)
        }
    }

    /// Atomically reads chronological samples and clears the ring buffer.
    public func drain(maxSamples: Int? = nil) -> [Float] {
        lock.withLock {
            readLocked(maxSamples: maxSamples, clearAfterRead: true)
        }
    }

    /// Prepends pre-key-down audio seamlessly before `recordingSamples`.
    public func prepend(
        to recordingSamples: [Float],
        maxPreRollSamples: Int? = nil,
        consume: Bool = true
    ) -> [Float] {
        let prefix = consume
            ? drain(maxSamples: maxPreRollSamples)
            : snapshot(maxSamples: maxPreRollSamples)
        guard !prefix.isEmpty else { return recordingSamples }
        guard !recordingSamples.isEmpty else { return prefix }
        var combined: [Float] = []
        combined.reserveCapacity(prefix.count + recordingSamples.count)
        combined.append(contentsOf: prefix)
        combined.append(contentsOf: recordingSamples)
        return combined
    }

    /// Resets read/write cursors without releasing or reallocating backing storage.
    public func clear() {
        lock.lock()
        writeIndex = 0
        validCount = 0
        lock.unlock()
    }

    private func readLocked(maxSamples: Int?, clearAfterRead: Bool) -> [Float] {
        let requested = maxSamples.map { max(0, $0) } ?? validCount
        let takeCount = min(validCount, requested)
        defer {
            if clearAfterRead {
                writeIndex = 0
                validCount = 0
            }
        }
        guard takeCount > 0 else { return [] }

        let start = (writeIndex - takeCount + capacity) % capacity
        let firstChunk = min(takeCount, capacity - start)
        let secondChunk = takeCount - firstChunk

        var result = [Float](repeating: 0, count: takeCount)
        result.withUnsafeMutableBufferPointer { dst in
            storage.withUnsafeBufferPointer { src in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                dstBase.update(from: srcBase.advanced(by: start), count: firstChunk)
                if secondChunk > 0 {
                    dstBase.advanced(by: firstChunk).update(from: srcBase, count: secondChunk)
                }
            }
        }
        return result
    }
}

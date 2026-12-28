import Foundation

/// Pre-allocated CoW sample buffer pool so 100,000 takes reuse immutable `[Float]` storage
/// instead of allocating gigabytes of synthetic waveforms.
final class AudioBufferPool: @unchecked Sendable {
    static let shared = AudioBufferPool()

    private struct ConstKey: Hashable {
        let count: Int
        let bits: UInt32
    }

    private struct SegKey: Hashable {
        let parts: [ConstKey]
    }

    private let lock = NSLock()
    private var constCache: [ConstKey: [Float]] = [:]
    private var segCache: [SegKey: [Float]] = [:]

    func constant(_ value: Float, count: Int) -> [Float] {
        let clamped = max(0, count)
        let key = ConstKey(count: clamped, bits: value.bitPattern)
        if let existing = lock.withLock({ constCache[key] }) {
            return existing
        }
        let fresh = [Float](repeating: value, count: clamped)
        lock.withLock {
            if constCache.count < 512 {
                constCache[key] = fresh
            }
        }
        return fresh
    }

    /// Cached segmented take buffer where each segment has a distinct constant marker float
    /// (just like `Review144RefusalTests`'s `0.21`, `0.42`, `0.12`).
    func segmented(_ segments: [(count: Int, value: Float)]) -> [Float] {
        if segments.count == 1 {
            return constant(segments[0].value, count: segments[0].count)
        }
        let key = SegKey(parts: segments.map { ConstKey(count: max(0, $0.count), bits: $0.value.bitPattern) })
        if let existing = lock.withLock({ segCache[key] }) {
            return existing
        }
        let total = segments.reduce(0) { $0 + max(0, $1.count) }
        var out: [Float] = []
        out.reserveCapacity(total)
        for seg in segments {
            out.append(contentsOf: constant(seg.value, count: seg.count))
        }
        lock.withLock {
            if segCache.count < 512 {
                segCache[key] = out
            }
        }
        return out
    }
}

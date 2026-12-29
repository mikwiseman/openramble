import Foundation

/// What several microphones heard, as it came, until it was joined.
///
/// A short take is kept whole. Of a long one only the end is kept, because the
/// rest has been aimed already (`AimedPieces`). Moments are counted in samples
/// of the take at 16 kHz, whatever the microphones run at.
///
/// Pure: a minute of three microphones at 48 kHz is 35 MB, and no more than
/// `limit` is ever held.
public struct RawChannels: Sendable {
    /// So much may be missing at the end of a take: turning 48 kHz into 16 kHz ends
    /// with a few samples more than went in.
    static let mostMissing = 1_600

    /// One array for each microphone.
    public private(set) var planar: [[Float]]
    /// The moment `planar` begins with.
    public private(set) var start = 0

    /// Frames of a microphone for one of the take.
    private let step: Int
    private let limit: Int

    /// - Parameter limit: how much is kept at most, in samples of the take.
    public init(channels: Int, step: Int, limit: Int) {
        planar = Array(repeating: [], count: channels)
        (self.step, self.limit) = (step, limit)
    }

    /// How far the take is kept.
    public var end: Int { start + (planar.first?.count ?? 0) / step }

    /// The take is older than these channels: one microphone alone heard its beginning.
    public mutating func begin(at moment: Int) {
        if planar.first?.isEmpty == true { start = moment }
    }

    /// Keeps a buffer, or says that there is no room for it.
    public mutating func hear(_ buffer: [[Float]]) -> Bool {
        guard buffer.count == planar.count, let first = buffer.first, let held = planar.first,
              held.count + first.count <= limit * step else { return false }
        for channel in planar.indices { planar[channel] += buffer[channel] }
        return true
    }

    /// The microphones in a part of the take, nothing where it isn't all there.
    public func sound(in window: Range<Int>) -> [[Float]]? {
        let from = (window.lowerBound - start) * step, count = window.count * step
        guard from >= 0, count > 0, let held = planar.first?.count, from + count - held <= Self.mostMissing * step,
              from < held else { return nil }
        return planar.map { channel in
            let part = channel[from..<min(from + count, channel.count)]
            return Array(part) + [Float](repeating: 0, count: count - part.count)
        }
    }

    /// Lets go of what lies before a moment.
    public mutating func forget(before moment: Int) {
        let count = min((moment - start) * step, planar.first?.count ?? 0)
        guard count > 0 else { return }
        for channel in planar.indices { planar[channel].removeFirst(count) }
        start += count / step
    }
}

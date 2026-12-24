import Foundation

/// When a take's sound began, on the clock of everything else.
///
/// A buffer says when it arrived, not when it was spoken, and one that waited
/// says a later time than it should. So every buffer is asked, and the earliest
/// answer counts.
///
/// A pause, a microphone that changed or sound the system lost leaves the sound
/// shorter than the time that went by. From there on it no longer lies beside
/// the camera's pictures, and nobody can tell where. Then there is no beginning.
public struct TakeClock: Sendable {
    /// One picture of the camera.
    static let tolerance: Duration = .milliseconds(40)
    private static let lastBuffers = 8

    private let sampleRate: Double
    private var sampleCount = 0
    private var earliest: ContinuousClock.Instant?
    private var last: [ContinuousClock.Instant] = []

    public init(sampleRate: Double = 16_000) {
        self.sampleRate = sampleRate
    }

    /// `samples` more of the take were there at `instant`.
    public mutating func heard(_ samples: Int, at instant: ContinuousClock.Instant) {
        guard samples > 0, sampleRate > 0 else { return }
        sampleCount += samples
        let began = instant - .seconds(Double(sampleCount) / sampleRate)
        earliest = earliest.map { min($0, began) } ?? began
        if last.count == Self.lastBuffers { last.removeFirst() }
        last.append(began)
    }

    public var beganAt: ContinuousClock.Instant? {
        guard let earliest, let end = last.min() else { return nil }
        return earliest.duration(to: end) <= Self.tolerance ? earliest : nil
    }
}

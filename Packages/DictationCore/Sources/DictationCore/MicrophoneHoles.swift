import Foundation

/// Sound that a MacBook's own microphone didn't hear in the middle of a take.
///
/// While macOS switches that microphone off and on again, whoever listens gets samples of
/// exactly zero, or nothing at all, and no word about it. A room is never exactly silent,
/// so zeros in a row and a clock that leaps are the proof. What comes before the first
/// sound is the microphone waking up and no hole.
public struct MicrophoneHoles: Sendable, Equatable {
    /// Shorter ones hold no part of a word, and a clock may waver.
    static let shortest = 0.02

    private var hasHeard = false
    /// Seconds of zeros that aren't over yet.
    private var silence = 0.0
    private var expected: Double?
    private var seconds = 0.0

    public init() {}

    public var missing: Duration { .seconds(seconds + (silence >= Self.shortest ? silence : 0)) }

    /// One cycle: of several channels in one row the first, every `stride` samples.
    public mutating func hear(
        _ samples: UnsafeBufferPointer<Float>, stride: Int = 1, sampleRate: Double, hostSeconds: Double?
    ) {
        let count = samples.count / max(1, stride)
        guard count > 0, sampleRate > 0 else { return }
        if hasHeard, let hostSeconds, let expected, hostSeconds - expected >= Self.shortest {
            seconds += hostSeconds - expected
        }
        expected = hostSeconds.map { $0 + Double(count) / sampleRate }
        for i in 0..<count {
            guard samples[i * max(1, stride)] == 0 else {
                if silence >= Self.shortest { seconds += silence }
                (silence, hasHeard) = (0, true)
                continue
            }
            if hasHeard { silence += 1 / sampleRate }
        }
    }
}

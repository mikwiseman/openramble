import Foundation

/// Where a stretch for the second recognizer ends when the person doesn't pause.
///
/// The take itself is cut in silence only (`SpeechSegmenter`). In a noisy place
/// there is none to be found, so a long take stays in one stretch, and the
/// second recognizer, which reads 30 seconds at most, heard nothing of it.
///
/// This ends a stretch for the second one alone, at the quietest place of the
/// last seconds. It may lie in a word. That costs the take nothing: the first
/// recognizer still reads it uncut, and the second one only respells what the
/// first one wrote.
///
/// Pure, like `SpeechSegmenter`: samples and the cuts in pauses go in,
/// stretches come out, both in samples of the take.
public struct QuietestPlace: Sendable {
    /// So much without a pause ends a stretch. It is also the most that is left
    /// to read when the key goes up.
    public static let longest = 25 * 16_000
    /// The quietest place is looked for in the last eight seconds.
    static let reach = 8 * 16_000
    /// Frames on either side that count as one place: 220 ms in all, as when a
    /// file is cut (`PiecePlan`).
    private static let around = 5

    private let longest: Int
    private let reach: Int
    private var envelope = LoudnessEnvelope()
    private var heard = 0
    private var start = 0

    public init() { self.init(longest: Self.longest, reach: Self.reach) }

    public init(longest: Int, reach: Int) { (self.longest, self.reach) = (longest, reach) }

    public mutating func hear(_ samples: ArraySlice<Float>) {
        for sample in samples { envelope.push(sample) }
        heard += samples.count
    }

    /// The take was cut in a pause at `cut`: the next stretch begins there.
    public mutating func paused(at cut: Int) { start = max(start, cut) }

    /// The stretch that ends now, if one does.
    public mutating func ended() -> Range<Int>? {
        guard heard - start >= longest else { return nil }
        let frame = LoudnessEnvelope.frame, frames = envelope.frames
        // A single delivery can contain several stretches. Look no farther
        // than the first one's limit, even if the whole take arrived at once.
        let limit = start + longest
        let first = (limit - reach) / frame
        let last = min(frames.count - Self.around - 1, (limit - frame / 2) / frame)
        guard first <= last else { return nil }
        func loudness(_ place: Int) -> Float {
            frames[max(0, place - Self.around)...place + Self.around].reduce(0, +)
        }
        // Of two that are alike the later one: less is left to read.
        var place = (at: last, loudness: loudness(last))
        for at in stride(from: last - 1, through: first, by: -1) {
            let found = loudness(at)
            if found < place.loudness { place = (at, found) }
        }
        let cut = place.at * frame + frame / 2
        defer { start = cut }
        return start..<cut
    }
}

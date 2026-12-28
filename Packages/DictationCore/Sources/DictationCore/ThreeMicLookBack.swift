import Foundation

/// The start of a take joined once more, when the joiner has heard all of it.
///
/// While somebody speaks the joiner can only go by what came before: for some
/// seconds it takes little of the room away, and it can turn away from the person
/// for a moment. At a pause, and at the key, the exact join goes over the sound as
/// a whole, with the marks Voice Lock has given meanwhile. The running sound goes
/// on as it was; a reading that begins at a pause and the finished take get the
/// better one.
///
/// Measured on one MacBook (sound only, 20 sentences of 5 to 7 s with a room
/// added): the room is 9 dB down instead of 3, from the first second on, for 7 ms
/// of work. The start of takes of 20 s gains as much.
public enum ThreeMicLookBack {
    /// So much of a take is joined again: about 14 ms of work, and 6 MB of raw
    /// sound to keep. What comes after it stays as it was joined while it came.
    public static let start = 10 * 16_000
    /// How that start goes over into the running sound: 50 ms.
    public static let crossing = 800
    public static let most = start + crossing

    /// How much of the first `samples` that came from the joiner is joined again.
    public static func count(of samples: Int) -> Int { max(0, min(samples, most)) }

    /// `heard` with `again` in place of what the joiner gave from `start` on.
    ///
    /// `nil` unless `again` is exactly the part that `count(of:)` asks for: a take
    /// whose sound doesn't line up sample for sample stays as it was heard.
    public static func joined(_ heard: [Float], again: [Float], from start: Int) -> [Float]? {
        let own = heard.count - start
        guard start >= 0, own > 0, again.count == count(of: own), again.allSatisfy(\.isFinite) else { return nil }
        var again = again
        if start > 0 {
            // What was heard before the first joined sample came from one microphone.
            var seam = ThreeMicLiveStream.FallbackSeam()
            seam.arm(lastSample: heard[start - 1])
            seam.smooth(&again)
        }
        if again.count < own {
            for index in 0..<crossing {
                let at = Self.start + index, old = Float(index + 1) / Float(crossing + 1)
                again[at] += (heard[start + at] - again[at]) * old
            }
        }
        var joined = heard
        joined.replaceSubrange(start..<(start + again.count), with: again)
        return joined
    }
}

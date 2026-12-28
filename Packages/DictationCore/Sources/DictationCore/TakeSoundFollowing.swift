import Foundation

/// Hears a take while the key is held, to have work done before it comes up.
///
/// It changes nothing in the words: whoever needs that work finds it done, or
/// does it as before. One for each take, and only for takes that have the
/// recognizer to themselves.
public protocol TakeSoundFollowing: AnyObject, Sendable {
    /// Each piece of sound in order, on a queue of its own, never the microphone's.
    func hear(_ samples: [Float])
    /// The take was cut at a pause: its next stretch begins `count` samples
    /// further on. May arrive before or after the sound around the cut.
    func stretchEnded(_ count: Int)
    /// The take cut an unbroken piece of `count` new samples while the next
    /// piece will begin `keepOverlap` samples before that cut.
    func stretchEnded(_ count: Int, keepOverlap: Int)
    /// The key is up. Whatever runs stops at once, and what was found stays.
    func takeIsOver()
    /// Nobody needs the take any more.
    func forget()
}

public extension TakeSoundFollowing {
    func stretchEnded(_ count: Int, keepOverlap: Int) {
        stretchEnded(count)
    }
}

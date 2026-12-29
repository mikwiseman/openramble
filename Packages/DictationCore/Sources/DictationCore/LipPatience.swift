import Foundation

/// How long a person waits for the lips of a whisper.
///
/// Reading them takes longer than the second recognizer has. For most takes the words go in
/// without them then. But beside somebody who talks, the lips often know the one sentence
/// that is right, and a right sentence after two seconds beats a wrong one after one.
enum LipPatience {
    /// From the key to the words, at the very most. Whoever whispered for half a minute waits a
    /// second longer: ears and lips have more to read then.
    static func longest(for seconds: Double) -> Duration {
        .milliseconds(2_500) + .milliseconds(50) * tooLong(seconds)
    }

    /// Kept free at the end: the sentences are still compared once the lips have answered.
    /// Lips that come later than that leave the choice to the ears. A long whisper is compared
    /// stretch by stretch (`LipStretches`).
    static func toChoose(for seconds: Double) -> Duration {
        .milliseconds(300) + .milliseconds(25) * tooLong(seconds)
    }

    /// The seconds that the lip reader doesn't read at once.
    private static func tooLong(_ seconds: Double) -> Double {
        max(0, min(seconds, LipReadingPolicy.longestWhisperSeconds) - LipReadingPolicy.longestTakeSeconds)
    }

    /// - Parameters:
    ///   - ordinary: what the second recognizer has left.
    ///   - left: what is left of `longest`. Nil without a camera.
    ///   - isAlone: nobody else speaks in the room.
    ///   - isProven: the voice alone has shown that it is the person. If it hasn't, only the
    ///     lips spare the person a click.
    ///   - earsAgree: both recognizers wrote the same words. Then the lips change nothing, and
    ///     alone in the room nobody waits for them. A soft whisper that the two heard
    ///     differently is worth the wait there, too.
    static func wait(ordinary: Duration, left: Duration?, isAlone: Bool, isProven: Bool, earsAgree: Bool) -> Duration {
        guard let left, !(isAlone && isProven && earsAgree) else { return ordinary }
        return max(ordinary, left)
    }

    /// How long the English model may take where the lips can choose. Without its words they
    /// aren't asked at all, so it doesn't have to be quicker than they are. A Mac that is
    /// short of memory reads both models from the disk again.
    static func forTheEnglishModel(ordinary: Duration, left: Duration?, toChoose: Duration = toChoose(for: 0)) -> Duration {
        guard let left else { return ordinary }
        return max(ordinary, left - toChoose * 2)
    }
}

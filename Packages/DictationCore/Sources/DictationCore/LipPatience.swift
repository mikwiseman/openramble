import Foundation

/// How long a person waits for the lips of a whisper.
///
/// Reading them takes longer than the second recognizer has. For most takes the words go in
/// without them then. But beside somebody who talks, the lips often know the one sentence
/// that is right, and a right sentence after two seconds beats a wrong one after one.
enum LipPatience {
    /// From the key to the words, at the very most.
    static let longest: Duration = .milliseconds(2_500)
    /// Kept free at the end: the sentences are still compared once the lips have answered.
    /// Lips that come later than that leave the choice to the ears.
    static let toChoose: Duration = .milliseconds(300)

    /// - Parameters:
    ///   - ordinary: what the second recognizer has left.
    ///   - left: what is left of `longest`. Nil without a camera.
    ///   - isAlone: nobody else speaks in the room.
    ///   - isProven: the voice alone has shown that it is the person. If it hasn't, only the
    ///     lips spare the person a click.
    static func wait(ordinary: Duration, left: Duration?, isAlone: Bool, isProven: Bool) -> Duration {
        guard let left, !(isAlone && isProven) else { return ordinary }
        return max(ordinary, left)
    }
}

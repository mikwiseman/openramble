import Foundation

/// Keeps what is said during a pause out of a take.
///
/// The microphone stays open, so a resume loses no first word, but nothing it
/// hears between the two marks reaches the recording, the recognizer, or the
/// level meter. The first moment of a pause is written as silence: the words on
/// both sides must not run into one.
final class CapturePauseGate: @unchecked Sendable {
    private let lock = NSLock()
    private let seamSamples: Int
    private var paused = false
    private var seamLeft = 0

    init(seamSamples: Int) {
        self.seamSamples = seamSamples
    }

    func setPaused(_ value: Bool) {
        lock.withLock {
            guard value != paused else { return }
            paused = value
            seamLeft = value ? seamSamples : 0
        }
    }

    /// What of these samples belongs to the take.
    func admit(_ samples: [Float]) -> [Float] {
        lock.withLock {
            guard paused else { return samples }
            let count = min(seamLeft, samples.count)
            seamLeft -= count
            return [Float](repeating: 0, count: count)
        }
    }
}

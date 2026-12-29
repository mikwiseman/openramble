import Foundation

/// How fast this Mac reads lips, as its last films show.
///
/// An M5 reads 28 seconds of whispering in under two seconds, an older Mac may need far longer. Nobody
/// waits there for a sentence that can't be in time: from the second take on it isn't asked for.
struct LipPace: Sendable, Equatable {
    /// Seconds of reading for each second of film. Nil until something was read.
    private(set) var perSecond: Double?
    /// A short film takes longer than its seconds say: the reader begins anew with each.
    private static let shortest = 4.0

    /// - Parameter isDone: the lips answered. If not, they would have needed at least as long.
    mutating func took(_ time: Duration, for film: Double, isDone: Bool) {
        let seconds: Double = time / .seconds(1), now = seconds / max(film, Self.shortest)
        guard now.isFinite, now >= 0 else { return }
        perSecond = isDone ? now : max(perSecond ?? 0, now)
    }

    /// Whether a film would be read in that time. Yes, as long as nobody knows.
    func isRead(_ film: Double, within time: Duration) -> Bool {
        guard let perSecond else { return true }
        return Duration.seconds(perSecond * max(film, Self.shortest)) <= time
    }
}

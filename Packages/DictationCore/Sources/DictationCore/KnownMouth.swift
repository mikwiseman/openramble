import Foundation

/// Whether the mouth in front of the camera is the person's.
///
/// Lips know words that nobody heard, and somebody else's lips know just as many of
/// their own: with another person in the picture `LipTeam` wrote 84 wrong words of 100
/// where the ears alone wrote 25 (153 practice takes). So a mouth proves itself first,
/// by saying what Voice Lock let through. From then on it is believed for a while, also
/// where nobody heard a word. It stops being believed as soon as the ears heard the
/// person well and the lips said something else.
///
/// The English model can't vouch for a mouth: it also writes what a colleague says,
/// and that colleague may be the one in the picture.
///
/// Nothing is learned about a face, and nothing is kept once Ramble quits.
final class KnownMouth: @unchecked Sendable {
    /// How many letters of a sentence have to be the same.
    static let agrees = 0.5, earsAgree = 0.6
    /// How much the voice has to be the person's before it speaks against the lips.
    static let isOwner = 0.25
    /// Two short words can be alike by chance.
    static let fewestLetters = 10
    /// Long enough for the next dictation, too short for somebody else to sit down.
    static let lasts = Duration.seconds(600)

    private let lock = NSLock()
    private var proven: ContinuousClock.Instant?

    func isKnown(now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock { isKnown(at: now) }
    }

    /// Whether the lips of a take may have a say in it. Each take adds to what is known.
    /// - Parameter likeness: how much the voice is the person's; see `LipTeam.choose`.
    func mayCount(
        lips: String, locked: String, english: String, likeness: Double, now: ContinuousClock.Instant = .now
    ) -> Bool {
        let isTheirs = LipTeam.agreement(lips, locked) >= Self.agrees
        let isLong = LipTeam.letters(lips).count >= Self.fewestLetters
        let isSomebodyElses = LipTeam.agreement(lips, english) < Self.agrees
            && likeness >= Self.isOwner && LipTeam.agreement(locked, english) >= Self.earsAgree
        return lock.withLock {
            if isTheirs {
                if isLong { proven = now }
                return true
            }
            if isSomebodyElses { proven = nil }
            return isKnown(at: now)
        }
    }

    /// The same for words spoken aloud, where only one text was heard. Without Voice Lock
    /// that text can be anybody's, so agreeing with it counts for this one take.
    func mayCount(lips: String, heard: String, throughLock: Bool) -> Bool {
        mayCount(lips: lips, locked: throughLock ? heard : "", english: "", likeness: 0)
            || LipTeam.agreement(lips, heard) >= Self.agrees
    }

    private func isKnown(at now: ContinuousClock.Instant) -> Bool {
        proven.map { $0.duration(to: now) < Self.lasts } ?? false
    }
}

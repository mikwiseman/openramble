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
/// and that colleague may be the one in the picture. It can where it follows the
/// person's voice.
///
/// Where Voice Lock was sure and the English model heard the same, the mouth is known for
/// good, for whispers only. That is a yes or a no, which the app may keep: Ramble can't tell
/// faces apart, and nothing is learned about them. Two takes in a row in which the ears are
/// sure of the person and the lips say something else take it back.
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
    private var isKnownForGood: Bool
    private var doubts = 0
    /// Told whenever that changes, under the lock.
    private let remember: @Sendable (Bool) -> Void

    init(isKnownForGood: Bool = false, remember: @escaping @Sendable (Bool) -> Void = { _ in }) {
        (self.isKnownForGood, self.remember) = (isKnownForGood, remember)
    }

    func isKnown(now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock { isKnownForGood || isKnown(at: now) }
    }

    func forget() {
        lock.withLock {
            (proven, doubts) = (nil, 0)
            know(false)
        }
    }

    private func know(_ isKnown: Bool) {
        guard isKnown != isKnownForGood else { return }
        isKnownForGood = isKnown
        remember(isKnown)
    }

    /// Whether the lips of a take may have a say in it. Each take adds to what is known.
    /// - Parameters:
    ///   - following: what the English model heard of the person's voice alone.
    ///   - likeness: how much the voice is the person's; see `LipTeam.choose`.
    func mayCount(
        lips: String, locked: String, english: String, following: String? = nil, likeness: Double,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        let isTheirs = saysTheirs(lips, locked: locked, following: following)
        let isLong = LipTeam.letters(lips).count >= Self.fewestLetters
        let earsAreSure = likeness >= Self.isOwner && LipTeam.agreement(locked, english) >= Self.earsAgree
        let isSomebodyElses = isLong && earsAreSure && LipTeam.agreement(lips, english) < Self.agrees
        let isForGood = isLong && earsAreSure && LipTeam.agreement(lips, locked) >= Self.agrees
        // Heard without anybody's voice in mind, and with it something else: that is what a
        // colleague says, and the camera may be looking at them.
        let isTheColleagues = following != nil && LipTeam.agreement(lips, english) >= Self.agrees
        return lock.withLock {
            if isTheirs {
                doubts = 0
                if isLong { proven = now }
                if isForGood { know(true) }
                return true
            }
            if isSomebodyElses {
                proven = nil
                doubts += 1
                if doubts > 1 { know(false) }
                return false
            }
            return !isTheColleagues && (isKnownForGood || isKnown(at: now))
        }
    }

    /// Whether the lips of a take say what was heard of the person's voice.
    func saysTheirs(_ lips: String, locked: String, following: String?) -> Bool {
        max(LipTeam.agreement(lips, locked), LipTeam.agreement(lips, following ?? "")) >= Self.agrees
    }

    /// The same for words spoken aloud, where only one text was heard. Without Voice Lock
    /// that text can be anybody's, so agreeing with it counts for this one take.
    func mayCount(lips: String, heard: String, throughLock: Bool) -> Bool {
        let isTheirs = LipTeam.agreement(lips, heard) >= Self.agrees
        let isLong = LipTeam.letters(lips).count >= Self.fewestLetters
        return lock.withLock {
            let now = ContinuousClock.now
            if isTheirs, isLong, throughLock { proven = now }
            return isTheirs || isKnown(at: now)
        }
    }

    private func isKnown(at now: ContinuousClock.Instant) -> Bool {
        proven.map { $0.duration(to: now) < Self.lasts } ?? false
    }
}

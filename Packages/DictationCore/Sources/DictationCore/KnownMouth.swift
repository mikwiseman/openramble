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
/// Being believed about words isn't yet being the person's. Voice Lock lets a neighbour's
/// words through now and then, and it may be the neighbour whom the camera sees. So a mouth
/// spares nobody a click before a take of the person's was typed for its voice alone, while
/// the lips said the same (`Proof`).
///
/// Where Voice Lock was sure of such a take and the English model heard the same, the mouth
/// is known for good, for whispers only. That is a yes or a no, which the app may keep:
/// Ramble can't tell faces apart, and nothing is learned about them. Two takes in a row in
/// which the ears are sure of the person and the lips say something else take it back.
///
/// Beside loud colleagues the ears are hardly ever that sure. There another sign tells whose lips they are: what a
/// stranger's say resembles no word that was heard. The person's do that now and then, too, where all ears heard only
/// the colleague, and there the lips help most. So nothing changes before the second time in a row. After that they
/// count only where they resemble what an ear heard, until they say the same. Where the aimed microphones say that others
/// were louder than the whisper, that sign says nothing and isn't counted, and sure lips need no mouth that is known.
///
/// Where Ramble knows which line is being read (`OneReading`), one line that the lips say, too,
/// shows as much.
final class KnownMouth: @unchecked Sendable {
    /// How many letters of a sentence have to be the same.
    static let agrees = 0.5, earsAgree = 0.6
    /// From here on it is no chance that the lips and an ear say something like it.
    static let resembles = 0.3
    /// So often in a row sure lips may resemble nothing.
    static let mostMisses = 2
    /// How much the voice has to be the person's before it speaks against the lips.
    static let isOwner = 0.25
    /// Two short words can be alike by chance.
    static let fewestLetters = 10
    /// Long enough for the next dictation, too short for somebody else to sit down.
    static let lasts = Duration.seconds(600)

    /// What a take shows about whose mouth it is. It counts once the voice was accepted.
    enum Proof: Sendable, Equatable { case forAWhile, forGood }

    /// What was heard and seen of a take. What it shows is known only when its words are in.
    struct Evidence: Sendable, Equatable {
        let lips: String, locked: String, english: String
        /// What the English model heard of the person's voice alone.
        let following: String?
        let likeness: Double

        /// What the take shows if its voice turned out to be the person's and `typed` went in.
        /// Nil where the lips said too little, or anything else than those words, or where the
        /// voice is too unlike theirs.
        func proof(typed: String) -> Proof? {
            guard LipTeam.letters(lips).count >= fewestLetters, likeness >= isOwner,
                  LipTeam.agreement(lips, typed) >= agrees else { return nil }
            let saysTheLocks = LipTeam.agreement(lips, locked) >= agrees
            if saysTheLocks, LipTeam.agreement(locked, english) >= earsAgree { return .forGood }
            return saysTheLocks || LipTeam.agreement(lips, following ?? "") >= agrees ? .forAWhile : nil
        }
    }

    private let lock = NSLock()
    /// When it last said what the Lock let through, and when that was a take of the person's.
    private var proven: ContinuousClock.Instant?
    private var accepted: ContinuousClock.Instant?
    private var isKnownForGood: Bool
    private var doubts = 0
    /// Takes in a row in which the lips were sure and said nothing like what was heard.
    private var misses = 0
    /// Forgotten while a take still had its hands on it: what that one proves comes too late.
    private var isForgotten = false
    /// Told whenever that changes, under the lock.
    private let remember: @Sendable (Bool) -> Void

    init(isKnownForGood: Bool = false, remember: @escaping @Sendable (Bool) -> Void = { _ in }) {
        (self.isKnownForGood, self.remember) = (isKnownForGood, remember)
    }

    /// Same evidence for this take, with no way to change what the app remembers.
    func forPractice() -> KnownMouth {
        lock.withLock {
            let copy = KnownMouth(isKnownForGood: isKnownForGood)
            (copy.proven, copy.accepted, copy.doubts, copy.misses) = (proven, accepted, doubts, misses)
            return copy
        }
    }

    func isKnown(now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock { isKnownForGood || isKnown(at: now) }
    }

    /// Whether it has shown to be the person's: only then it may spare them a click.
    func isThePersons(now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock { isKnownForGood || Self.isRecent(accepted, at: now) }
    }

    var isRemembered: Bool { lock.withLock { isKnownForGood } }

    var isDoubted: Bool { lock.withLock { misses >= Self.mostMisses } }

    /// The voice alone got the words in. Agreement can clear misses
    /// without extending a temporary match or making it permanent.
    func clearMisses() {
        lock.withLock {
            if !isForgotten, misses >= Self.mostMisses { misses = 0 }
        }
    }

    /// The next one, which has everything to prove. This one learns nothing any more.
    func forgotten() -> KnownMouth {
        lock.withLock {
            (proven, accepted, doubts, misses, isForgotten) = (nil, nil, 0, 0, true)
            know(false)
        }
        return KnownMouth(remember: remember)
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
    ///   - sureness: how sure the lips are of what they say; see `LipReading`.
    ///   - othersWereLouder: whether the aimed microphones say so. Then every ear heard a colleague, and nothing but
    ///     the lips has the person's words. So lips that are sure count there for any mouth, a new or a doubted one,
    ///     too, unless they say something like what the colleague says.
    func mayCount(
        lips: String, locked: String, english: String, following: String? = nil, likeness: Double,
        sureness: Double = -.infinity, othersWereLouder: Bool = false, now: ContinuousClock.Instant = .now
    ) -> Bool {
        let isTheirs = saysTheirs(lips, locked: locked, following: following)
        let isLong = LipTeam.letters(lips).count >= Self.fewestLetters
        let isOwner = likeness >= Self.isOwner
        let withWhatIsHeard = LipTeam.agreement(lips, english)
        let saysWhatIsHeard = withWhatIsHeard >= Self.agrees, resemblesWhatIsHeard = withWhatIsHeard >= Self.resembles
        let bothHear = LipTeam.agreement(locked, english) >= Self.earsAgree
        // Two that listen for the person hear the same, beside a colleague who is louder.
        let bothFollow = LipTeam.agreement(locked, following ?? "") >= Self.earsAgree
        let isSomebodyElses = isLong && isOwner && (bothHear ? !saysWhatIsHeard : bothFollow)
        // Heard without anybody's voice in mind, and with it something else: that is what a
        // colleague says, and the camera may be looking at them. Where the voice is the
        // person's and too soft to be followed, those are their own words.
        let isTheColleagues = following.map { !isOwner || !LipTeam.letters($0).isEmpty } == true && saysWhatIsHeard
        let isLike = [locked, english, following ?? ""].contains { LipTeam.agreement(lips, $0) >= Self.resembles }
        // Where nobody listening for the person heard a word, there is nothing to resemble.
        let isMiss = isLong && !isLike && !othersWereLouder && sureness >= SeenSpeaking.leastSureness
            && !(LipTeam.letters(locked).isEmpty && LipTeam.letters(following ?? "").isEmpty)
        return lock.withLock {
            guard !isForgotten else { return false }
            let isDoubted = !isLike && misses >= Self.mostMisses
            if isMiss { misses += 1 } else if isLong, isTheirs || saysWhatIsHeard && !isTheColleagues { misses = 0 }
            if isTheirs {
                doubts = 0
                if isLong { proven = now }
                return true
            }
            if isSomebodyElses {
                (proven, accepted) = (nil, nil)
                doubts += 1
                if doubts > 1 { know(false) }
                return false
            }
            guard !isTheColleagues else { return false }
            // The loud one may be who the camera sees. What their lips say resembles what everybody hears, the person's hardly ever.
            return othersWereLouder && !resemblesWhatIsHeard && isLong && sureness >= OnlyLips.leastSureness
                || !isDoubted && (isKnownForGood || isKnown(at: now))
        }
    }

    /// The take was the person's: its words are in, for the voice alone, without a click.
    func accept(_ proof: Proof, now: ContinuousClock.Instant = .now) {
        lock.withLock {
            guard !isForgotten else { return }
            accepted = now
            if proof == .forGood { know(true) }
        }
    }

    /// It said a line that stood on the screen while the person read it (`OneReading`), and nobody
    /// else in the room had those words.
    func meet(now: ContinuousClock.Instant = .now) {
        lock.withLock {
            guard !isForgotten else { return }
            (proven, accepted, doubts, misses) = (now, now, 0, 0)
            know(true)
        }
    }

    /// Whether the lips of a take say what was heard of the person's voice.
    func saysTheirs(_ lips: String, locked: String, following: String?) -> Bool {
        max(LipTeam.agreement(lips, locked), LipTeam.agreement(lips, following ?? "")) >= Self.agrees
    }

    /// Whether the mouth has shown that `sentence` is the person's, so that nobody has to ask
    /// whose it is: it said this one, and that is no chance.
    ///
    /// Only a mouth that `isThePersons` is asked.
    func vouches(
        for sentence: String, lips: String, locked: String, english: String, following: String?, likeness: Double
    ) -> Bool {
        Self.says(sentence, lips: lips, english: english, likeness: likeness)
            && saysTheirs(lips, locked: locked, following: following)
    }

    /// Whether the lips say `sentence`, and that is no chance. It can be somebody else who sits there today:
    /// where the lips say what anybody hears in the room, the voice in the room is theirs, and it has to be
    /// the person's.
    static func says(_ sentence: String, lips: String, english: String, likeness: Double) -> Bool {
        LipTeam.letters(lips).count >= fewestLetters && LipTeam.agreement(lips, sentence) >= agrees
            && (likeness >= isOwner || LipTeam.agreement(lips, english) < agrees)
    }

    /// The same as `mayCount` for words spoken aloud, where only one text was heard. Without Voice Lock
    /// that text can be anybody's, so agreeing with it counts for this one take.
    func mayCount(lips: String, heard: String, throughLock: Bool) -> Bool {
        let isTheirs = LipTeam.agreement(lips, heard) >= Self.agrees
        let isLong = LipTeam.letters(lips).count >= Self.fewestLetters
        return lock.withLock {
            guard !isForgotten else { return false }
            let now = ContinuousClock.now
            if isTheirs, isLong, throughLock { proven = now }
            return isTheirs || isKnown(at: now)
        }
    }

    private func isKnown(at now: ContinuousClock.Instant) -> Bool { Self.isRecent(proven, at: now) }

    private static func isRecent(_ then: ContinuousClock.Instant?, at now: ContinuousClock.Instant) -> Bool {
        then.map { $0.duration(to: now) < lasts } ?? false
    }
}

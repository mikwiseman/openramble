import Foundation

/// Whether what was learned is good enough to stay. Nobody checks a lesson by
/// hand, so a version that is not clearly better never gets into use.
public enum LessonVerdict {
    /// One piece of a dictation that taught nothing: its words by the teacher,
    /// and how many the shipped model, the version in use and the new one got wrong.
    public struct Piece: Equatable, Sendable {
        public var words, plain, before, after: Int

        public init(words: Int, plain: Int, before: Int, after: Int) {
            self.words = words
            self.plain = plain
            self.before = before
            self.after = after
        }
    }

    /// Compare the three readings of each clip together. An improvement on
    /// one clip cannot pay for a stranger's words or a lost voice on another.
    public struct Lock: Equatable, Sendable {
        public enum Kind { case dictation, ownerControl, strangersOnly }

        private var checkedStrangers = false
        private var heardOwner = false
        private var harmed = false

        public init() {}

        /// Keep no words or recordings. The owner's own dictations are also
        /// protected, but cannot substitute for the public Voice Lock controls.
        public mutating func count(_ kind: Kind, plain: String, before: String, after: String) {
            let shipped = LessonWords.plain(plain).count
            let current = LessonWords.plain(before).count
            let candidate = LessonWords.plain(after).count
            switch kind {
            case .strangersOnly:
                checkedStrangers = true
                if candidate > min(shipped, current) { harmed = true }
            case .ownerControl, .dictation:
                if max(shipped, current) > 0 {
                    if kind == .ownerControl { heardOwner = true }
                    if candidate == 0 { harmed = true }
                }
            }
        }

        fileprivate var holds: Bool { checkedStrangers && heardOwner && !harmed }
    }

    /// Fewer words say too little.
    static let words = 500
    static let draws = 1000
    /// Of so many draws of the pieces, the new version has to be better.
    static let sure = 0.9

    public static func sum(_ pieces: [Piece]) -> Piece {
        pieces.reduce(into: Piece(words: 0, plain: 0, before: 0, after: 0)) {
            $0.words += $1.words
            $0.plain += $1.plain
            $0.before += $1.before
            $0.after += $1.after
        }
    }

    /// What speaks against a new version, for the technical log.
    public enum Against: String, Codable, Sendable {
        /// Too few words were tested.
        case fewWords
        /// A text of it went on much longer than what was said.
        case runsAway
        /// Not fewer mistakes than the shipped model, or more than the version in use.
        case noFewer
        /// Voice Lock lets more strangers through, or silences the owner.
        case voiceLock
        /// Fewer mistakes, but other dictations could have shown the opposite.
        case chance
    }

    /// `nil` if the new version is better.
    ///
    /// - Parameter runsAway: a text of the new version went on much longer than the teacher's.
    public static func against(_ pieces: [Piece], runsAway: Bool, lock: Lock) -> Against? {
        let sum = sum(pieces)
        if sum.words < words { return .fewWords }
        if runsAway { return .runsAway }
        if sum.after >= sum.plain || sum.after > sum.before { return .noFewer }
        if !lock.holds { return .voiceLock }
        // Would it also be better with other dictations of the same person?
        var chance = SplitMix(seed: 1), better = 0
        for _ in 0..<draws {
            var change = 0
            for _ in pieces.indices {
                let piece = pieces[Int(chance.next() % UInt64(pieces.count))]
                change += piece.after - piece.plain
            }
            if change < 0 { better += 1 }
        }
        return Double(better) >= sure * Double(draws) ? nil : .chance
    }

    /// Whether a text goes in circles: it is long, and much longer than what was said.
    public static func runsAway(_ text: String, beside right: String) -> Bool {
        let count = LessonWords.plain(text).count
        return count > 60 && count > 3 * LessonWords.plain(right).count
    }
}

/// Numbers by chance that are the same every time.
public struct SplitMix: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var x = state
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return x ^ (x >> 31)
    }
}

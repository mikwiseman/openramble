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

    /// What Voice Lock does with public clips: words of strangers that get
    /// through, and clips of the owner that stay empty.
    public struct Lock: Equatable, Sendable {
        public var strangers, silenced, clips: Int

        public init(strangers: Int, silenced: Int, clips: Int) {
            self.strangers = strangers
            self.silenced = silenced
            self.clips = clips
        }

        /// One more clip. `isEmpty`: only strangers speak in it.
        public mutating func count(_ text: String, isEmpty: Bool) {
            let words = LessonWords.plain(text).count
            if isEmpty { return strangers += words }
            clips += 1
            silenced += words == 0 ? 1 : 0
        }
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
    public static func against(_ pieces: [Piece], runsAway: Bool, plain: Lock, after: Lock) -> Against? {
        let sum = sum(pieces)
        if sum.words < words { return .fewWords }
        if runsAway { return .runsAway }
        if sum.after >= sum.plain || sum.after > sum.before { return .noFewer }
        if !holds(plain, after) { return .voiceLock }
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

    /// Voice Lock is as good as before, up to what chance does with so few clips.
    static func holds(_ plain: Lock, _ after: Lock) -> Bool {
        after.strangers <= plain.strangers + max(5, plain.strangers / 10)
            && after.silenced <= plain.silenced + max(1, plain.clips / 100)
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

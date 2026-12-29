import Foundation

/// One dictation that may teach the lip reader. The app names only those that
/// are surely the owner's: a mouth it knows, and a voice that Voice Lock let in.
/// Of any other the reader would learn the neighbour.
public struct LipLessonTake: Codable, Equatable, Sendable {
    /// Names the dictation. Never its words.
    public let id: String
    public let date: Date
    /// The file of its `EyeNumbers`.
    public let eyes: String
    /// What Ramble's ear heard, word for word as the times in `eyes` count them.
    /// It comes from History through the helper's standard input and is written nowhere.
    public let said: String
    /// Whether it only tests. Nil for a dictation, whose side follows from its name; a sentence
    /// that was shown to be read has its side from the page (`LipSitting`).
    public let onlyTests: Bool?

    public init(id: String, date: Date, eyes: String, said: String, onlyTests: Bool? = nil) {
        (self.id, self.date, self.eyes, self.said, self.onlyTests) = (id, date, eyes, said, onlyTests)
    }
}

/// What Ramble asks of its helper for a lesson of the lips.
public struct LipLessonJob: Codable, Equatable, Sendable {
    public var takes: [LipLessonTake]
    /// The file of the lip reader, `LipReader/lips.gguf`.
    public var reader: String
    /// The part in use that learned before, or `nil`. A new one has to be at least as good.
    public var current: String?
    /// `Models/PersonalLips`, where the learned part goes.
    public var personal: String

    public init(takes: [LipLessonTake], reader: String, current: String?, personal: String) {
        (self.takes, self.reader, self.current, self.personal) = (takes, reader, current, personal)
    }
}

/// What the helper says about it, a JSON object a line. Only counts, never a word somebody said.
public enum LipLessonMessage: Codable, Equatable, Sendable {
    /// From 0 to 1.
    case working(share: Double)
    /// The last line.
    case done(LipLessonOutcome)
}

public enum LipLessonOutcome: Codable, Equatable, Sendable {
    /// There is a new part in `Models/PersonalLips`.
    case better(LipLessonResult)
    /// The new part didn't pass its exam and is gone again. Nothing changed.
    case notBetter(LipLessonResult)
    /// Not enough yet. `minutes` have been found that can teach, `needed` are.
    case tooLittle(minutes: Double, needed: Double)
    /// It could not be done. `reason` is for the technical log and holds no words.
    case failed(reason: String)
}

/// How a part did in its exam, on sentences that taught nothing. The numbers say
/// how unlikely the reader finds the words that were said; less is better.
public struct LipLessonResult: Codable, Equatable, Sendable {
    /// Minutes that taught, and that tested.
    public var taught, tested: Double
    /// The reader as everybody has it, with the part in use (the same if there is none), and with the new one.
    public var plain, before, after: Double
    /// The same words while the reader looks at the lips of other sentences, as everybody has it and with the new part.
    /// What gets better here was learned from the words and not from the lips.
    public var otherPlain, otherAfter: Double

    public init(
        taught: Double, tested: Double, plain: Double, before: Double, after: Double, otherPlain: Double, otherAfter: Double
    ) {
        (self.taught, self.tested, self.plain, self.before, self.after) = (taught, tested, plain, before, after)
        (self.otherPlain, self.otherAfter) = (otherPlain, otherAfter)
    }

    /// So much likelier the right lips have to make the words than other lips do. A face that never moves has 0,
    /// people whose lips can be read about 3. The same line tells one person's lips from another's.
    static let apart = 0.5

    /// A part stays only if it is better than nothing learned and than what was learned before, and if that comes from the lips.
    /// The exam only knows better and worse, no size: among 10 people who chose nothing it kept
    /// 5-minute lessons that took 1.5 to 5.2 of 28 wrong words of 100 away, and nobody got worse by more than 0.4.
    public var stays: Bool {
        [plain, before, after, otherPlain, otherAfter].allSatisfy(\.isFinite)
            && after < plain && after <= before && otherAfter - after >= Self.apart && fromLips
    }

    /// Whether the right words became more certain by looking at the right lips than by looking at others. Compared as
    /// certainty: a word that is out of reach gets likelier by a guess, one that is nearly sure doesn't.
    private var fromLips: Bool { exp(-after) - exp(-plain) > exp(-otherAfter) - exp(-otherPlain) }
}

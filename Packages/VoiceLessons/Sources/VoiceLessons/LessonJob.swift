import Foundation

/// One dictation of the person, as a lesson sees it.
public struct LessonTake: Codable, Equatable, Sendable {
    /// Names the dictation in the helper's answers. Never its words.
    public let id: String
    /// A WAV file: 16,000 values a second, 16 bits, one channel.
    public let path: String
    public let date: Date
    public let seconds: Double

    public init(id: String, path: String, date: Date, seconds: Double) {
        self.id = id
        self.path = path
        self.date = date
        self.seconds = seconds
    }
}

/// What Ramble asks of its helper: one JSON object on the helper's standard
/// input. It is never a file, so nothing of a lesson stays on the disk but the
/// taught version itself.
public struct LessonJob: Codable, Equatable, Sendable {
    /// Every dictation that may be used. The helper divides them into lessons
    /// and tests by `LessonChooser`.
    public var takes: [LessonTake]
    /// The model file that Ramble ships.
    public var model: String
    /// The SHA-256 of that file, as its manifest has it. It goes into the note
    /// beside the taught version, which is worth nothing with another model.
    public var modelSum: String
    /// The version in use that learned before, or `nil`. A new one has to be at
    /// least as good.
    public var current: String?
    /// The folder of the downloaded teacher.
    public var teacher: String
    /// The folder of the public clips of other people, which keep Voice Lock
    /// and everybody else's words as they are.
    public var company: String
    /// `weight.bin` of the model that tells voices apart.
    public var voices: String
    /// The person's voice as Voice Lock knows it, 256 numbers, or `nil` if they
    /// never taught it. Then the helper finds it in the dictations themselves.
    public var voice: [Float]?
    /// `Models/Personal`, where the taught version goes.
    public var personal: String

    public init(
        takes: [LessonTake], model: String, modelSum: String, current: String?, teacher: String,
        company: String, voices: String, voice: [Float]?, personal: String
    ) {
        self.takes = takes
        self.model = model
        self.modelSum = modelSum
        self.current = current
        self.teacher = teacher
        self.company = company
        self.voices = voices
        self.voice = voice
        self.personal = personal
    }
}

/// What the helper says while it works: one JSON object a line on its standard
/// output. Only counts, never a word somebody said.
public enum LessonMessage: Codable, Equatable, Sendable {
    /// The steps of a lesson, in this order.
    public enum Step: String, Codable, Sendable, CaseIterable {
        /// Leaves out dictations in which somebody else talks.
        case voices
        /// The teacher writes down what was said.
        case teacher
        /// Ramble learns from it.
        case lesson
        /// The new version and today's read dictations that taught neither.
        case test
    }

    /// `share` goes from 0 to 1 within the step.
    case working(Step, share: Double)
    /// The last line.
    case done(LessonOutcome)
}

/// How a lesson ended.
public enum LessonOutcome: Codable, Equatable, Sendable {
    /// There is a new version in `Models/Personal`, and it makes fewer mistakes.
    case better(LessonResult)
    /// The new version was not good enough, and is gone again. Nothing changed.
    case notBetter(LessonResult)
    /// Not enough dictations yet. `minutes` have been found, `needed` are.
    case tooLittle(minutes: Double, needed: Double)
    /// It could not be done. `reason` is for the technical log and holds no words.
    case failed(reason: String)
}

/// The numbers behind a decision, all counted on dictations that taught nothing.
public struct LessonResult: Codable, Equatable, Sendable {
    /// Minutes of the person's speech that taught, and that tested.
    public var taught: Double
    public var tested: Double
    /// Words of the test, and how many of them were wrong with the model that
    /// Ramble ships, with the version in use (the same if there is none), and
    /// with the new one.
    public var words: Int
    public var plain: Int
    public var before: Int
    public var after: Int
    /// Why the new one is gone again.
    public var against: LessonVerdict.Against?

    public init(
        taught: Double, tested: Double, words: Int, plain: Int, before: Int, after: Int, against: LessonVerdict.Against? = nil
    ) {
        self.taught = taught
        self.tested = tested
        self.words = words
        self.plain = plain
        self.before = before
        self.after = after
        self.against = against
    }

    /// How many of 100 mistakes of the shipped model are gone. Below zero if there are more.
    public var fewer: Double {
        plain > 0 ? 100 * Double(plain - after) / Double(plain) : 0
    }
}

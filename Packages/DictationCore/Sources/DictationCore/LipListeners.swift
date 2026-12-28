import Foundation

/// What the lips of a take seem to say, and what they think of other sentences.
public struct LipReading: Sendable {
    /// Small letters without marks.
    public let sentence: String
    /// For each word of each sentence and for its end, as natural logarithms. Nil
    /// when the reader was stopped or has gone on to another take.
    public let chances: @Sendable (_ sentences: [String]) async -> [[Double]]?

    public init(sentence: String, chances: @escaping @Sendable (_ sentences: [String]) async -> [[Double]]?) {
        (self.sentence, self.chances) = (sentence, chances)
    }
}

/// The lips of a take that are still being read, and what is known about whose they are.
struct LipLook: Sendable {
    let mouth: KnownMouth
    let read: @Sendable () async -> LipReading?
}

/// The ears in `LipTeam`: they say how likely a sentence is, and whose voice it was.
public struct LipListeners: Sendable {
    /// What the English model thinks of somebody else's sentence.
    public struct Judged: Sendable, Equatable {
        /// For each word and for the end, as natural logarithms. Empty where it can't tell.
        public let chances: [Double]
        /// The sentence with the capitals and marks that it would give it.
        public let written: String

        public init(chances: [Double], written: String) {
            (self.chances, self.written) = (chances, written)
        }
    }

    let judge: @Sendable (_ sentences: [String], _ samples: [Float]) async -> [Judged]?
    /// How much the voice is the person's, for each 80 ms.
    let likeness: @Sendable (_ samples: [Float]) async -> [Float]?

    public init(
        judge: @escaping @Sendable (_ sentences: [String], _ samples: [Float]) async -> [Judged]?,
        likeness: @escaping @Sendable (_ samples: [Float]) async -> [Float]?
    ) {
        (self.judge, self.likeness) = (judge, likeness)
    }

    /// The sentence of a take that Voice 5.1 with Voice Lock heard as `first` and the
    /// English model as `second`. Nil where the lips have no say in it, or where
    /// somebody gave no answer.
    func sentence(first: String, second: String, look: LipLook, in samples: [Float]) async -> String? {
        let ears = LipTeam.words(first)
        let earsAgree = !ears.isEmpty && ears == LipTeam.words(second)
        // Nothing is left to choose then. The lips are waited for only to vouch for the next take.
        if earsAgree, look.mouth.isKnown() { return second }
        guard let near = await likeness(samples).flatMap(Self.middle), let seen = await look.read() else {
            return earsAgree ? second : nil
        }
        let mayCount = look.mouth.mayCount(lips: seen.sentence, locked: first, english: second, likeness: near)
        if earsAgree { return second }
        guard mayCount else { return nil }

        let texts = [first, second, seen.sentence]
        async let judged = judge(texts, samples)
        async let looked = seen.chances(texts)
        guard let english = await judged, let lips = await looked,
              english.count == 3, lips.count == 3, !Task.isCancelled else { return nil }
        let said = texts.indices.map { LipTeam.Sentence(texts[$0], lips: lips[$0], english: english[$0].chances) }
        let text = switch LipTeam.choose(locked: said[0], english: said[1], lips: said[2], likeness: near) {
        case .locked?: first
        case .english?: second
        case .lips?: english[2].written.isEmpty ? seen.sentence : english[2].written
        case nil: ""
        }
        // Nobody says so much in so short a time.
        return text.isEmpty || EnglishEyesRule.runaway(text, seconds: Double(samples.count) / 16_000) ? nil : text
    }

    /// The middle one, or the mean of the two in the middle.
    static func middle(_ values: [Float]) -> Double? {
        let sorted = values.sorted(), half = sorted.count / 2
        guard !sorted.isEmpty, sorted.allSatisfy(\.isFinite) else { return nil }
        return sorted.count.isMultiple(of: 2) ? (Double(sorted[half - 1]) + Double(sorted[half])) / 2 : Double(sorted[half])
    }
}

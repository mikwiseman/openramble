import Foundation

/// What the lips of a take seem to say, and what they think of other sentences.
public struct LipReading: Sendable {
    /// Small letters without marks.
    public let sentence: String
    /// The mean natural logarithm of the chances of its pieces and of its end, 0 at most.
    public let sureness: Double
    /// For each word of each sentence and for its end, as natural logarithms. Nil
    /// when the reader was stopped or has gone on to another take.
    public let chances: @Sendable (_ sentences: [String]) async -> [[Double]]?
    /// The longest time of the sound without the mouth, in seconds (`LipFilm.gap`).
    var gap = 0.0

    public init(
        sentence: String, sureness: Double = -.infinity,
        chances: @escaping @Sendable (_ sentences: [String]) async -> [[Double]]?
    ) {
        (self.sentence, self.sureness, self.chances) = (sentence, sureness, chances)
    }
}

/// The lips of a take had a say in its sentence.
struct LipsSaid: Sendable, Equatable {
    /// What would have been written without them. Nil where that isn't known.
    var without: String?
    /// What may show whose mouth it is. Nil where the lips weren't let in.
    var evidence: KnownMouth.Evidence?
}

/// The lips of a take that are still being read, and what is known about whose they are.
struct LipLook: Sendable {
    let mouth: KnownMouth
    var take: (coordinator: LipTakeCoordinator, number: UInt64)?
    let read: @Sendable () async -> LipReading?
    /// The camera is through already and saw no mouth.
    var sawNobody: @Sendable () -> Bool = { false }
    /// What is left of the longest a person waits for them (`LipPatience`).
    var left: @Sendable () -> Duration? = { nil }
    /// Told what is written without the lips as soon as that is known, because the wait for
    /// them can end at any moment.
    var hasHeard: @Sendable (LipListeners.Said) -> Void = { _ in }
    var isAsked: @Sendable () -> Void = {}
    /// Told where the time was over before the English model or the lips had answered.
    var cameTooLate: @Sendable () -> Void = {}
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
    /// What the English model hears while it follows the person's voice. `english` is what
    /// it heard without that, a help to read faster.
    let follow: (@Sendable (_ english: String, _ samples: [Float]) async -> String?)?
    /// How much the voice is the person's, for each 80 ms.
    let likeness: @Sendable (_ samples: [Float]) async -> [Float]?

    public init(
        judge: @escaping @Sendable (_ sentences: [String], _ samples: [Float]) async -> [Judged]?,
        follow: (@Sendable (_ english: String, _ samples: [Float]) async -> String?)? = nil,
        likeness: @escaping @Sendable (_ samples: [Float]) async -> [Float]?
    ) {
        (self.judge, self.follow, self.likeness) = (judge, follow, likeness)
    }

    /// What becomes of a take.
    struct Said: Sendable, Equatable {
        let text: String
        /// The person's lips said it, too, and the same as their voice: nobody has to ask
        /// whose take it is.
        let byMouth: Bool
        /// Set where the lips were read: the numbers count what they changed.
        var lips: LipsSaid?
    }

    /// The sentence of a take that Voice 5.1 with Voice Lock heard as `first` and the
    /// English model as `second`. Nil where the rule without a camera decides.
    /// - Parameters:
    ///   - isAlone: nobody else speaks in the room.
    ///   - isProven: the voice alone has shown that it is the person.
    func sentence(
        first: String, second: String, isAlone: Bool, isProven: Bool, look: LipLook, in samples: [Float]
    ) async -> Said? {
        let ears = LipTeam.words(first)
        let earsAgree = !ears.isEmpty && ears == LipTeam.words(second)
        if isAlone, !earsAgree, look.sawNobody() { return nil }
        // The lips are being read already, so this rarely adds to the wait. Who hears a page
        // in two seconds hears nobody.
        let own = earsAgree ? nil : await follow?(second, samples).map { isRunaway($0, in: samples) ? "" : $0 }
        // Nothing is left to choose then. The lips are waited for only to vouch for the person.
        let isSettled = earsAgree || isAlone && own.map { LipTeam.isNearly(second, $0) } == true
            && 2 * LipTeam.words(second).count >= ears.count
        // Asked before this take has its say about the mouth.
        let isThePersons = look.mouth.isThePersons()
        if isSettled, isProven, !ears.isEmpty, isThePersons { return earsAgree ? Said(text: second, byMouth: false) : nil }

        let heard = isAlone ? nil : own.flatMap { own -> String? in
            switch LipTeam.heardBesideOthers(locked: first, english: second, following: own) {
            case .english: second
            case .following: own
            case .locked, .lips: first
            }
        }
        func said(_ text: String, byMouth: Bool = false, lips: LipsSaid? = nil) -> Said {
            Said(text: text, byMouth: byMouth, lips: lips)
        }
        let withoutLips = (earsAgree ? second : possible(heard, in: samples)).map { said($0) }
        if let withoutLips { look.hasHeard(withoutLips) }
        guard let near = await likeness(samples).flatMap(Self.middle), let seen = await look.read() else { return withoutLips }
        let mayCount = look.mouth.mayCount(
            lips: seen.sentence, locked: first, english: second, following: own, likeness: near
        )
        // Asked again, because the person may have had the mouth forgotten meanwhile.
        let vouches = {
            isThePersons && look.mouth.isThePersons() && look.mouth.vouches(
                for: $0, lips: seen.sentence, locked: first, english: second, following: own, likeness: near
            )
        }
        let lips = LipsSaid(without: withoutLips?.text, evidence: mayCount ? .init(
            lips: seen.sentence, locked: first, english: second, following: own, likeness: near
        ) : nil)
        let unchanged = withoutLips.map { said($0.text, lips: lips) }
        guard mayCount else { return unchanged }
        if isSettled {
            return vouches(second) ? possible(second, in: samples).map { said($0, byMouth: true, lips: lips) } : unchanged
        }
        // Beside others, where the third reading brought nothing, the first one still stands there.
        let heardAtAll = isAlone ? second : withoutLips?.text ?? first
        guard let chosen = await choose(first, second, own, seen, near, in: samples),
              seen.gap < Self.aWord || !Self.isOnlyAPart(chosen, of: heardAtAll) else { return unchanged }
        return possible(chosen, in: samples).map { said($0, byMouth: vouches(chosen), lips: lips) }
    }

    /// In so many seconds without the mouth there is room for a word, and so many letters it has at least.
    static let aWord = 0.3, itsLetters = 3

    /// The camera begins later than the microphone, and people look up in the middle of a
    /// sentence. Where the chosen one is only a part of what was heard, and the camera didn't see
    /// everything, nobody left the rest out.
    static func isOnlyAPart(_ chosen: String, of heard: String?) -> Bool {
        let part = LipTeam.letters(chosen), all = LipTeam.letters(heard ?? "")
        guard !part.isEmpty, part.count + itsLetters <= all.count else { return false }
        // How many letters have to change to find it somewhere in there.
        var row = Array(repeating: 0, count: all.count + 1)
        for (index, letter) in part.enumerated() {
            var corner = row[0]
            row[0] = index + 1
            for place in all.indices {
                let new = min(corner + (letter == all[place] ? 0 : 1), row[place] + 1, row[place + 1] + 1)
                (corner, row[place + 1]) = (row[place + 1], new)
            }
        }
        return Double(row.min() ?? 0) <= (1 - KnownMouth.agrees) * Double(part.count)
    }

    /// Asks the lips and the English model about every sentence on the table.
    private func choose(
        _ first: String, _ second: String, _ own: String?, _ seen: LipReading, _ near: Double, in samples: [Float]
    ) async -> String? {
        let texts = [second, first, seen.sentence] + (own.map { [$0] } ?? [])
        async let judged = judge(texts, samples)
        async let looked = seen.chances(texts)
        guard let english = await judged, let lips = await looked,
              english.count == texts.count, lips.count == texts.count, !Task.isCancelled else { return nil }
        let said = texts.indices.map { LipTeam.Sentence(texts[$0], lips: lips[$0], english: english[$0].chances) }
        return switch LipTeam.choose(
            locked: said[1], english: said[0], lips: said[2], following: own == nil ? nil : said[3], likeness: near
        ) {
        case .locked?: first
        case .english?: second
        case .following?: own
        case .lips?: english[2].written.isEmpty ? seen.sentence : english[2].written
        case nil: nil
        }
    }

    /// Nobody says so much in so short a time, and no word is no sentence.
    private func possible(_ text: String?, in samples: [Float]) -> String? {
        text.flatMap { text in
            text.allSatisfy(\.isWhitespace) || isRunaway(text, in: samples) ? nil : text
        }
    }

    private func isRunaway(_ text: String, in samples: [Float]) -> Bool {
        EnglishEyesRule.runaway(text, seconds: Double(samples.count) / 16_000)
    }

    /// The middle one, or the mean of the two in the middle.
    static func middle(_ values: [Float]) -> Double? {
        let sorted = values.sorted(), half = sorted.count / 2
        guard !sorted.isEmpty, sorted.allSatisfy(\.isFinite) else { return nil }
        return sorted.count.isMultiple(of: 2) ? (Double(sorted[half - 1]) + Double(sorted[half])) / 2 : Double(sorted[half])
    }
}

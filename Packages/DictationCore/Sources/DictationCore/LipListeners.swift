import Foundation

/// What the lip reader made of each picture before it looked for words: numbers for a model that hears and sees at
/// once (`LipListeners.seeing`). No picture can be made of them again. They are gone with the take.
public struct LipSight: Sendable, Equatable {
    /// So many for each picture as the reader has, one picture after another, 25 a second.
    public let rows: [Float]
    /// 1 where the mouth was seen, for each picture.
    public let seen: [UInt8]
    /// Which reader it was. Another one's numbers mean something else.
    public let reader: UInt64

    public init(rows: [Float], seen: [UInt8], reader: UInt64 = 0) { (self.rows, self.seen, self.reader) = (rows, seen, reader) }

    /// The same from the first moment of the sound to its last, as the model knows it from its lessons.
    /// Where the camera had no picture yet or any more, no mouth was seen.
    /// - Parameter late: how long after the sound the first picture came, in seconds. Under zero where it came before.
    func beside(soundLasting seconds: Double, startingLate late: Double) -> LipSight? {
        guard !seen.isEmpty, rows.count.isMultiple(of: seen.count), late.isFinite, seconds > 0, seconds.isFinite else { return nil }
        let width = rows.count / seen.count, first = Int((late * 25).rounded()), count = Int((seconds * 25).rounded(.up))
        if first == 0, count == seen.count { return self }
        var (rows, seen) = ([Float](repeating: 0, count: count * width), [UInt8](repeating: 0, count: count))
        for place in max(0, first)..<max(0, first, min(count, first + self.seen.count)) {
            let from = place - first
            seen[place] = self.seen[from]
            rows.replaceSubrange(place * width..<(place + 1) * width, with: self.rows[from * width..<(from + 1) * width])
        }
        return LipSight(rows: rows, seen: seen, reader: reader)
    }
}

/// What the lips of a take seem to say, and what they think of other sentences.
public struct LipReading: Sendable {
    /// Small letters without marks.
    public let sentence: String
    /// The mean natural logarithm of the chances of its pieces and of its end, 0 at most.
    public let sureness: Double
    /// For each word of each sentence and for its end, as natural logarithms. Nil
    /// when the reader was stopped or has gone on to another take.
    public let chances: @Sendable (_ sentences: [String]) async -> [[Double]]?
    /// Nil where the reader has gone on to another take. A long film has none.
    public var sight: (@Sendable () async -> LipSight?)?
    /// The longest time of the sound without the mouth, in seconds (`LipFilm.gap`).
    var gap = 0.0
    /// What was read between two cuts of a long film (`LipStretches`). Empty for a short one.
    public internal(set) var parts: [Part]

    /// One stretch of a long film. It knows nothing of the others.
    public struct Part: Sendable {
        /// Empty where the mouth wasn't seen, or said nothing.
        public let sentence: String
        /// Where in the sound the next one begins.
        public let end: Double
        /// As for a whole film.
        public let chances: @Sendable (_ sentences: [String]) async -> [[Double]]?
        /// As for a whole film.
        var gap = 0.0

        public init(sentence: String, end: Double, chances: @escaping @Sendable (_ sentences: [String]) async -> [[Double]]?) {
            (self.sentence, self.end, self.chances) = (sentence, end, chances)
        }
    }

    public init(
        sentence: String, sureness: Double = -.infinity,
        chances: @escaping @Sendable (_ sentences: [String]) async -> [[Double]]?
    ) {
        (self.sentence, self.sureness, self.chances, parts) = (sentence, sureness, chances, [])
    }

    /// A long film. Nobody asks about its whole sentence at once.
    public init(parts: [Part], sureness: Double) {
        sentence = parts.map(\.sentence).filter { !$0.isEmpty }.joined(separator: " ")
        (self.sureness, self.parts, chances) = (sureness, parts, { _ in nil })
    }
}

/// The lips of a take had a say in its sentence.
struct LipsSaid: Sendable, Equatable {
    /// What would have been written without them. Nil where that isn't known.
    var without: String?
    /// What the English model heard, freely and following the person's voice.
    var english: [String] = []
    /// What may show whose mouth it is. Nil where the lips weren't let in.
    var evidence: KnownMouth.Evidence?
    /// They are sure of the sentence as it stands. Where nobody knows whose voice it was, it goes in
    /// all the same: a mouth that is still is never sure (`OnlyLips`).
    var areSure = false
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
    /// Whether this Mac reads the film so fast (`LipPace`).
    var isInTime: @Sendable (_ within: Duration) -> Bool = { _ in true }
    /// Told what is written without the lips as soon as that is known, because the wait for
    /// them can end at any moment.
    var hasHeard: @Sendable (LipListeners.Said) -> Void = { _ in }
    var isAsked: @Sendable () -> Void = {}
    /// Told where the time was over before the English model or the lips had answered.
    var cameTooLate: @Sendable () -> Void = {}
    /// Only after two misses. The film can confirm a settled sentence
    /// after the words land, without deciding whether they go in.
    var settledMatch: ReadyLatch<KnownMouth.Evidence>?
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
    /// What the English model hears while it follows the person's voice and sees their lips at once.
    /// The vote only picks one of the sentences on the table. Where a colleague is in all of them, none
    /// is right, and this one can write its own. Nil where the Mac hasn't got the part for it.
    public var seeing: (@Sendable (_ english: String, _ sight: LipSight, _ samples: [Float]) async -> String?)?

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
    ///   - times: when the words of `first` and `second` were said. A long whisper is decided
    ///     stretch by stretch.
    ///   - isAlone: nobody else speaks in the room.
    ///   - isProven: the voice alone has shown that it is the person.
    ///   - isLost: nobody noticed a whisper, and the lips said something else than `first` (`SeenSpeaking`).
    ///     Nil then, unless they have the last word.
    func sentence(
        first: String, second: String, times: [[TwoReaders.Word]] = [[], []], isAlone: Bool, isProven: Bool, isLost: Bool = false,
        othersWereLouder: Bool = false, look: LipLook, in samples: [Float]
    ) async -> Said? {
        let ears = LipTeam.words(first)
        let earsAgree = !isLost && !ears.isEmpty && ears == LipTeam.words(second)
        if isAlone, !earsAgree, look.sawNobody() { return nil }
        // The lips are being read already, so this rarely adds to the wait. Who hears a page
        // in two seconds hears nobody.
        let before = look.left()
        let own = earsAgree ? nil : await follow?(second, samples).map { isRunaway($0, in: samples) ? "" : $0 }
        let took = before.flatMap { before in look.left().map { before - $0 } } ?? .zero
        // Nothing is left to choose then. The lips are waited for only to vouch for the person.
        let isSettled = earsAgree || isAlone && own.map { LipTeam.isNearly(second, $0) } == true
            && 2 * LipTeam.words(second).count > ears.count
        // Asked before this take has its say about the mouth.
        let isThePersons = look.mouth.isThePersons()
        if isSettled, isProven, !ears.isEmpty, isThePersons {
            let settled = earsAgree ? Said(text: second, byMouth: false) : nil
            guard let match = look.settledMatch else { return settled }
            if let settled { look.hasHeard(settled) }
            if let seen = await look.read(), !Task.isCancelled,
               let near = await likeness(samples).flatMap(Self.middle), !Task.isCancelled, look.isWanted {
                match.resolve(.init(lips: seen.sentence, locked: first, english: second, following: own, likeness: near))
            }
            return settled
        }

        let ofTheEars = isAlone ? nil : own.map { Self.heardBesideOthers(first, second, $0) }
        func said(_ text: String, byMouth: Bool = false, lips: LipsSaid? = nil) -> Said {
            Said(text: text, byMouth: byMouth, lips: lips)
        }
        let withoutLips = isLost ? nil : (earsAgree ? second : possible(ofTheEars, in: samples)).map { said($0) }
        if let withoutLips { look.hasHeard(withoutLips) }
        guard let near = await likeness(samples).flatMap(Self.middle), let seen = await look.read() else { return withoutLips }
        let mayCount = look.mouth.mayCount(
            lips: seen.sentence, locked: first, english: second, following: own, likeness: near, sureness: seen.sureness,
            othersWereLouder: othersWereLouder
        )
        // Asked again, because the person may have had the mouth forgotten meanwhile.
        let vouches = {
            isThePersons && look.mouth.isThePersons() && look.mouth.vouches(
                for: $0, lips: seen.sentence, locked: first, english: second, following: own, likeness: near
            )
        }
        let lips = LipsSaid(without: withoutLips?.text, english: [second] + (own.map { [$0] } ?? []), evidence: mayCount ? .init(
            lips: seen.sentence, locked: first, english: second, following: own, likeness: near
        ) : nil)
        let unchanged = withoutLips.map { said($0.text, lips: lips) }
        guard mayCount, !isLost || isThePersons && SeenSpeaking.isBorneOut(seen, by: [second, own ?? ""]) else { return unchanged }
        if isSettled {
            return vouches(second) ? possible(second, in: samples).map { said($0, byMouth: true, lips: lips) } : unchanged
        }
        // Over so many stretches a hand or a turned head makes the reader guess, and guesses win against ears that
        // hardly know themselves. A long whisper is left to the ears unless the lips are sure.
        guard seen.parts.isEmpty || seen.sureness >= SeenSpeaking.leastSureness else { return unchanged }
        // For a mouth that counts only because others were louder it was never tried.
        let isKnown = isThePersons || look.mouth.saysTheirs(seen.sentence, locked: first, following: own)
        let written = isKnown ? await sentence(of: seen, besides: second, own, took: took, left: look.left(), in: samples) : nil
        let asked: String? = if let written { written } else if seen.parts.isEmpty {
            await choose(first, second, own, seen, near, in: samples)
        } else {
            await choose([first, second], own, times, seen.parts, near, isAlone: isAlone, in: samples)
        }
        // Beside others, where the third reading brought nothing, the first one still stands there.
        let heardAtAll = isAlone ? second : withoutLips?.text ?? first
        guard let chosen = asked, !seen.parts.isEmpty || seen.gap < Self.aWord
                || !Self.isOnlyAPart(chosen, of: heardAtAll),
              !isLost || !SeenSpeaking.isLost(chosen, lips: seen.sentence) else { return unchanged }
        var sure = lips
        let areSure = isThePersons ? SeenSpeaking.isBorneOut(seen, by: []) : OnlyLips.isSure(seen)
        sure.areSure = areSure && KnownMouth.says(chosen, lips: seen.sentence, english: second, likeness: near)
        // Where the Lock heard nobody, the one in the picture may be who speaks.
        return possible(chosen, in: samples).map { said($0, byMouth: vouches(chosen) && !(isLost && ears.isEmpty), lips: sure) }
    }

    /// What the English model writes that hears and sees at once. It is asked only where the free reading and the one that
    /// follows the voice disagree, and for a mouth that Ramble knows, and then its sentence stands. Nil where it isn't asked or
    /// has nothing to say, and then all vote as before. A film over 12 seconds has several parts, and nobody has tried those.
    /// - Parameters:
    ///   - took: how long the reading took that follows the voice. This one is the same with a little more to do.
    ///   - left: what is left of the longest a person waits.
    private func sentence(
        of seen: LipReading, besides english: String, _ own: String?, took: Duration, left: Duration?, in samples: [Float]
    ) async -> String? {
        guard let seeing, let own, seen.parts.isEmpty, let sight = seen.sight, !LipTeam.isNearly(own, english) else { return nil }
        if let left, left <= .zero || left < took * 1.5 { return nil }
        guard let sight = await sight(), !Task.isCancelled else { return nil }
        return possible(await seeing(english, sight, samples), in: samples)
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

    /// The same for a long whisper: every stretch of it is a sentence of its own, and the lips are
    /// asked about nothing that was said in another one.
    private func choose(
        _ ears: [String], _ own: String?, _ times: [[TwoReaders.Word]], _ seen: [LipReading.Part], _ near: Double,
        isAlone: Bool, in samples: [Float]
    ) async -> String? {
        let cuts = seen.dropLast().map(\.end), seconds = seen.last?.end ?? 0
        func known(_ ear: Int, isSure: Bool = false) -> [LipStretches.Heard] {
            times[ear].map { .init(text: $0.text, middle: ($0.start + $0.end) / 2, isSure: isSure) }
        }
        // Voice 5.1 knows best when a word was said.
        let clock = times[0].count == ears[0].split(whereSeparator: \.isWhitespace).count ? known(0, isSure: true) : []
        let second = LipStretches.timed(ears[1], own: known(1), beside: clock, lasting: seconds)
        let first = clock.isEmpty ? LipStretches.timed(ears[0], own: known(0), beside: second, lasting: seconds) : clock
        // It resembles the ear that heard the person.
        let following = own.map { own in
            let isFirst = LipTeam.distance(LipTeam.letters(own), LipTeam.letters(ears[0]))
                < LipTeam.distance(LipTeam.letters(own), LipTeam.letters(ears[1]))
            return LipStretches.timed(own, beside: isFirst ? first : second, lasting: seconds)
        }
        let lips = seen.map(\.sentence)
        func parts(_ words: [LipStretches.Heard]) -> [String] { LipStretches.split(words, at: cuts, like: lips) }
        let split = [parts(second), clock.isEmpty ? parts(first) : LipStretches.split(first, at: cuts), lips]
            + (following.map { [parts($0)] } ?? [])
        let whole = split.map { $0.filter { !$0.isEmpty }.joined(separator: " ") }
        async let judged = judge(whole, samples)
        var looked = seen.map { _ in split.map { _ in [Double]() } }
        // The reader still has the last one before its eyes.
        for (index, part) in seen.enumerated().reversed() where !part.sentence.isEmpty {
            guard let chances = await part.chances(split.map { $0[index] }), chances.count == split.count else { return nil }
            looked[index] = chances
        }
        guard let english = await judged, english.count == split.count, !Task.isCancelled,
              let likely = Self.all(split.indices, { LipStretches.split(english[$0].chances, as: split[$0]) }) else { return nil }
        let written = LipStretches.split(english[2].written, as: split[2])
        let chosen = seen.indices.map { index -> String in
            let said = split.indices.map { LipTeam.Sentence(split[$0][index], lips: looked[index][$0], english: likely[$0][index]) }
            let following = said.dropFirst(3).first
            // Beside others, where nothing followed the voice, the first one is the person's. Alone, too, where the
            // English model heard less than half of it: it stops early now and then.
            let isCutShort = 2 * LipTeam.words(said[0].text).count < LipTeam.words(said[1].text).count
            let ears = isAlone ? said[isCutShort ? 1 : 0].text
                : following.map { Self.heardBesideOthers(said[1].text, said[0].text, $0.text) } ?? said[1].text
            // Only the ears had this one.
            guard !said[2].text.isEmpty else { return ears }
            let best = switch LipTeam.choose(locked: said[1], english: said[0], lips: said[2], following: following, likeness: near) {
            case .locked?: said[1].text
            case .english?: said[0].text
            case .following?: said[3].text
            case .lips?: written?[index] ?? said[2].text
            case nil: ""
            }
            return seen[index].gap >= Self.aWord && Self.isOnlyAPart(best, of: ears) ? ears : best
        }
        return chosen.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What is written of three ears where the lips have no say.
    private static func heardBesideOthers(_ first: String, _ second: String, _ own: String) -> String {
        switch LipTeam.heardBesideOthers(locked: first, english: second, following: own) {
        case .english: second
        case .following: own
        case .locked, .lips: first
        }
    }

    /// All answers, or nil if one is missing.
    private static func all<Asked: Sequence, Answer>(_ asked: Asked, _ answer: (Asked.Element) -> Answer?) -> [Answer]? {
        var answers: [Answer] = []
        for one in asked {
            guard let found = answer(one) else { return nil }
            answers.append(found)
        }
        return answers
    }

    /// Nobody says so much in so short a time, and no word is no sentence.
    func possible(_ text: String?, in samples: [Float]) -> String? {
        text.flatMap { text in
            text.allSatisfy(\.isWhitespace) || isRunaway(text, in: samples) ? nil : text
        }
    }

    private func isRunaway(_ text: String, in samples: [Float]) -> Bool {
        EnglishEyesRule.runaway(text, seconds: Double(samples.count) / 16_000) || EnglishEyesRule.loops(text)
    }

    /// The middle one, or the mean of the two in the middle.
    static func middle(_ values: [Float]) -> Double? {
        let sorted = values.sorted(), half = sorted.count / 2
        guard !sorted.isEmpty, sorted.allSatisfy(\.isFinite) else { return nil }
        return sorted.count.isMultiple(of: 2) ? (Double(sorted[half - 1]) + Double(sorted[half])) / 2 : Double(sorted[half])
    }
}

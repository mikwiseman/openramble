import Foundation

/// Russian words that were spoken aloud beside others, read once more by a model that hears and
/// sees at once: it gets the pictures of the mouth and what Voice 5.1 made of the same sound with
/// "Only me". For one person's own trial. The file that it needs is offered nowhere, and without
/// it nothing here is asked.
///
/// Ramble's own sentence stays unless two things hold.
/// - The face goes with the voice. Somebody else's face makes this reader far worse than no face.
/// - The reader is clearly surer of its own sentence than of Ramble's.
///
/// Where "Only me" left no word, nobody can be surer than Ramble. Then the face has to go with the
/// voice more clearly (`alone`): a mouth at rest beside a colleague who talks gets no sentence.
public enum RussianLips {
    /// A natural logarithm for the whole sentence. Set on practice people before anything was counted.
    public static let surer = 6.0
    /// A natural logarithm for each piece of a word, see `Answer.fit`.
    public static let fits = 0.1
    /// The same where Ramble wrote nothing. Set on practice people, then counted on others.
    public static let alone = 0.3
    /// Longer sentences were never in its lessons.
    public static let longest = LipReadingPolicy.longestTakeSeconds
    /// How long the person may wait after the key, in a trial.
    public static let patience: Duration = .seconds(6)
    /// The mouth is seen for at least so much of the take.
    static let isEnough = 0.5

    /// One take as the reader gets it. The first picture, the first row and the first word begin together.
    public struct Take: Sendable {
        public let session: DictationSessionID
        /// 25 a second, from the beginning of the sound.
        public let film: LipCropSequence
        /// The last layer of Voice 5.1's encoder with "Only me", a row for every 80 ms.
        public let hearing: EncoderTapFrames
        /// Ramble's own words, small and without marks. None where it wrote nothing.
        public let words: [String]
        public let end: ContinuousClock.Instant

        public init(session: DictationSessionID, film: LipCropSequence, hearing: EncoderTapFrames, words: [String], end: ContinuousClock.Instant) {
            (self.session, self.film, self.hearing, self.words, self.end) = (session, film, hearing, words, end)
        }
    }

    public struct Answer: Sendable, Equatable {
        /// How much likelier the lips alone make what is heard than closed eyes without a sound do, for
        /// each piece of a word. The lips of somebody else make it less likely.
        public let fit: Double
        /// The reader's own words, small and without marks. None where the face doesn't fit.
        public let words: [String]
        /// How much surer it is of them than of Ramble's.
        public let gain: Double

        public init(fit: Double, words: [String] = [], gain: Double = 0) {
            (self.fit, self.words, self.gain) = (fit, words, gain)
        }

        public var isSaid: Bool { fit > RussianLips.fits && !words.isEmpty }
        /// Whether its words may stand where Ramble's stood.
        public var counts: Bool { isSaid && gain > RussianLips.surer }
        /// Whether its words may stand where Ramble wrote nothing.
        public var standsAlone: Bool { isSaid && fit > RussianLips.alone }
    }

    /// The Russian words of a text, small, without marks and with "е" for "ё", as the reader learned
    /// them. Nil for a text with anything in it that the reader can't write: another alphabet or a number.
    public static func words(of text: String) -> [String]? {
        guard text.unicodeScalars.allSatisfy({ isLetter($0) || !isForeign($0) }) else { return nil }
        let words = runs(of: text).runs.map { small($0.word) }
        return words.isEmpty ? nil : words
    }

    /// The reader's words where Ramble has none that could lend them their marks.
    static func sentence(_ said: [String]) -> String {
        guard let first = said.first else { return "" }
        return ([large(first)] + said.dropFirst()).joined(separator: " ") + "."
    }

    /// Ramble's sentence with the reader's words in it. Every word that both have keeps the look and
    /// the marks that Ramble gave it.
    static func dress(_ said: [String], like heard: String) -> String {
        let (opening, old) = runs(of: heard)
        guard !old.isEmpty, !said.isEmpty else { return said.joined(separator: " ") }
        let last = old.count - 1, beginsLarge = isLarge(old[0].word)
        var written: [Run] = [], used = -1
        for step in steps(from: old.map { small($0.word) }, to: said) {
            let here = written.indices.last
            switch step {
            case let .keep(index):
                // A word that somebody left out before it takes its large letter away.
                let isMoved = index == 0 && here != nil
                written.append(Run(word: isMoved ? uncapped(old[index].word) : old[index].word, after: old[index].after))
                used = index
            case let .change(index, new):
                if let here, isTight(written[here].after) { written[here].after = " " }
                let word = isLarge(old[index].word) && !(index == 0 && here != nil) ? large(said[new]) : said[new]
                written.append(Run(word: word, after: index < last && isTight(old[index].after) ? " " : old[index].after))
                used = index
            case let .leaveOut(index):
                used = index
                // The mark that ended a sentence or a part of it stays, now behind the word before.
                guard let here else { continue }
                let before = weight(of: written[here].after)
                if weight(of: old[index].after) > before || isTight(written[here].after) || index == last && before < 3 {
                    written[here].after = old[index].after
                }
            case let .add(new):
                guard let here else {
                    written.append(Run(word: said[new], after: " "))
                    continue
                }
                let after = written[here].after
                if weight(of: after) == 3 || used == last {
                    written[here].after = " "
                    written.append(Run(word: said[new], after: after))
                } else {
                    if isTight(after) { written[here].after = " " }
                    written.append(Run(word: said[new], after: " "))
                }
            }
        }
        if beginsLarge, !written.isEmpty { written[0] = Run(word: large(written[0].word), after: written[0].after) }
        return opening + written.map { $0.word + $0.after }.joined()
    }

    // MARK: - The words of a text and what stands between them

    private struct Run {
        let word: String
        var after: String
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar { case "а"..."я", "А"..."Я", "ё", "Ё", "\u{0301}", "\u{0306}", "\u{0308}": true; default: false }
    }

    private static func isForeign(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    private static func runs(of text: String) -> (opening: String, runs: [Run]) {
        var opening = "", runs: [Run] = [], isInside = false
        for character in text.precomposedStringWithCanonicalMapping {
            if character.unicodeScalars.first.map(isLetter) == true {
                if isInside, let last = runs.popLast() {
                    runs.append(Run(word: last.word + String(character), after: ""))
                } else {
                    runs.append(Run(word: String(character), after: ""))
                }
                isInside = true
            } else {
                if runs.isEmpty { opening.append(character) } else { runs[runs.count - 1].after.append(character) }
                isInside = false
            }
        }
        return (opening, runs)
    }

    private static func small(_ word: String) -> String {
        String(String.UnicodeScalarView(word.lowercased().unicodeScalars.compactMap {
            $0 == "ё" ? "е" : $0 == "\u{0301}" ? nil : $0
        }))
    }

    private static func isLarge(_ word: String) -> Bool { word.first?.isUppercase == true }
    private static func large(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst() }
    /// One that is large all through stays so.
    private static func uncapped(_ word: String) -> String {
        word.dropFirst().contains(where: \.isUppercase) ? word : word.lowercased()
    }

    /// Two words with only a hyphen between them.
    private static func isTight(_ mark: String) -> Bool { !mark.isEmpty && !mark.contains(where: \.isWhitespace) && weight(of: mark) == 1 }

    /// 3 ends a sentence, 2 a part of it, 1 is a space or nothing.
    private static func weight(of mark: String) -> Int {
        mark.contains(where: { ".!?…".contains($0) }) ? 3 : mark.contains(where: { ",;:—–".contains($0) }) ? 2 : 1
    }

    private enum Step { case keep(Int), change(Int, Int), leaveOut(Int), add(Int) }

    /// The fewest steps from one row of words to the other.
    private static func steps(from old: [String], to new: [String]) -> [Step] {
        let wide = new.count + 1
        var cost = Array(repeating: 0, count: (old.count + 1) * wide)
        for i in 0...old.count {
            for j in 0...new.count where i + j > 0 {
                var least = Int.max
                if i > 0, j > 0 { least = cost[(i - 1) * wide + j - 1] + (old[i - 1] == new[j - 1] ? 0 : 1) }
                if i > 0 { least = min(least, cost[(i - 1) * wide + j] + 1) }
                if j > 0 { least = min(least, cost[i * wide + j - 1] + 1) }
                cost[i * wide + j] = least
            }
        }
        var (i, j, steps) = (old.count, new.count, [Step]())
        while i > 0 || j > 0 {
            let here = cost[i * wide + j]
            if i > 0, j > 0, here == cost[(i - 1) * wide + j - 1] + (old[i - 1] == new[j - 1] ? 0 : 1) {
                (i, j) = (i - 1, j - 1)
                steps.append(old[i] == new[j] ? .keep(i) : .change(i, j))
            } else if i > 0, here == cost[(i - 1) * wide + j] + 1 {
                i -= 1
                steps.append(.leaveOut(i))
            } else {
                j -= 1
                steps.append(.add(j))
            }
        }
        return steps.reversed()
    }
}

/// Boundary to the model that hears and sees Russian.
public protocol RussianLipsReading: Sendable {
    /// The key is up and the recognizer still listens. What the lips alone say can be worked out by then.
    /// Changes no answer, only how long one takes.
    func lookAhead(at film: LipCropSequence, until end: ContinuousClock.Instant) async
    /// Nil where it can't answer or is too late.
    func read(_ take: RussianLips.Take) async -> RussianLips.Answer?
}

extension RussianLipsReading {
    public func lookAhead(at _: LipCropSequence, until _: ContinuousClock.Instant) async {}
}

/// Comes with a take only while the file lies there.
public struct RussianLipsSource: Sendable {
    public let reader: any RussianLipsReading
    public var patience: Duration = RussianLips.patience
    /// How long the person waited for it once the words were known, and what it was, without a word of it, for the Mac's own journal.
    public let told: @Sendable (_ took: Duration, _ answer: RussianLips.Answer?) -> Void

    public init(reader: any RussianLipsReading, told: @escaping @Sendable (Duration, RussianLips.Answer?) -> Void = { _, _ in }) {
        (self.reader, self.told) = (reader, told)
    }

    static func isShortEnough(_ samples: Int) -> Bool {
        samples > 0 && Double(samples) <= RussianLips.longest * Double(LipReadingCoordinator.defaultSampleRate)
    }

    /// The mouth from the first to the last moment of the sound, or why there is too little of it.
    static func film(
        for samples: Int, pictures: @Sendable () async -> LipCutTakeSnapshot, finder: any LipCropFinding
    ) async -> Result<LipCropSequence, LipsReport.Outcome> {
        let film = LipFilm(await pictures())
        if let problem = film.problem { return .failure(problem) }
        let seconds = Double(samples) / Double(LipReadingCoordinator.defaultSampleRate)
        let start = LipReadingCoordinator.startOfSound(in: film.snapshot, lasting: seconds)
        guard let crops = finder.alignCrops(from: film.snapshot, windowStart: start, windowEnd: start + seconds), crops.isValid,
              Double(crops.seenCount) >= RussianLips.isEnough * seconds * LipCropSequence.targetFPS else { return .failure(.noFace) }
        return .success(crops)
    }

    /// The sentence that may stand in for Ramble's, or nil where Ramble's stays.
    /// - Parameter hearing: what Voice 5.1 made of the whole take, with "Only me".
    func sentence(
        for text: String, samples: Int, hearing: EncoderTapFrames?, film: @Sendable () async -> Result<LipCropSequence, LipsReport.Outcome>,
        session: DictationSessionID, clock: any LipDeadlineClock, until end: ContinuousClock.Instant
    ) async -> Result<String, LipsReport.Outcome> {
        guard let words = RussianLips.words(of: text) else { return .failure(.notAsked) }
        return await answer(to: words, samples: samples, hearing: hearing, film: film, session: session, clock: clock, until: end).flatMap {
            guard $0.counts, $0.words != words else { return .failure(.noSay) }
            return .success(RussianLips.dress($0.words, like: text))
        }
    }

    /// The sentence of a take in which Ramble wrote nothing, or nil where the face doesn't clearly go with a voice.
    func sentenceAlone(
        samples: Int, hearing: EncoderTapFrames?, film: @Sendable () async -> Result<LipCropSequence, LipsReport.Outcome>,
        session: DictationSessionID, clock: any LipDeadlineClock, until end: ContinuousClock.Instant
    ) async -> Result<String, LipsReport.Outcome> {
        await answer(to: [], samples: samples, hearing: hearing, film: film, session: session, clock: clock, until: end).flatMap {
            $0.standsAlone ? .success(RussianLips.sentence($0.words)) : .failure(.notSure)
        }
    }

    private func answer(
        to words: [String], samples: Int, hearing: EncoderTapFrames?, film: @Sendable () async -> Result<LipCropSequence, LipsReport.Outcome>,
        session: DictationSessionID, clock: any LipDeadlineClock, until end: ContinuousClock.Instant
    ) async -> Result<RussianLips.Answer, LipsReport.Outcome> {
        guard Self.isShortEnough(samples), let hearing, hearing.frameCount > 0 else { return .failure(.notAsked) }
        let began = clock.now, crops: LipCropSequence
        switch await film() {
        case let .success(cut): crops = cut
        case let .failure(why): return .failure(why)
        }
        guard clock.now < end, !Task.isCancelled else { return .failure(.tooLate) }
        let answer = await reader.read(.init(session: session, film: crops, hearing: hearing, words: words, end: end))
        guard !Task.isCancelled else { return .failure(.notAsked) }
        told(began.duration(to: clock.now), answer)
        guard let answer else { return .failure(clock.now < end ? .noAnswer : .tooLate) }
        return .success(answer)
    }
}

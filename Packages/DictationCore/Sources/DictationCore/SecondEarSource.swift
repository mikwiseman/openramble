import Foundation

/// Who a dictation asks for a second hearing: at most one recognizer, the one
/// for the language the take is in.
///
/// Whatever goes wrong on this way, the first recognizer's words stand.
public struct SecondEarSource: Sendable {
    /// What a second recognizer hears in 16 kHz samples, or nothing when it
    /// failed. It stops when its task is cancelled. `first` is what the first
    /// one wrote for the same samples: a help to read faster, and nothing it
    /// hears may depend on it.
    public typealias Reader = @Sendable (_ samples: [Float], _ first: String) async -> String?

    /// The longest stretch it is given at once: 30 seconds. A longer take is the
    /// first recognizer's alone, unless `hearsLongTakes`.
    public static let longestTake = 30 * 16_000
    private static let samplesInAMillisecond = 16

    /// What the person taught Ramble. These words are never respelled.
    let taught: [DictionaryReplacement]
    /// Whether a take longer than `longestTake` is heard as well: piece by piece,
    /// as the first recognizer has cut it, while the person speaks. In pieces it
    /// leaves words out, so there the rule keeps every word of the first one
    /// (`respelled`). A take up to that length is read whole, at the end.
    public let hearsLongTakes: Bool
    /// The languages in which the first recognizer decides by ear which of the
    /// second one's words count (`SecondEar.Listener`).
    public let asksTheVoice: Set<SecondEar.Language>
    /// The person writes "еще" and not "ещё" (`WritingHabits`).
    let leavesYoOut: Bool
    /// One for each language that has one here.
    let readers: [SecondEar.Language: Reader]
    /// Whether a text in Latin letters is English, as the system sees it.
    let isEnglish: @Sendable (_ text: String) -> Bool
    /// The longest a person waits for so many samples. Tests in which the second
    /// one answers give it more: a busy Mac can take a second to run anything.
    public var limit: @Sendable (_ samples: Int) -> Duration = { Self.limit(forSamples: $0) }

    public init(
        taught: [DictionaryReplacement],
        leavesYoOut: Bool = false,
        hearsLongTakes: Bool = false,
        asksTheVoice: Set<SecondEar.Language> = [],
        readers: [SecondEar.Language: Reader],
        isEnglish: @escaping @Sendable (_ text: String) -> Bool = { _ in false }
    ) {
        self.taught = taught
        self.leavesYoOut = leavesYoOut
        self.hearsLongTakes = hearsLongTakes
        self.asksTheVoice = asksTheVoice
        self.readers = readers
        self.isEnglish = isEnglish
    }

    /// Whose second recognizer is asked about `text`, if anybody's.
    func language(of text: String) -> SecondEar.Language? {
        SecondEar.language(of: text, isEnglish: { readers[.english] != nil && isEnglish($0) })
            .flatMap { readers[$0] == nil ? nil : $0 }
    }

    /// What the recognizer for `text` hears in `samples`.
    private func read(_ samples: [Float], as text: String) async -> String? {
        guard let language = language(of: text), let read = readers[language] else { return nil }
        return await read(samples, text)
    }

    /// Follows a take that begins now, in case it becomes a long one.
    func follow() -> EarlyReadings<String>? {
        guard hearsLongTakes else { return nil }
        return EarlyReadings(beyond: Self.longestTake, wants: { language(of: $0) != nil }) { samples, text in
            samples.count <= Self.longestTake ? await read(samples, as: text) : nil
        }
    }

    /// Whose second recognizer a take is for, if anybody's.
    func language(of text: String, stretches: [TakeStretch], samples: [Float]) -> SecondEar.Language? {
        guard samples.count <= Self.longestTake || hearsLongTakes && stretches.contains(where: isFor) else { return nil }
        return language(of: text)
    }

    /// The longest a person waits for it. At the limit the first one's words go
    /// in, and the second one is told to stop.
    static func limit(forSamples count: Int) -> Duration {
        .milliseconds(700) + .milliseconds(40) * (Double(count) / 16_000)
    }

    /// What it hears in time.
    ///
    /// - Parameters:
    ///   - language: whose second recognizer the take is for.
    ///   - stretches: how the first one read the take, piece by piece.
    ///   - early: what the second one has read while the person spoke.
    func heard(
        in samples: [Float], language: SecondEar.Language, stretches: [TakeStretch], early: EarlyReadings<String>?
    ) async -> String? {
        guard samples.count > Self.longestTake else {
            early?.cancel()
            guard let read = readers[language] else { return nil }
            let first = stretches.map(\.text).joined(separator: " ")
            return try? await withTranscriptionDeadline(limit(samples.count)) { await read(samples, first) }
        }
        guard let early else { return nil }
        early.close(keeping: stretches.map(\.range))
        // One limit for all that is missing, and never longer than for a take
        // that is read whole.
        let missing = stretches.filter { isFor($0) && !early.progress(of: $0.range).isDone }
        let count = min(missing.reduce(0) { $0 + $1.range.count }, Self.longestTake)
        let end = ContinuousClock.now + limit(count)
        var texts: [String] = []
        var heardAny = false
        for stretch in stretches {
            var text: String?
            if early.progress(of: stretch.range).isDone {
                text = await early.reading(of: stretch.range)
            } else if isFor(stretch) {
                let left = max(.zero, ContinuousClock.now.duration(to: end))
                text = try? await withTranscriptionDeadline(left) {
                    early.progress(of: stretch.range).isStarted
                        ? await early.reading(of: stretch.range)
                        : await read(Array(samples[stretch.range]), as: stretch.text)
                }
            }
            heardAny = heardAny || text != nil
            // Where it has nothing to say, the first one agrees with itself.
            texts.append(text ?? stretch.text)
        }
        early.cancel()
        return heardAny ? texts.joined(separator: " ") : nil
    }

    private func isFor(_ stretch: TakeStretch) -> Bool {
        stretch.range.count <= Self.longestTake && language(of: stretch.text) != nil
    }

    /// The take with the second one's spelling, or nothing when it stays as it is.
    ///
    /// `afterDictionary` is what the pipeline made of the same text: a word it
    /// put in is kept like a taught one. `samples` is how long the take is: a
    /// long one was read in pieces. `scorer` is the first recognizer's, when it
    /// has the whole take at hand: in a language of `asksTheVoice` it decides. It waits for
    /// the engine, so not on the main thread.
    func respelled(
        _ text: String, words: [ASRResult.Word], heard: String, language: SecondEar.Language,
        afterDictionary: String, samples: Int, scorer: AcousticSpanScorer?
    ) -> SecondEar.Outcome? {
        // Both are one letter to the rule. A taught name gets its ё back from
        // the dictionary, which reads the text after this.
        let other = leavesYoOut
            ? heard.replacing("\u{0451}", with: "\u{0435}").replacing("\u{0401}", with: "\u{0415}")
            : heard
        let outcome = SecondEar.respell(
            text,
            words: words,
            // One piece for each word is enough: the rule looks only at the
            // least certain one, and that is what a word's certainty is.
            pieces: words.map { .init(text: "\u{2581}" + $0.text, certainty: $0.confidence ?? 1) },
            other: other,
            language: language,
            keeping: SecondEar.keeping(in: text, afterDictionary: afterDictionary, taught: taught),
            inPieces: samples > Self.longestTake,
            listener: asksTheVoice.contains(language)
                ? scorer.map { .init(length: Int64(samples / Self.samplesInAMillisecond), score: $0) } : nil
        )
        return outcome.changes.isEmpty ? nil : outcome
    }

    /// Whether the respelled take may stand in for `first`: it presses the same
    /// key at the end, breaks the line as often, loses all of the text to
    /// cleanup no more than `first` did, takes back a sentence as often, and
    /// still has every word the dictionary steps had put in.
    static func mayReplace(_ first: TextPipeline.Run, of text: String, by second: TextPipeline.Run) -> Bool {
        guard second.output.command == first.output.command,
              // A spoken "new line" is no command by now but a break in the text.
              second.output.text.count(where: \.isNewline) == first.output.text.count(where: \.isNewline),
              second.output.text.isEmpty == first.output.text.isEmpty else { return false }
        let before = SecondEar.plainWords(in: first.provenance.afterDictionary).map(\.letters)
        let after = SecondEar.plainWords(in: second.provenance.afterDictionary).map(\.letters)
        guard corrections(in: after) == corrections(in: before) else { return false }
        var rest = after[...]
        // In their order, each behind the one before.
        for step in SecondEar.steps(from: SecondEar.plainWords(in: text).map(\.letters), to: before)
        where !step.same && !step.new.isEmpty {
            let name = before[step.new]
            guard let start = rest.indices.first(where: { rest[$0...].starts(with: name) }) else { return false }
            rest = rest[(start + name.count)...]
        }
        return true
    }

    /// How often these words are ones that take a sentence away: "scratch that".
    private static func corrections(in words: [[Unicode.Scalar]]) -> Int {
        CleanVerbatim.corrections.reduce(0) { count, command in
            let command = command.map { Array($0.unicodeScalars) }
            return count + words.indices.count { words[$0...].starts(with: command) }
        }
    }
}

/// One stretch of a take as the recognizer read it.
struct TakeStretch: Sendable, Equatable {
    /// In samples of the take.
    let range: Range<Int>
    let text: String
}

/// What a second hearing did, in numbers only.
public struct SecondEarReport: Sendable, Equatable {
    /// Whose second recognizer it was.
    public let language: SecondEar.Language
    /// How long the take is.
    public let audio: Duration
    /// What the person waited for it.
    public let waited: Duration
    /// Whether it answered in time.
    public let answered: Bool
    /// How many places were respelled.
    public let changes: Int
    /// What of `waited` the first one took to decide by ear; nothing where it
    /// wasn't asked.
    public let decided: Duration?

    public init(
        language: SecondEar.Language, audio: Duration, waited: Duration, answered: Bool, changes: Int,
        decided: Duration? = nil
    ) {
        self.language = language
        self.audio = audio
        self.waited = waited
        self.answered = answered
        self.changes = changes
        self.decided = decided
    }
}

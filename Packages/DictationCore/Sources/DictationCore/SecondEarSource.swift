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
    /// Less than this it isn't given where a stretch was ended without a pause:
    /// in two seconds there are too few words to go by. The first one's stand.
    static let shortestRest = 2 * 16_000
    private static let samplesInAMillisecond = 16

    /// What the person taught Ramble. These words are never respelled.
    let taught: [DictionaryReplacement]
    /// Whether a take longer than `longestTake` is heard as well: piece by piece,
    /// as the first recognizer has cut it, while the person speaks. Where nobody
    /// pauses, as in a noisy place, a piece ends for it alone (`QuietestPlace`).
    /// In pieces it leaves words out, so there the rule keeps every word of the first one
    /// (`respelled`). A take up to that length is read whole, at the end.
    public let hearsLongTakes: Bool
    /// The languages in which the first recognizer decides by ear which of the
    /// second one's words count (`SecondEar.Listener`).
    public internal(set) var asksTheVoice: Set<SecondEar.Language>
    /// The Russian one here writes down strangers and noise as well. Its words count
    /// where the first one hears them too, and nobody asks it for words of its own.
    public var russianNeverWritesAlone = false {
        didSet { if russianNeverWritesAlone { asksTheVoice.insert(.russian) } }
    }
    /// The Russian one where its words stand by themselves: in a whisper, or in a gap
    /// the first one left.
    var aloneInRussian: Reader? { russianNeverWritesAlone ? nil : readers[.russian] }
    /// The person writes "еще" and not "ещё" (`WritingHabits`).
    let leavesYoOut: Bool
    /// One for each language that has one here.
    private(set) var readers: [SecondEar.Language: Reader]
    /// Whisper-only readers that keep non-whisper add-ons (such as the English
    /// café `.orlora`) off for whispered takes. Falls back to `readers` when unset.
    public var whisperReaders: [SecondEar.Language: Reader] = [:]
    /// The English one with the certainty of each word, for a take that the small
    /// network aimed (`TwoReaders`). Nil where the person didn't switch that on.
    public var sureEnglish: (@Sendable (_ samples: [Float]) async -> [TwoReaders.Word]?)?
    /// What it hears while it follows the person's voice: whose words they are, for a whisper
    /// beside others (`LipTeam.heardBesideOthers`). `english` is what it heard without that,
    /// a help to read faster. Nil where it knows no voices.
    public var followingEnglish: (@Sendable (_ english: String, _ samples: [Float]) async -> String?)?
    /// The same for somebody who taught Ramble no voice. It follows a whisper then
    /// (`LastWhisper`), and `signs` say how loud the others were.
    public var followingAWhisper: (@Sendable (_ english: String, _ samples: [Float], _ signs: AimSigns) async -> String?)?
    /// Who weighs the sentences of such a take where the camera saw the person speak
    /// (`LipTeam`). Nil where the person didn't switch that on.
    public var lipListeners: LipListeners?
    /// Whether a text in Latin letters is English, as the system sees it.
    let isEnglish: @Sendable (_ text: String) -> Bool
    /// The longest a person waits for so many samples. Tests in which the second
    /// one answers give it more: a busy Mac can take a second to run anything.
    public var limit: @Sendable (_ samples: Int) -> Duration = { Self.limit(forSamples: $0) }
    var scope: TakeScope?
    /// The Russian one where it was taught the person's voice: a take with Voice
    /// Lock is then written by it, and the first one guards it.
    public var leading: LeadingEarSource?
    /// Per-step raw long-window spoken vs whispered likenesses (`Voice.whisperSteps`)
    /// when Voice Lock is on and the active profile has a whispered mark.
    /// Always `nil` without a whispered mark, leaving today's rules untouched.
    public var whisperVoice: LeadingEarSource.Listener?
    /// The English one for a whisper in another language it knows. Nil where nobody switched that on.
    public var tongue: WhisperTongue?
    /// The English one where it writes the take (`LeadingEnglish`).
    public var leadingEnglish: LeadingEnglishSource?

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

    /// The English one of a take with a camera, wherever it is asked: not while the
    /// one with the mouth has the take, and no text faster than anybody speaks.
    func limitingEnglish(_ reads: EnglishHelperReads?) -> Self {
        guard let reads else { return self }
        var source = self
        source.leadingEnglish?.reads = reads
        if let read = readers[.english] {
            source.readers[.english] = { samples, first in
                guard reads.isOpen, let text = await read(samples, first),
                      !EnglishEyesRule.runaway(text, seconds: Double(samples.count) / 16_000) else { return nil }
                return text
            }
        }
        if let read = whisperReaders[.english] {
            source.whisperReaders[.english] = { samples, first in
                guard reads.isOpen, let text = await read(samples, first),
                      !EnglishEyesRule.runaway(text, seconds: Double(samples.count) / 16_000) else { return nil }
                return text
            }
        }
        return source
    }

    /// Follows a take that begins now, in case it becomes a long one.
    func follow(expectsEnglish: Bool = false) -> EarlyReadings<String>? {
        guard hearsLongTakes || leadingEnglish != nil || leading != nil else { return nil }
        // Decide once, before either helper receives audio. A known text still
        // chooses its own language, even when the prediction was wrong.
        let english = readers[.russian] == nil || (expectsEnglish && readers[.english] != nil)
        let expected: SecondEar.Language = english ? .english : .russian
        let early = EarlyReadings<String>(
            beyond: Self.longestTake, wants: { hearsLongTakes && language(of: $0) != nil }
        ) { samples, text in
            guard samples.count <= Self.longestTake else { return nil }
            guard let text else {
                guard let heard = await readers[expected]?(samples, ""), language(of: heard) == expected else { return nil }
                return heard
            }
            return await read(samples, as: text)
        }
        early.endsUnbrokenSpeech = hearsLongTakes
        early.leading = leading.map { $0.follow { language(of: $0) == .russian } }
        early.leading?.endsUnbrokenSpeech = !english
        early.english = leadingEnglish.map {
            .init($0, expectsEnglish: english) { language(of: $0) == .english }
        }
        return early
    }

    /// Whether one of them writes a take with these words instead of the first one.
    func leads(_ text: String) -> Bool {
        switch language(of: text) {
        case .russian: leading != nil
        case .english: leadingEnglish != nil
        case nil: false
        }
    }

    /// Whose second recognizer a take is for, if anybody's.
    func language(
        of text: String, stretches: [TakeStretch], samples: [Float], early: EarlyReadings<String>?,
        cleaned: Bool = false
    ) -> SecondEar.Language? {
        guard samples.count <= Self.longestTake || hearsLongTakes
            && (cleaned || stretches.contains(where: { !parts(of: $0, early: early).isEmpty })) else { return nil }
        return language(of: text)
    }

    /// What of `stretch` the second one may hear: all of it, or its parts where
    /// the person didn't pause.
    private func parts(of stretch: TakeStretch, early: EarlyReadings<String>?) -> [Range<Int>] {
        guard language(of: stretch.text) != nil else { return [] }
        let parts = early?.parts(of: stretch.range) ?? [stretch.range]
        let shortest = parts == [stretch.range] ? 0 : Self.shortestRest
        return parts.filter { (shortest...Self.longestTake).contains($0.count) }
    }

    /// The longest a person waits for it. At the limit the first one's words go
    /// in, and the second one is told to stop.
    public static func limit(forSamples count: Int) -> Duration {
        .milliseconds(700) + .milliseconds(40) * (Double(count) / 16_000)
    }

    /// What it hears in time.
    ///
    /// - Parameters:
    ///   - language: whose second recognizer the take is for.
    ///   - stretches: how the first one read the take, piece by piece.
    ///   - early: what the second one has read while the person spoke.
    ///   - cleaned: the audio changed, so none of the early readings apply.
    func heard(
        in samples: [Float], language: SecondEar.Language, stretches: [TakeStretch], early: EarlyReadings<String>?,
        cleaned: Bool = false, door: SecondReadingDoor = .open, heard: Range<Int>? = nil
    ) async -> String? {
        let stretch = heard ?? samples.indices
        guard door.allowsAll(of: stretch) else {
            early?.cancel()
            return nil
        }
        guard samples.count > Self.longestTake else {
            early?.cancel()
            let budget = limit(samples.count)
            let first = stretches.map(\.text).joined(separator: " ")
            guard budget > .zero, let read = readers[language] else { return nil }
            let end = ContinuousClock.now + budget
            let answer = try? await withTranscriptionDeadline(budget) { () -> String? in
                guard ContinuousClock.now < end else { return nil }
                return await read(samples, first)
            }
            guard ContinuousClock.now < end, let text = answer, !text.allSatisfy(\.isWhitespace) else { return nil }
            return door.admit(untimed: text, heard: stretch)
        }
        if cleaned, let read = readers[language] {
            // Only the cuts carry over from the first reading, along with each
            // stretch's text as a speculative guess (never changing the helper's
            // words). Use the chosen language even when the new reading supplies
            // no word timings.
            let cuts = stretches.map(\.range.upperBound).filter { $0 < samples.count } + [samples.count]
            return try? await withTranscriptionDeadline(limit(Self.longestTake)) {
                var answers = [String?]()
                var start = 0
                for cut in cuts {
                    while start < cut {
                        let end = min(cut, start + Self.longestTake)
                        guard !Task.isCancelled else { return nil }
                        let guess = stretches
                            .filter { $0.range.lowerBound < end && $0.range.upperBound > start }
                            .map(\.text)
                            .joined(separator: " ")
                        answers.append(await read(Array(samples[start..<end]), guess))
                        start = end
                    }
                }
                // Don't align a partial helper reading against the whole take.
                return answers.contains(nil)
                    ? nil : door.admit(untimed: answers.compactMap { $0 }.joined(separator: " "), heard: stretch)
            }
        }
        guard let early else { return nil }
        let parts = stretches.map { self.parts(of: $0, early: early) }
        early.close(keeping: parts.flatMap(\.self))
        // One limit for all that is missing, and never longer than for a take
        // that is read whole.
        let missing = parts.joined().filter { !early.progress(of: $0).isDone }
        let count = min(missing.reduce(0) { $0 + $1.count }, Self.longestTake)
        let end = ContinuousClock.now + limit(count)
        var texts: [String] = []
        var heardAny = false
        for (stretch, parts) in zip(stretches, parts) {
            var heard: [String] = []
            for part in parts {
                var text: String?
                if early.progress(of: part).isDone {
                    text = await early.reading(of: part)
                } else {
                    let left = ContinuousClock.now.duration(to: end)
                    guard left > .zero, part.lowerBound >= 0, part.upperBound <= samples.count else { continue }
                    text = try? await withTranscriptionDeadline(left) { () -> String? in
                        guard ContinuousClock.now < end else { return nil }
                        return early.progress(of: part).isStarted
                            ? await early.reading(of: part)
                            : await read(Array(samples[part]), as: stretch.text)
                    }
                    guard ContinuousClock.now < end else { continue }
                }
                // A part of a stretch may have been heard in another language.
                if let text, !text.allSatisfy(\.isWhitespace),
                   parts == [stretch.range] || self.language(of: text) == language { heard.append(text) }
            }
            heardAny = heardAny || !heard.isEmpty
            // Where it has nothing to say, the first one agrees with itself.
            // Between two parts it needn't: the rule takes no word away there.
            texts.append(heard.isEmpty ? stretch.text : heard.joined(separator: " "))
        }
        early.cancel()
        return heardAny ? door.admit(untimed: texts.joined(separator: " "), heard: stretch) : nil
    }

    /// The second reading as the rule sees it: without ё when the person leaves
    /// it out.
    func prepared(_ heard: String) -> String {
        leavesYoOut
            ? heard.replacing("\u{0451}", with: "\u{0435}").replacing("\u{0401}", with: "\u{0415}")
            : heard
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
        let other = prepared(heard)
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
    /// cleanup no more than `first` did, takes back the same sentence, still
    /// has every word the dictionary steps had put in, and — when `other` is
    /// given — writes no word that stands in neither finished reading.
    static func mayReplace(
        _ first: TextPipeline.Run,
        of text: String,
        by second: TextPipeline.Run,
        from other: TextPipeline.Run? = nil
    ) -> Bool {
        guard second.output.command == first.output.command,
              // A spoken "new line" is no command by now but a break in the text.
              second.output.text.count(where: \.isNewline) == first.output.text.count(where: \.isNewline),
              second.output.text.isEmpty == first.output.text.isEmpty else { return false }
        let original = SecondEar.Written(first.provenance.afterDictionary)
        let revised = SecondEar.Written(second.provenance.afterDictionary)
        guard original.keepsTakeBacks(in: revised) else { return false }
        let before = original.words.map(\.letters)
        let after = revised.words.map(\.letters)
        var rest = after[...]
        // In their order, each behind the one before.
        for step in SecondEar.steps(from: SecondEar.plainWords(in: text).map(\.letters), to: before)
        where !step.same && !step.new.isEmpty {
            let name = before[step.new]
            guard let start = rest.indices.first(where: { rest[$0...].starts(with: name) }) else { return false }
            rest = rest[(start + name.count)...]
        }
        if let other {
            guard SecondEar.keepsOnlyKnownWords(
                second.output.text, from: first.output.text, and: other.output.text
            ) else { return false }
        }
        return true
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
    /// By which rule the second one led the take; nothing where it didn't.
    public let led: LeadingEar.Reason?
    /// Whose words a whispered take has; nothing where it wasn't one.
    public let whisper: WhisperMode.Source?
    /// How many long numbers of the first one are not in the text (`LeadingEar.Outcome`).
    public let numbersLeftOut: Int

    public init(
        language: SecondEar.Language, audio: Duration, waited: Duration, answered: Bool, changes: Int,
        decided: Duration? = nil, led: LeadingEar.Reason? = nil, whisper: WhisperMode.Source? = nil,
        numbersLeftOut: Int = 0
    ) {
        self.language = language
        self.audio = audio
        self.waited = waited
        self.answered = answered
        self.changes = changes
        self.decided = decided
        self.led = led
        self.whisper = whisper
        self.numbersLeftOut = numbersLeftOut
    }
}

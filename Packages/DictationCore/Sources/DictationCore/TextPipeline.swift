import Foundation

/// Command spoken at the end of the dictation.
///
/// “Send” at the end of the phrase is not text, but an action: the user expects that
/// the message will go away, and not that the word will appear in the input field.
public enum TrailingCommand: String, Sendable, Equatable, CaseIterable {
    case pressReturn
    case newLine

    /// The Russian "энтер" as the recognizer often writes it. Alone it is a command
    /// only after Russian words. It stands behind "press enter", which ends in it.
    static let latinEnter = "enter"

    /// Pronunciation options in Russian and English.
    var phrases: [String] {
        switch self {
        case .pressReturn:
            return ["\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}", "\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{0438}\u{0442}\u{044C}", "\u{044D}\u{043D}\u{0442}\u{0435}\u{0440}", "send it", "press enter", TrailingCommand.latinEnter]
        case .newLine:
            return ["\u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}", "\u{0441} \u{043D}\u{043E}\u{0432}\u{043E}\u{0439} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0438}", "new line"]
        }
    }
}

/// Parsing the final command.
public enum TrailingCommandParser {
    public struct Result: Sendable, Equatable {
        public let text: String
        public let command: TrailingCommand?
    }

    /// Separate the command from the text.
    ///
    /// Only the very tail of the phrase is parsed: the word “send” in the middle
    /// sentences are an ordinary word, not a command.
    public static func parse(_ text: String) -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Result(text: trimmed, command: nil) }

        let punctuation = CharacterSet(charactersIn: ".!?,;: ")
        let strippedTail = trimmed.lowercased().trimmingCharacters(in: punctuation)

        for command in TrailingCommand.allCases {
            for phrase in command.phrases where strippedTail.hasSuffix(phrase) {
                // “Send it?” is a question. “Ready? Send it.” still submits.
                if command == .pressReturn,
                   trimmed.unicodeScalars.reversed().prefix(while: punctuation.contains).contains("?") {
                    return Result(text: trimmed, command: nil)
                }
                // The command must be a separate word, not the tail of another.
                // Any whitespace sets it apart: after a long pause in prose the
                // paragraph mark has already become a blank line. What touches
                // the command is the last scalar before it: " \u{0301}" is one
                // Character that starts with a space and ends with a mark.
                let cutoff = strippedTail.index(strippedTail.endIndex, offsetBy: -phrase.count)
                if cutoff > strippedTail.startIndex {
                    let preceding = strippedTail[strippedTail.index(before: cutoff)]
                    guard preceding.unicodeScalars.last?.properties.isWhitespace == true else { continue }
                }

                let withoutCommand = stripSuffix(phrase, from: trimmed)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:"))
                if phrase == TrailingCommand.latinEnter,
                   !withoutCommand.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter) { continue }

                // A command spoken alone is just a word.
                //
                // There is no text left to insert, and you have to press Return in someone else's window
                // one guess is impossible: the sent message is not recalled.
                // Previously, such a dictation would go nowhere - empty text
                // canceled both the insertion and the click itself.
                guard !withoutCommand.isEmpty else { return Result(text: trimmed, command: nil) }

                if command == .pressReturn, LiteralRequest.includesEnding(withoutCommand) {
                    return Result(text: trimmed, command: nil)
                }
                return Result(text: withoutCommand, command: command)
            }
        }
        return Result(text: trimmed, command: nil)
    }

    private static func stripSuffix(_ phrase: String, from text: String) -> String {
        // We search in the string itself, and not in its copy reduced to lower case.
        // The cast has its own length: the Turkish "İ" turns into two characters, and
        // positions found in the copy cut the original in the wrong place - until it falls
        // when going beyond line boundaries.
        guard let range = text.range(of: phrase, options: [.backwards, .caseInsensitive]) else {
            return text
        }
        return String(text[text.startIndex..<range.lowerBound])
    }
}

/// Anything that can turn recognized text into text to insert.
///
/// Exists so the application can choose its implementation while this package
/// keeps its own. That distinction matters more than it looks: the conformance
/// fixtures are recordings of the Swift pipeline below, and if this package
/// delegated to the shared core instead, the fixtures would be recordings of
/// the thing they are meant to check. The two implementations have to stay
/// genuinely independent for the comparison to mean anything.
public protocol TextProcessing: Sendable {
    func run(_ recognized: String) -> TextPipeline.Run
    /// With timings but no scorer, a pause displaced the sound. Keep the
    /// original spelling wherever a name would need acoustic verification.
    func run(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?
    ) -> TextPipeline.Run
    /// Whether the person wants every word as it was said, "um" too.
    var isWordForWord: Bool { get }
    /// Keep every ordinary text stage, including “new line”, but never press Return.
    var withoutReturn: any TextProcessing { get }
}

extension TextProcessing {
    public var isWordForWord: Bool { false }
    // An unfamiliar processor cannot safely be asked to remove a command.
    public var withoutReturn: any TextProcessing { TextPipeline(toneProfile: .literal) }

    public func run(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?
    ) -> TextPipeline.Run {
        run(recognized)
    }
}

/// The full path from the recognized text to what the user sees.
///
/// **Table of stages.** The order is fixed and checked by golden tests for
/// each border (`TextPipelineContractTests`):
///
/// | # | Stage | What does |
/// |---|---|---|
/// | 0 | pauses | a full stop written for a pause inside a sentence goes; letters said one by one become an abbreviation; split "to day" / "to night" / "to morrow" join in English; a paragraph mark becomes a blank line in prose, a space elsewhere |
/// | 1 | command parser | separates the final command - before all replacements, otherwise the dictionary will touch it |
/// | 2 | dictionary: exact pass | literal dictionary entries, with cases |
/// | 3 | span detection | first calculation of protected pieces |
/// | 4 | dictionary: phonetic selection | guesses - only outside of spans |
/// | 4.5 | dictionary: name spelling | a name the recognizer spelled its own way ("anti-gravity", "test flight") - only outside of spans |
/// | 4.6 | context-gated term pack | built-in AI & developer pack + English phonetic near-misses gated on surrounding evidence |
/// | 5 | Clean Verbatim | deletes hesitations, hedges, stutters, spoken corrections - never rewords; spans are atomic |
/// | 5.5 | spoken punctuation | Russian marks said aloud: "запятая" → ",", "новая строка" → line break in prose; not in terminals or code editors |
/// | 6 | written forms | a spoken e-mail address or link as written: "at" → "@", "slash" → "/"; a Russian number in digits: "сорок пять" → "45"; spans untouched |
/// | 7 | typography-fold | 12 characters, no spans |
/// | 8 | polisher | spaces, punctuation, first letter - outside of spans |
/// | 8.1 | names | everyday apps: "in telegram" → "in Telegram" where the ordinary word can't be meant |
/// | 8.2 | ё | "еще" → "ещё" where a Russian word is never written with е; taught words and spans untouched |
/// | 8.3 | tone | apply the selected casing and punctuation profile |
/// | 8.5 | voice snippets | expand saved triggers verbatim |
/// | 8.6 | short Russian phrases | infer missing marks and capitals outside saved text |
/// | 9 | materialize `.newLine` | strictly last: polisher trims `\n` |
///
/// The key to the entire protection model: **exact replacement comes before spans at all
/// exist**. This is the rule “the clear will of a person is higher than the protection of span” -
/// There is no need to write a separate precedent rule, order is the rule.
public struct TextPipeline: Sendable, TextProcessing {
    public struct Output: Sendable, Equatable {
        /// Text ready to be inserted.
        public let text: String
        /// What to click after inserting, if the user asked for it.
        ///
        /// The line break does not appear here: it is already in the text. Pressing it does not
        /// do - Return in someone else's window sends a message rather than transferring it
        /// string.
        public let command: TrailingCommand?

        /// Public so an implementation outside this package can produce one.
        /// The shared core does; see `TextProcessing`.
        public init(text: String, command: TrailingCommand?) {
            self.text = text
            self.command = command
        }
    }

    /// The result of the run along with the origin of the text.
    public struct Run: Sendable, Equatable {
        public let output: Output
        public let provenance: PipelineProvenance

        public init(output: Output, provenance: PipelineProvenance) {
            self.output = output
            self.provenance = provenance
        }
    }

    private let replacements: [DictionaryReplacement]
    private let snippets: [VoiceSnippet]
    private var allowPressReturnCommand: Bool
    /// Phonetic selection switch - exists for the purpose of measuring “is it necessary
    /// it’s generally on top of the acoustic prompt” (WAI_EVAL_PIPELINE=exact).
    private let phoneticMatching: Bool
    /// "Scratch that" removes a sentence when dictating; a meeting transcript
    /// keeps what was said. See `CleanVerbatim`.
    private let spokenCorrections: Bool
    /// Where the text is going. Prose apps get paragraph breaks; verbatim apps
    /// (terminals, editors, anything unknown) never receive a newline they did
    /// not ask for. See `PromptModePolicy`.
    private let mode: PromptMode
    /// Context for gated built-in pack and English phonetic candidate retrieval.
    private let context: DictationContext
    /// Optional deterministic tone/casing profile (`nil` keeps legacy `PromptMode` output).
    private let toneProfile: ToneProfile?

    public init(
        replacements: [DictionaryReplacement] = [],
        snippets: [VoiceSnippet] = [],
        allowPressReturnCommand: Bool = false,
        phoneticMatching: Bool = true,
        spokenCorrections: Bool = true,
        mode: PromptMode = .verbatim,
        context: DictationContext = .empty,
        toneProfile: ToneProfile? = nil
    ) {
        self.replacements = replacements
        self.snippets = snippets
        self.allowPressReturnCommand = allowPressReturnCommand
        self.phoneticMatching = phoneticMatching
        self.spokenCorrections = spokenCorrections
        self.mode = mode
        self.context = context
        self.toneProfile = toneProfile
    }

    /// Whether `text` closes with a full stop, question mark, exclamation or
    /// ellipsis — what makes a trailing command its own sentence.
    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return CleanVerbatim.sentenceEnding.contains(last)
    }

    // An ASR stop can split “don't. Send it.” Never discard that veto,
    // even if cleaning a hesitation made the ending look like a command.
    private static func endsInNegation(_ prefix: String) -> Bool {
        var words = prefix.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" })
        guard let last = words.popLast() else { return false }
        switch last {
        case "don't", "don’t", "never", "не": return true
        case "not": return words.last == "do"
        default: return false
        }
    }

    /// The words of a phrase without marks and capitals.
    static func bareWords(_ phrase: String) -> [String] {
        let edges = CharacterSet(charactersIn: ".,!?;:…")
        // Match the dictionary's е/ё rule only when checking ownership.
        return YoRestoration.fold(phrase).lowercased().split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: edges) }.filter { !$0.isEmpty }
    }

    /// The saved phrases with a "to night" of their own, in bare words.
    private var savedSplitDays: [[String]] {
        (snippets.filter { !$0.expansion.isEmpty }.map(\.trigger) + replacements.map(\.spoken))
            .map(Self.bareWords).filter(SplitTimeWords.areSplit)
    }

    /// A shortcut can own just part of “press enter”, or even expand to
    /// another command. Check its spoken position, never the expanded result.
    /// Ordinary case preferences leave the spoken command intact.
    private func savedEnding(_ text: String, before: String, beforeSnippets: () -> String) -> Bool {
        guard !snippets.isEmpty || !replacements.isEmpty else { return false }
        let words = Self.bareWords
        let spoken = words(text)
        let command = Array(spoken.dropFirst(words(before).count))
        // Only a trigger ending in a command word can cross this boundary.
        // Most dictionaries can skip replaying spelling and typography entirely.
        func candidate(_ trigger: String) -> [String]? {
            let key = words(trigger)
            guard let last = key.last, command.contains(last) else { return nil }
            return key
        }
        let entries = replacements.compactMap { entry -> [String]? in
            guard let key = candidate(entry.spoken),
                  entry.spoken.lowercased() != entry.written.lowercased() else { return nil }
            return key
        }
        let shortcuts = snippets.compactMap { $0.expansion.isEmpty ? nil : candidate($0.trigger) }
        guard !entries.isEmpty || !shortcuts.isEmpty else { return false }

        func overlaps(_ key: [String], in phrase: [String]) -> Bool {
            guard let first = key.first else { return false }
            return phrase.indices.suffix(command.count).contains { end in
                let begin = end + 1 - key.count
                guard begin >= 0, phrase[begin].hasSuffix(first),
                      phrase[(begin + 1)..<(end + 1)].elementsEqual(key.dropFirst()) else { return false }
                // The dictionary can start at “draft” in “unsent-draft”, never in “overdraft”.
                guard let previous = phrase[begin].dropLast(first.count).last else { return true }
                return !previous.isLetter && !previous.isNumber
            }
        }
        func claimed(_ phrase: [String]) -> Bool {
            entries.contains { overlaps($0, in: phrase) } || shortcuts.contains { overlaps($0, in: phrase) }
        }
        if claimed(spoken) { return true }

        // A spelling can complete a later rule. Replay only the body, always
        // keeping the original command words so an expansion cannot supply one.
        let spelled = DictionaryReplacements.applyExact(replacements, to: before)
        if spelled != before, claimed(words(spelled) + command) { return true }
        guard !shortcuts.isEmpty else { return false }
        // A hesitation, spoken number or spelling can complete a saved phrase.
        // Check exactly what reaches the snippet matcher before an expansion
        // can turn those words into another apparent “Send it”.
        func claimsCommand(_ stage: String) -> Bool {
            let phrase = words(stage)
            return !phrase.suffix(command.count).elementsEqual(command)
                || shortcuts.contains { overlaps($0, in: phrase) }
        }
        let prepared = beforeSnippets()
        if claimsCommand(prepared) { return true }

        // Snippets expand once. A shortcut may leave what looks like
        // another trigger at the end. Keep the draft without expanding it again.
        let expanded = VoiceSnippets.applyAfterSpelling(
            snippets, source: text, to: prepared, replacements: replacements
        )
        return expanded != prepared && claimsCommand(expanded)
    }

    private func transform(
        _ text: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?,
        acousticConfig: AcousticVerificationConfig
    ) -> (afterDictionary: String, polished: String) {
        let (afterDictionary, toned, spokenMarks) = prepareSnippets(
            text, timedWords: timedWords, scoreSpan: scoreSpan, acousticConfig: acousticConfig
        )
        // Stage 8.5: voice snippets expand verbatim outside spans so URLs,
        // e-mail addresses, templates, and exact casing survive untouched.
        let expanded = VoiceSnippets.applyAfterSpelling(
            snippets, source: text, to: toned, replacements: replacements
        )
        // Inserting a comma can break a multiword shortcut. Match it first
        // and leave expansions, dictionary edits and spoken marks alone.
        guard !spokenMarks, afterDictionary == text, expanded == toned,
              context.appCategory != .terminal, context.appCategory != .codeEditor,
              toneProfile != .codeTerminal, toneProfile != .literal else {
            return (afterDictionary, expanded)
        }
        return (afterDictionary, RussianMarks.apply(expanded, source: text, replacements: replacements))
    }

    /// Shared by the ordinary draft and the saved ending check.
    private func prepareSnippets(
        _ text: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?,
        acousticConfig: AcousticVerificationConfig
    ) -> (afterDictionary: String, toned: String, spokenMarks: Bool) {
        // Stage 2: exact pass - before spans exist.
        let exact = DictionaryReplacements.applyExact(replacements, to: text)
        // Stage 3: the first calculation of spans is based on the result of exact replacements.
        let spansAfterExact = ProtectedSpanDetector.detect(in: exact)
        // Stage 4: phonetic selection outside of spans.
        let phonetic = phoneticMatching
            ? DictionaryReplacements.applyPhonetic(replacements, to: exact, protecting: spansAfterExact)
            : exact
        // Stage 4.5 & 4.6 share one per-take acoustic verifier budget.
        let verifier = AcousticVerifier(timedWords: timedWords, scorer: scoreSpan, config: acousticConfig)
        // Stage 4.4: a taught Latin name the recognizer wrote in Russian letters.
        let heard = phoneticMatching
            ? HeardNames.apply(
                replacements,
                ownNames: context.ownNames,
                to: phonetic,
                protecting: ProtectedSpanDetector.detect(in: phonetic),
                verifier: verifier
            )
            : phonetic
        // Stage 4.5: a name in the recognizer's own spelling. It reads the
        // words the passes before it wrote, so it comes last, and it is a guess
        // like the phonetic one, so the same switch turns it off.
        let afterNameSpelling = phoneticMatching
            ? NameSpelling.apply(
                replacements,
                to: heard,
                protecting: ProtectedSpanDetector.detect(in: heard),
                verifier: verifier
            )
            : exact
        // Stage 4.6: context-gated built-in pack + English phonetic candidate retrieval.
        let afterDictionary = (phoneticMatching && context.isActive)
            ? ContextTermResolver.apply(
                replacements,
                to: afterNameSpelling,
                protecting: ProtectedSpanDetector.detect(in: afterNameSpelling),
                context: context,
                verifier: verifier
            )
            : afterNameSpelling

        // Stage 5: Clean Verbatim - only deletes, so it cannot write a word
        // that was not said. `afterDictionary` stays the checkpoint before it.
        let cleaned = CleanVerbatim.clean(
            afterDictionary,
            spokenCorrections: spokenCorrections,
            protectedWords: CleanVerbatim.protectedWords(from: replacements),
            mode: mode
        )

        // Stage 5.2: a day, a month or a number taken back out loud: "Tuesday,
        // no, Wednesday". After cleanup, so a hesitation does not hide the
        // correction, and before numbers are written in digits. A meeting
        // transcript keeps what was said.
        let settled = spokenCorrections ? ChangeOfMind.apply(cleaned) : cleaned

        // Stage 5.5: Russian punctuation said aloud, as marks: "запятая" ",".
        // After cleanup, so a hesitation cannot sit between a word and its mark.
        let punctuated = SpokenPunctuation.apply(settled, mode: mode, appCategory: context.appCategory)

        // Stage 6: a spoken e-mail address or link in its written form, and
        // a Russian number said in words in digits. It rewrites only the
        // words of the form it matches.
        let written = WrittenForms.write(punctuated)

        // Stage 6.5: explicit spoken bullets in prose mode only.
        let listed = SpokenLists.format(
            written,
            mode: mode,
            protecting: ProtectedSpanDetector.detect(in: written)
        )

        // Stage 7: collapsing typography outside of spans.
        let folded = TypographyFold.fold(
            listed,
            protecting: ProtectedSpanDetector.detect(in: listed)
        )
        // Stage 8: polisher (recalculates spans itself). The English "I" gets
        // its capital here, with the first letter of the take.
        let spelled = TranscriptPolisher.polish(EnglishPronoun.capitalize(folded))
        // Stage 8.1: names of everyday apps the recognizer left small. A
        // terminal takes commands, where "codex" is small, and whoever wants
        // the words as they were said gets them.
        let polished = context.useBuiltInPack && context.appCategory != .terminal && toneProfile != .literal
            ? EverydayNames.capitalize(spelled, taught: replacements.map(\.written))
            : spelled
        // Stage 8.2: ё where a Russian word is never written without it. It
        // reads the finished words: invisible characters are gone and a name
        // has its capital. Words the person taught stay as they taught them.
        // Who writes "еще" and "Вы" themselves gets them from Ramble too.
        let restored = context.leavesYoOut
            ? polished
            : YoRestoration.restore(polished, taught: YoRestoration.taughtWords(from: replacements))
        let yo = context.writesYouLarge ? WritingHabits.withLargeYou(restored) : restored
        // Stage 8.3: deterministic tone & casing profile (zero-LLM), before
        // voice snippets so snippet expansions always land verbatim.
        let toned: String
        if let toneProfile {
            toned = ToneFormatter.apply(
                yo,
                profile: toneProfile,
                protecting: ProtectedSpanDetector.detect(in: yo)
            )
        } else {
            toned = yo
        }
        return (afterDictionary, toned, punctuated != settled)
    }

    public var isWordForWord: Bool { toneProfile == .literal }

    public var withoutReturn: any TextProcessing {
        var copy = self
        copy.allowPressReturnCommand = false
        return copy
    }

    /// Let the Mac leave a verbatim draft untouched when applying shell formatting.
    public static func requestsLiteralDraft(_ recognized: String) -> Bool {
        LiteralRequest.wholeDraft(recognized)
    }

    public func process(_ recognized: String) -> Output {
        run(recognized).output
    }

    public func process(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?
    ) -> Output {
        run(recognized, timedWords: timedWords, scoreSpan: scoreSpan).output
    }

    /// Same as `process`, but with a record of the origin of the text.
    ///
    /// Origin is built **unconditionally** - it does not depend on any
    /// custom toggle switch. The only path is the same: `process`
    /// calls `run` and throws away the entry, so “branches without provenance”
    /// does not exist in the product.
    public func run(_ recognized: String) -> Run {
        run(recognized, timedWords: [], scoreSpan: nil, acousticConfig: .default)
    }

    public func run(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?
    ) -> Run {
        run(recognized, timedWords: timedWords, scoreSpan: scoreSpan, acousticConfig: .default)
    }

    public func run(
        _ recognized: String,
        timedWords: [TimedWordSpan],
        scoreSpan: AcousticSpanScorer?,
        acousticConfig: AcousticVerificationConfig
    ) -> Run {
        // Stage 0: a full stop written for a pause inside a sentence goes, and
        // letters said one by one become an abbreviation, which the dictionary
        // can then read. A paragraph mark (`ParagraphBreaks`) is a blank line
        // where prose is going and a plain space everywhere else.
        let literal = toneProfile == .literal || Self.requestsLiteralDraft(recognized)
        let joined = literal ? recognized : SpelledLetters.join(FalseStops.join(recognized, mode: mode))
        // A paragraph still separates "to" and "day" here, even in verbatim mode.
        let words = literal ? joined : SplitTimeWords.join(joined, except: savedSplitDays)
        let recognized = words.replacingOccurrences(
            of: String(ParagraphBreaks.marker),
            with: (!literal && mode == .prose) ? "\n\n" : " "
        )
        // A literal draft bypasses cleanup, formatting and command parsing together.
        if literal {
            let output = Output(text: recognized, command: nil)
            return Run(
                output: output,
                provenance: PipelineProvenance(
                    afterDictionary: recognized,
                    finalText: output.text,
                    spans: ProtectedSpanDetector.detect(in: output.text)
                )
            )
        }
        func beforeSnippets() -> String {
            prepareSnippets(
                recognized, timedWords: timedWords, scoreSpan: scoreSpan, acousticConfig: acousticConfig
            ).toned
        }
        var parsed = TrailingCommandParser.parse(recognized)
        // The cleanup retry may repair a sentence boundary, never a veto.
        var refusedOnlyAsMidSentence = false
        if parsed.command == .pressReturn {
            let allowed = allowPressReturnCommand && !Self.endsInNegation(parsed.text)
                && !savedEnding(recognized, before: parsed.text, beforeSnippets: beforeSnippets)
            if !allowed || !Self.endsSentence(parsed.text) {
                refusedOnlyAsMidSentence = allowed
                parsed = TrailingCommandParser.Result(text: recognized, command: nil)
            }
        }

        var stages = transform(
            parsed.text,
            timedWords: timedWords,
            scoreSpan: scoreSpan,
            acousticConfig: acousticConfig
        )
        // A hesitation or stutter right before "Send it." hides it from the
        // parser above ("…first. Um, send it.") and is gone once the text is
        // clean, so Return is decided once more on the cleaned text, by the
        // same rules: allowed here, and "Send it." as its own final sentence.
        // Only when "Send it." was the last thing said: words after it that
        // cleanup removed ("Stop, scratch that.") were taking the send back,
        // and a dictionary entry that writes "send it" was never the command.
        // The sentence end has to be said as well, so it is checked again on
        // what was said, cleaned the same way but without the dictionary: a
        // full stop an entry writes ("Acme Inc.") is not one.
        if refusedOnlyAsMidSentence, parsed.command == nil {
            let words = CleanVerbatim.clean(recognized, spokenCorrections: spokenCorrections, mode: mode)
            let said = TrailingCommandParser.parse(words)
            let cleaned = TrailingCommandParser.parse(stages.polished)
            if said.command == .pressReturn, Self.endsSentence(said.text),
               !Self.endsInNegation(said.text),
               !savedEnding(words, before: said.text, beforeSnippets: beforeSnippets),
               cleaned.command == .pressReturn, Self.endsSentence(cleaned.text) {
                parsed = cleaned
                stages.polished = cleaned.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // A command with nothing left to act on is just words, as when it is
        // spoken alone — never an empty insert that reads as "nothing was
        // recognized" with the command silently gone. Before a Return, nothing
        // but hesitation is nothing too: "Um. Send it." never sends "Um.".
        // Cleanup or a saved phrase can also expose a final “don't” or “не”.
        if let command = parsed.command,
           stages.polished.isEmpty || CleanVerbatim.isOnlyHesitation(stages.polished)
               || (command == .pressReturn && Self.endsInNegation(stages.polished)) {
            parsed = TrailingCommandParser.Result(text: recognized, command: nil)
            stages = transform(
                recognized,
                timedWords: timedWords,
                scoreSpan: scoreSpan,
                acousticConfig: acousticConfig
            )
        }
        let afterDictionary = stages.afterDictionary
        let polished = stages.polished

        // Stage 9: materialization of the “new line” - strictly the last one, otherwise
        // the polisher will cut off the transfer with its trim.
        let output: Output
        if parsed.command == .newLine, !polished.isEmpty {
            // "New line" is a command that cannot be executed by pressing: Return
            // would send a message. Therefore, the transfer goes directly into the text - it
            // inserted along with it. Previously, words were cut out from the text, and in return
            // nothing happened: the entire team disappeared.
            output = Output(text: polished + "\n", command: nil)
        } else {
            output = Output(text: polished, command: parsed.command)
        }

        return Run(
            output: output,
            provenance: PipelineProvenance(
                afterDictionary: afterDictionary,
                finalText: output.text,
                spans: ProtectedSpanDetector.detect(in: output.text)
            )
        )
    }
}

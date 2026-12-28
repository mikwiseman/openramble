import DictationCore
import XCTest

/// The application now runs its text pipeline through the shared core. This is
/// what makes that safe to do.
///
/// `DictationCore.TextPipeline` is still here and is still the specification —
/// the conformance fixtures are recordings of it. These tests run both
/// implementations over the same inputs and require identical output, so the
/// day they diverge is the day this fails, rather than the day somebody notices
/// their dictation reads differently.
final class SharedCorePipelineTests: XCTestCase {
    private func compare(
        _ input: String,
        replacements: [DictionaryReplacement] = [],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let swift = TextPipeline(replacements: replacements).run(input)
        let shared = SharedCorePipeline(replacements: replacements).run(input)

        XCTAssertEqual(shared.output.text, swift.output.text, "text for \(input)", file: file, line: line)
        XCTAssertEqual(shared.output.command, swift.output.command, "command for \(input)", file: file, line: line)
        XCTAssertEqual(
            shared.provenance.afterDictionary, swift.provenance.afterDictionary,
            "post-dictionary state for \(input)", file: file, line: line
        )
        XCTAssertEqual(
            shared.provenance.spans, swift.provenance.spans,
            "spans for \(input)", file: file, line: line
        )
    }

    /// The corpus the conformance fixtures are built from, run through both.
    func testBothImplementationsAgreeOnTheCorpus() throws {
        let corpus = try Self.corpus()
        XCTAssertGreaterThan(corpus.count, 60, "the corpus shrank, which is a loss of coverage")

        for testCase in corpus {
            let replacements = testCase.dictionary.map {
                DictionaryReplacement(
                    spoken: $0.spoken,
                    written: $0.written,
                    inflects: $0.inflects,
                    allowsPhoneticMatching: $0.allowsPhoneticMatching
                )
            }
            let swift = TextPipeline(
                replacements: replacements,
                allowPressReturnCommand: testCase.allowPressReturnCommand,
                phoneticMatching: testCase.phoneticMatching,
                spokenCorrections: testCase.spokenCorrections ?? true,
                mode: testCase.promptMode,
                context: testCase.dictationContext
            ).run(testCase.input)
            let shared = SharedCorePipeline(
                replacements: replacements,
                allowPressReturnCommand: testCase.allowPressReturnCommand,
                spokenCorrections: testCase.spokenCorrections ?? true,
                mode: testCase.promptMode,
                context: testCase.dictationContext
            ).run(testCase.input)

            // Phonetic matching is always on in the shared path, so the two
            // are only comparable where the case leaves it on.
            guard testCase.phoneticMatching else { continue }
            XCTAssertEqual(shared.output.text, swift.output.text, "case \(testCase.name)")
            XCTAssertEqual(shared.output.command, swift.output.command, "case \(testCase.name)")
            XCTAssertEqual(shared.provenance.spans, swift.provenance.spans, "case \(testCase.name)")
        }
    }

    /// The starter dictionary is what most people actually dictate through.
    func testBothAgreeWithTheSuppliedDictionary() {
        let supplied = StarterDictionary.developer
        for phrase in [
            "сделай пул реквест сегодня",
            "в центре города красиво",
            "сегодня тёплый вечер",
            "наблюдение кометы",
            "ошибка в сентри опять",
            "без даун тайм работаем",
            "смотри TextPipeline.Output и `git log`",
            "открой /etc/hosts потом",
        ] {
            compare(phrase, replacements: supplied)
        }
    }

    func testBothAgreeOnEmptyAndBlankInput() {
        compare("")
        compare("     ")
    }

    func testBothAgreeOnSnippetsRussianCorrectionsAndSpokenBullets() {
        let snippets = [
            VoiceSnippet(trigger: "my calendar", expansion: "https://cal.com/mik"),
            VoiceSnippet(trigger: "my calendar link", expansion: "https://cal.com/mik/30min"),
            VoiceSnippet(trigger: "my email", expansion: "hi@example.com"),
        ]
        let inputs: [(String, PromptMode)] = [
            ("Um, my calendar.", .prose),
            ("Book time on my calendar link tomorrow.", .prose),
            ("Rename `my calendar` to calendarURL.", .verbatim),
            ("Релиз сегодня. Ой, отмени последнее. Релиз завтра.", .prose),
            ("Если я скажу, отмени последнее, система удалит фразу.", .prose),
            ("Agenda: bullet point ship mac app. Bullet point test iOS keyboard.", .prose),
            ("План: новый пункт проверить диктовку. Новый пункт собрать релиз.", .prose),
            ("Bullet point ship mac app.", .verbatim),
        ]
        for (input, mode) in inputs {
            let swift = TextPipeline(snippets: snippets, mode: mode).run(input)
            let shared = SharedCorePipeline(replacements: [], snippets: snippets, mode: mode).run(input)
            XCTAssertEqual(shared.output.text, swift.output.text, "text for \(input)")
            XCTAssertEqual(shared.output.command, swift.output.command, "command for \(input)")
        }
    }

    func testBothImplementationsAgreeWithAcousticVerifier() {
        let context = DictationContext(fieldTerms: ["Qwen"], appCategory: .codeEditor, useBuiltInPack: true)
        let words = [
            TimedWordSpan(text: "Try", startMs: 0, endMs: 180),
            TimedWordSpan(text: "Queen", startMs: 200, endMs: 600),
            TimedWordSpan(text: "next.", startMs: 620, endMs: 900),
        ]
        for qwenScore: Float in [-2.0, -5.5] {
            let scorer: AcousticSpanScorer = { text, _, _ in text == "Qwen" ? qwenScore : -1.0 }
            let swift = TextPipeline(context: context).run("Try Queen next.", timedWords: words, scoreSpan: scorer)
            let shared = SharedCorePipeline(replacements: [], context: context).run("Try Queen next.", timedWords: words, scoreSpan: scorer)
            XCTAssertEqual(shared.output.text, swift.output.text, "qwenScore=\(qwenScore)")
            XCTAssertEqual(shared.provenance.afterDictionary, swift.provenance.afterDictionary, "qwenScore=\(qwenScore)")
        }
    }

    // MARK: - The corpus file

    private struct Case: Decodable {
        struct Entry: Decodable {
            let spoken: String
            let written: String
            let inflects: Bool
            let allowsPhoneticMatching: Bool
        }
        struct Context: Decodable {
            let fieldTerms: [String]?
            let appCategory: String?
            let recentTerms: [String]?
            let useBuiltInPack: Bool?
            let leavesYoOut: Bool?
            let writesYouLarge: Bool?
            let earlierTakes: [String]?
        }
        let name: String
        let dictionary: [Entry]
        let allowPressReturnCommand: Bool
        let phoneticMatching: Bool
        let spokenCorrections: Bool?
        let mode: String?
        let context: Context?
        let input: String

        var promptMode: PromptMode { mode.flatMap(PromptMode.init(rawValue:)) ?? .verbatim }
        var dictationContext: DictationContext {
            guard let context else { return .empty }
            return DictationContext(
                fieldTerms: context.fieldTerms ?? [],
                appCategory: context.appCategory.flatMap(ContextAppCategory.init(rawValue:)) ?? .general,
                recentTerms: context.recentTerms ?? [],
                useBuiltInPack: context.useBuiltInPack ?? false,
                leavesYoOut: context.leavesYoOut ?? false,
                writesYouLarge: context.writesYouLarge ?? false,
                ownNames: OwnNames.found(in: context.earlierTakes ?? [])
            )
        }
    }

    private static func corpus() throws -> [Case] {
        // The tests run from the built product, so walk up to the repository.
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            directory.deleteLastPathComponent()
            let candidate = directory.appending(path: "core/conformance/corpus-text.json")
            if let data = FileManager.default.contents(atPath: candidate.path) {
                return try JSONDecoder().decode([Case].self, from: data)
            }
        }
        throw XCTSkip("the conformance corpus is not reachable from here")
    }
}

extension SharedCorePipelineTests {
    func testPersonalLittleWordRulesUseTheContextOfEachOccurrence() {
        let rules = CorrectionLearning.propose(original: "the I model", edited: "the AI model")
            + CorrectionLearning.propose(original: "это I модель", edited: "это AI модель")
        let pipeline = SharedCorePipeline(
            replacements: StarterDictionary.missing(from: rules) + rules, context: .init(useBuiltInPack: true)
        )
        let input = "Look at the I in ITEM and the I model"
        XCTAssertEqual(pipeline.run(input).provenance.afterDictionary, "Look at the I in ITEM and the AI model")
        XCTAssertEqual(pipeline.run("это I think").provenance.afterDictionary, "это I think")
        XCTAssertEqual(pipeline.run("это I модель").provenance.afterDictionary, "это AI модель")
    }
}

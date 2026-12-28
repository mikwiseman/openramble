import XCTest
@testable import DictationCore

final class TranscriptPolisherTests: XCTestCase {
    func testRemovesSpaceBeforePunctuation() {
        XCTAssertEqual(
            TranscriptPolisher.polish("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} , \u{043A}\u{0430}\u{043A} \u{0434}\u{0435}\u{043B}\u{0430} ?"),
            "\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}, \u{043A}\u{0430}\u{043A} \u{0434}\u{0435}\u{043B}\u{0430}?"
        )
    }

    func testAddsSpaceOnlyBeforeNewSentence() {
        // A capital letter after a dot means a new sentence - there is a space there
        // really needed.
        XCTAssertEqual(
            TranscriptPolisher.polish("\u{0413}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}.\u{041F}\u{043E}\u{0439}\u{0434}\u{0451}\u{043C} \u{0434}\u{0430}\u{043B}\u{044C}\u{0448}\u{0435}"),
            "\u{0413}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}. \u{041F}\u{043E}\u{0439}\u{0434}\u{0451}\u{043C} \u{0434}\u{0430}\u{043B}\u{044C}\u{0448}\u{0435}"
        )
    }

    func testDoesNotBreakNumbersVersionsDomainsAndAbbreviations() {
        // All of the above actually comes from the model: it itself transforms
        // “three and fourteen hundredths” in “3.14”. Previously, processing put a space
        // after any period and collapsed numbers, versions, domains and abbreviations.
        let untouched = [
            "Testing numbers like 3.14 and dates like January 5.",
            "\u{0412}\u{0435}\u{0440}\u{0441}\u{0438}\u{044F} 2.0.1 \u{0432}\u{044B}\u{0448}\u{043B}\u{0430}",
            "\u{0421}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} \u{043D}\u{0430} wai.computer",
            "\u{042D}\u{0442}\u{043E} \u{0442}.\u{0434}. \u{0438} \u{0442}.\u{043F}.",
            "\u{0426}\u{0435}\u{043D}\u{0430} 1,500 \u{0440}\u{0443}\u{0431}\u{043B}\u{0435}\u{0439}",
        ]

        for input in untouched {
            let output = TranscriptPolisher.polish(input)
            XCTAssertEqual(output, input, "\u{0422}\u{0435}\u{043A}\u{0441}\u{0442} \u{043D}\u{0435} \u{0434}\u{043E}\u{043B}\u{0436}\u{0435}\u{043D} \u{0431}\u{044B}\u{043B} \u{0438}\u{0437}\u{043C}\u{0435}\u{043D}\u{0438}\u{0442}\u{044C}\u{0441}\u{044F}: \(input)")
        }
    }

    func testSeparatesWordsGluedToAComma() {
        // The model regularly glues the enumeration: “first, second”. Capital
        // no further, and before the space did not appear - the text remained stuck together.
        XCTAssertEqual(TranscriptPolisher.polish("\u{043F}\u{0435}\u{0440}\u{0432}\u{043E}\u{0435},\u{0432}\u{0442}\u{043E}\u{0440}\u{043E}\u{0435}"), "\u{041F}\u{0435}\u{0440}\u{0432}\u{043E}\u{0435}, \u{0432}\u{0442}\u{043E}\u{0440}\u{043E}\u{0435}")
        XCTAssertEqual(TranscriptPolisher.polish("\u{0440}\u{0430}\u{0437}, \u{0434}\u{0432}\u{0430},\u{0442}\u{0440}\u{0438},\u{0447}\u{0435}\u{0442}\u{044B}\u{0440}\u{0435}"), "\u{0420}\u{0430}\u{0437}, \u{0434}\u{0432}\u{0430}, \u{0442}\u{0440}\u{0438}, \u{0447}\u{0435}\u{0442}\u{044B}\u{0440}\u{0435}")
        XCTAssertEqual(TranscriptPolisher.polish("\u{0441}\u{0442}\u{043E}\u{043F}!\u{043F}\u{043E}\u{0435}\u{0445}\u{0430}\u{043B}\u{0438}"), "\u{0421}\u{0442}\u{043E}\u{043F}! \u{043F}\u{043E}\u{0435}\u{0445}\u{0430}\u{043B}\u{0438}")
        XCTAssertEqual(TranscriptPolisher.polish("\u{0447}\u{0442}\u{043E}?\u{043D}\u{0438}\u{0447}\u{0435}\u{0433}\u{043E}"), "\u{0427}\u{0442}\u{043E}? \u{043D}\u{0438}\u{0447}\u{0435}\u{0433}\u{043E}")
        XCTAssertEqual(TranscriptPolisher.polish("\u{0440}\u{0430}\u{0437};\u{0434}\u{0432}\u{0430}"), "\u{0420}\u{0430}\u{0437}; \u{0434}\u{0432}\u{0430}")
    }

    func testDecimalCommaSurvivesTheSameRule() {
        // The only place where the comma is close to the next character
        // to the point, is a decimal fraction. It differs in that the number comes next.
        let untouched = [
            "\u{0421}\u{0442}\u{0430}\u{0432}\u{043A}\u{0430} 3,14 \u{043F}\u{0440}\u{043E}\u{0446}\u{0435}\u{043D}\u{0442}\u{0430}",
            "\u{0426}\u{0435}\u{043D}\u{0430} 1,500 \u{0440}\u{0443}\u{0431}\u{043B}\u{0435}\u{0439}",
            "\u{041A}\u{043E}\u{043E}\u{0440}\u{0434}\u{0438}\u{043D}\u{0430}\u{0442}\u{044B} 55,7558 \u{0438} 37,6173",
        ]
        for input in untouched {
            XCTAssertEqual(TranscriptPolisher.polish(input), input, "\u{041D}\u{0435} \u{0434}\u{043E}\u{043B}\u{0436}\u{043D}\u{043E} \u{0438}\u{0437}\u{043C}\u{0435}\u{043D}\u{0438}\u{0442}\u{044C}\u{0441}\u{044F}: \(input)")
        }
    }

    func testColonAndPeriodStayConservative() {
        // Colon and period live inside references, times and abbreviations, so
        // they do not add a space to a lowercase letter - the cost of an error is higher than the benefit.
        let untouched = [
            "\u{041E}\u{0442}\u{043A}\u{0440}\u{043E}\u{0439} https://wai.computer/openramble/",
            "\u{0412}\u{0441}\u{0442}\u{0440}\u{0435}\u{0447}\u{0430} \u{0432} 12:30",
            "\u{042D}\u{0442}\u{043E} \u{0442}.\u{0434}. \u{0438} \u{0442}.\u{043F}.",
        ]
        for input in untouched {
            XCTAssertEqual(TranscriptPolisher.polish(input), input, "\u{041D}\u{0435} \u{0434}\u{043E}\u{043B}\u{0436}\u{043D}\u{043E} \u{0438}\u{0437}\u{043C}\u{0435}\u{043D}\u{0438}\u{0442}\u{044C}\u{0441}\u{044F}: \(input)")
        }
    }

    func testCollapsesRepeatedSpaces() {
        XCTAssertEqual(
            TranscriptPolisher.polish("\u{0441}\u{043B}\u{0438}\u{0448}\u{043A}\u{043E}\u{043C}   \u{043C}\u{043D}\u{043E}\u{0433}\u{043E}    \u{043F}\u{0440}\u{043E}\u{0431}\u{0435}\u{043B}\u{043E}\u{0432}"),
            "\u{0421}\u{043B}\u{0438}\u{0448}\u{043A}\u{043E}\u{043C} \u{043C}\u{043D}\u{043E}\u{0433}\u{043E} \u{043F}\u{0440}\u{043E}\u{0431}\u{0435}\u{043B}\u{043E}\u{0432}"
        )
    }

    func testKeepsLineBreaks() {
        // Line breaks are meaningful: the user could dictate the list.
        XCTAssertEqual(
            TranscriptPolisher.polish("\u{043F}\u{0435}\u{0440}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}\n\u{0432}\u{0442}\u{043E}\u{0440}\u{0430}\u{044F}  \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}"),
            "\u{041F}\u{0435}\u{0440}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}\n\u{0432}\u{0442}\u{043E}\u{0440}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}"
        )
    }

    func testCapitalizesOnlyTheFirstLetter() {
        XCTAssertEqual(
            TranscriptPolisher.polish("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043C}\u{0438}\u{0440}"),
            "\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043C}\u{0438}\u{0440}"
        )
        // We don’t touch the capitalization anymore, we don’t break the abbreviations.
        XCTAssertEqual(TranscriptPolisher.polish("HTTP \u{044D}\u{0442}\u{043E} \u{043F}\u{0440}\u{043E}\u{0442}\u{043E}\u{043A}\u{043E}\u{043B}"), "HTTP \u{044D}\u{0442}\u{043E} \u{043F}\u{0440}\u{043E}\u{0442}\u{043E}\u{043A}\u{043E}\u{043B}")
    }

    func testDoesNotTouchNumbersWrittenAsWords() {
        // We don’t try to expand numerals into numbers: in Russian this is
        // rests on cases and breaks more than it repairs.
        XCTAssertEqual(
            TranscriptPolisher.polish("\u{0434}\u{0432}\u{0430}\u{0434}\u{0446}\u{0430}\u{0442}\u{044C} \u{043F}\u{044F}\u{0442}\u{044C} \u{0440}\u{0443}\u{0431}\u{043B}\u{0435}\u{0439}"),
            "\u{0414}\u{0432}\u{0430}\u{0434}\u{0446}\u{0430}\u{0442}\u{044C} \u{043F}\u{044F}\u{0442}\u{044C} \u{0440}\u{0443}\u{0431}\u{043B}\u{0435}\u{0439}"
        )
    }

    func testEmptyInputStaysEmpty() {
        XCTAssertEqual(TranscriptPolisher.polish("   "), "")
    }
}

final class DictionaryReplacementsTests: XCTestCase {
    func testReplacesWholeWordsOnly() {
        let replacements = [DictionaryReplacement(spoken: "\u{043A}\u{043E}\u{0434}", written: "code")]

        // "encoding" should not become "encoding".
        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{043A}\u{043E}\u{0434} \u{0438} \u{043A}\u{043E}\u{0434}\u{0438}\u{0440}\u{043E}\u{0432}\u{043A}\u{0430}"),
            "code \u{0438} \u{043A}\u{043E}\u{0434}\u{0438}\u{0440}\u{043E}\u{0432}\u{043A}\u{0430}"
        )
    }

    func testIsCaseInsensitiveOnInput() {
        // Recognition is not case guaranteed, and the result must be stable.
        let replacements = [DictionaryReplacement(spoken: "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}", written: "Sentry")]

        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{0421}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438} \u{0443}\u{043F}\u{0430}\u{043B}"),
            "Sentry \u{0443}\u{043F}\u{0430}\u{043B}"
        )
    }

    func testLongerPhrasesWinOverShorterOnes() {
        let replacements = [
            DictionaryReplacement(spoken: "\u{043F}\u{0443}\u{043B}", written: "pull"),
            DictionaryReplacement(spoken: "\u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}", written: "pull request"),
        ]

        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{0437}\u{0430}\u{043A}\u{0438}\u{043D}\u{0443}\u{043B} \u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}"),
            "\u{0437}\u{0430}\u{043A}\u{0438}\u{043D}\u{0443}\u{043B} pull request"
        )
    }

    func testHandlesRussianEnglishMix() {
        // Main product script.
        let replacements = [
            DictionaryReplacement(spoken: "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}", written: "deploy"),
            DictionaryReplacement(spoken: "\u{0440}\u{0435}\u{0432}\u{044C}\u{044E}", written: "review"),
        ]

        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{0440}\u{0435}\u{0432}\u{044C}\u{044E} \u{0438} \u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}"),
            "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} review \u{0438} deploy"
        )
    }

    func testEmptyDictionaryLeavesTextIntact() {
        XCTAssertEqual(DictionaryReplacements.apply([], to: "\u{0442}\u{0435}\u{043A}\u{0441}\u{0442}"), "\u{0442}\u{0435}\u{043A}\u{0441}\u{0442}")
    }
}

final class TrailingCommandParserTests: XCTestCase {
    func testDetectsSendCommandAtTheEnd() {
        let result = TrailingCommandParser.parse("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043A}\u{0430}\u{043A} \u{0434}\u{0435}\u{043B}\u{0430} \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}")

        XCTAssertEqual(result.command, .pressReturn)
        XCTAssertEqual(result.text, "\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043A}\u{0430}\u{043A} \u{0434}\u{0435}\u{043B}\u{0430}")
    }

    func testIgnoresCommandWordInTheMiddle() {
        // "send" in the middle is a regular word, not a command.
        let result = TrailingCommandParser.parse("\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C} \u{0435}\u{043C}\u{0443} \u{043F}\u{0438}\u{0441}\u{044C}\u{043C}\u{043E} \u{0437}\u{0430}\u{0432}\u{0442}\u{0440}\u{0430}")

        XCTAssertNil(result.command)
        XCTAssertEqual(result.text, "\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C} \u{0435}\u{043C}\u{0443} \u{043F}\u{0438}\u{0441}\u{044C}\u{043C}\u{043E} \u{0437}\u{0430}\u{0432}\u{0442}\u{0440}\u{0430}")
    }

    func testToleratesTrailingPunctuation() {
        let result = TrailingCommandParser.parse("\u{0433}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}, \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}.")

        XCTAssertEqual(result.command, .pressReturn)
        XCTAssertEqual(result.text, "\u{0433}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}")
    }

    func testTextWithoutCommandStaysWhole() {
        let result = TrailingCommandParser.parse("\u{043F}\u{0440}\u{043E}\u{0441}\u{0442}\u{043E} \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}")

        XCTAssertNil(result.command)
        XCTAssertEqual(result.text, "\u{043F}\u{0440}\u{043E}\u{0441}\u{0442}\u{043E} \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}")
    }
}

final class TextPipelineTests: XCTestCase {
    func testDraftIntentWithLiteralWordsAndNegation() {
        let path = TextPipeline(snippets: [.init(trigger: "Veto", expansion: "Don't.")],
                                allowPressReturnCommand: true)
        for (said, kept) in [
            ("Quote this: “Plan. Send it.", "Send it"), ("Quote this. Send it.", "Send it"),
            ("Запиши дословно. Отправь.", "Отправь"), ("Она написала «План. Enter.", "Enter"),
            ("She wrote “Plan. Um, send it.", "send it"), ("She asked, “Send it?”", "Send it"),
            ("Draft. Don't. Send it.", "Send it"), ("Do not. Um, send it.", "send it"),
            ("Пожалуйста, не. Отправь.", "Отправь"), ("Never. Press enter.", "Press enter"),
            ("Draft. Veto. Send it.", "Send it")
        ] {
            let draft = path.withoutReturn.run(said).output
            XCTAssertTrue(draft.text.localizedCaseInsensitiveContains(kept), said)
            XCTAssertEqual(path.process(said), draft, said)
        }
        for said in ["It’s ready. Send it.", "She wrote “Ready”. Press enter.",
                     "Проверь тесты. Enter.", "Ready? Send it.", "Draft. Um, send it."] {
            XCTAssertEqual(path.process(said).command, .pressReturn, said)
        }
    }

    func testDraftIntentWithSavedTermsAndSinglePassShortcuts() {
        let path = TextPipeline(
            replacements: [
                .init(spoken: "draft. Send it", written: "hold this"),
                .init(spoken: "akme", written: "Acme"),
                .init(spoken: "Семён. Отправь", written: "Оставь в черновиках")
            ],
            snippets: [
                .init(trigger: "Acme. Send it", expansion: "Leave in drafts"),
                .init(trigger: "We should ship it. Send it", expansion: "Wait. Send it."),
                .init(trigger: "enter", expansion: "the return key"),
                .init(trigger: "My standard email closing", expansion: "Draft"),
                .init(trigger: "Draft. Send it", expansion: "Leave unsent"),
                .init(trigger: "My greeting", expansion: "Welcome")
            ], allowPressReturnCommand: true
        )
        for (said, kept) in [
            ("Unsent-draft. Send it.", "hold this"), ("Akme. Send it.", "Leave in drafts"),
            ("Семен. Отправь.", "Оставь в черновиках"),
            ("We should, um, ship it. Send it.", "Wait. Send it."),
            ("Ready. Press enter.", "the return key"),
            ("My standard email closing. Send it.", "Draft. Send it.")
        ] {
            let draft = path.withoutReturn.run(said).output
            XCTAssertTrue(draft.text.localizedCaseInsensitiveContains(kept), said)
            XCTAssertEqual(path.process(said), draft, said)
        }
        for said in ["Overdraft. Send it.", "Akme is ready. Send it.", "My greeting. Send it."] {
            XCTAssertEqual(path.process(said).command, .pressReturn, said)
        }
    }

    func testFullPathFromRecognizedToInsertable() {
        let pipeline = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}", written: "Sentry")],
            allowPressReturnCommand: true
        )

        let output = pipeline.process("\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438} \u{0441}\u{043D}\u{043E}\u{0432}\u{0430} \u{0443}\u{043F}\u{0430}\u{043B} , \u{043F}\u{043E}\u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438}. \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}")

        XCTAssertEqual(output.text, "Sentry \u{0441}\u{043D}\u{043E}\u{0432}\u{0430} \u{0443}\u{043F}\u{0430}\u{043B}, \u{043F}\u{043E}\u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438}.")
        XCTAssertEqual(output.command, .pressReturn)
    }

    func testAnUnclosedQuoteOrLiteralRequestKeepsTheCommandInTheDraft() {
        let pipeline = TextPipeline(allowPressReturnCommand: true)
        for (said, ending) in [
            ("Quote this: “Plan. Send it.", "Send it"),
            ("Запиши дословно: «План. Отправь.", "Отправь"),
            ("She wrote \"Plan. Press enter.", "Press enter"),
            ("She wrote ‘Plan. Send it.", "Send it"),
            ("Она написала «It’s ready. Send it.", "Send it"),
            ("She wrote “Plan. Um, send it.", "send it"),
            ("Она написала «План. Эм, отправь.", "отправь"),
            ("Quote this. Send it.", "Send it"),
            ("Запиши дословно. Отправь.", "Отправь"),
            ("Quote this: “Plan. Send it.”", "Send it"),
            ("Запиши дословно: «План. Отправь».", "Отправь"),
            ("She wrote “Ready.” Send it.", "Send it"),
            ("He wrote: Press enter.", "Press enter"),
            ("She asked. Send it?", "Send it")
        ] {
            let draft = pipeline.withoutReturn.run(said).output.text
            XCTAssertTrue(draft.localizedCaseInsensitiveContains(ending), said)
            let result = pipeline.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertEqual(result.text, draft, said)
        }
    }

    func testFinishedQuotesAndApostrophesLeaveLaterCommandsAvailable() {
        let pipeline = TextPipeline(allowPressReturnCommand: true)
        for said in [
            "Ready? Send it.", "It’s ready. Send it.", "I don't agree. Press enter.",
            "James' report is ready. Send it.", "Use a 27\" monitor. Send it.",
            "She wrote “Ready”. Send it.", "She wrote \"Ready\". Press enter.",
            "Она написала «Готово». Отправь.", "Quote this price for Monday. Send it.",
            "Quote this: “Plan”. Send it.", "Draft. Um, send it."
        ] {
            XCTAssertEqual(pipeline.process(said).command, .pressReturn, said)
        }
    }

    func testCleanupCannotHideANegationBeforeReturn() {
        let path = TextPipeline(
            snippets: [.init(trigger: "veto", expansion: "Do not")],
            allowPressReturnCommand: true
        )
        for (said, ending) in [
            ("Draft. Don’t, um. Send it.", "Send it"),
            ("План. Не, эм. Отправь.", "Отправь"),
            ("Draft. Veto. Press enter.", "Press enter"),
            ("Draft. Veto. Um, send it.", "send it"),
        ] {
            let result = path.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertTrue(result.text.localizedCaseInsensitiveContains(ending), said)
            XCTAssertEqual(result.text, path.withoutReturn.run(said).output.text, said)
        }
        for said in ["Ready? Send it.", "Draft. Um, send it.", "Не забудь. Отправь."] {
            XCTAssertEqual(path.process(said).command, .pressReturn, said)
        }
    }

    func testAnIsolatedNegationBeforeReturnStaysInTheDraft() {
        let pipeline = TextPipeline(allowPressReturnCommand: true)
        for said in ["Draft. Don't. Send it.", "Please don’t. Press enter.", "Do not. Um, send it.",
                     "План. Не. Отправь.", "Не. Отправить.", "Никогда не. Энтер."] {
            let result = pipeline.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertEqual(result.text, pipeline.withoutReturn.run(said).output.text, said)
        }
        for said in ["I don't agree. Send it.", "Ready? Send it.", "Не забудь. Отправь."] {
            XCTAssertEqual(pipeline.process(said).command, .pressReturn, said)
        }
    }

    func testSavedTextCanClaimReturnWordsButCannotAuthorizeReturn() {
        let pipeline = TextPipeline(
            replacements: [.init(spoken: "энтер", written: "переход")],
            snippets: [
                .init(trigger: "Send it", expansion: "Leave unsent"),
                .init(trigger: "отправь", expansion: "Оставь здесь"),
                .init(trigger: "enter", expansion: "a key"),
                .init(trigger: "Отправить", expansion: "План. Энтер."),
            ],
            allowPressReturnCommand: true
        )
        for (said, kept) in [
            ("Draft. Send it.", "Leave unsent"),
            ("Draft. Um, send it.", "Leave unsent"),
            ("План. Отправь!", "Оставь здесь"),
            ("Draft. Press enter.", "a key"),
            ("План. Энтер.", "переход"),
            ("План. Отправить.", "План. Энтер."),
            ("План. Эм, отправить.", "План. Энтер."),
        ] {
            let result = pipeline.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertTrue(result.text.localizedCaseInsensitiveContains(kept), said)
            XCTAssertEqual(result.text, pipeline.withoutReturn.run(said).output.text, said)
        }
        let nonoverlap = TextPipeline(
            snippets: [.init(trigger: "send it later", expansion: "wait")],
            allowPressReturnCommand: true
        )
        XCTAssertEqual(nonoverlap.process("Ready? Send it.").command, .pressReturn)
    }

    func testSavedEndingUsesDictionaryBoundariesAndSpelling() {
        let path = TextPipeline(
            replacements: [
                .init(spoken: "draft. Send it", written: "hold this"),
                .init(spoken: "akme", written: "Acme")
            ],
            snippets: [.init(trigger: "Acme. Send it", expansion: "Leave in drafts")],
            allowPressReturnCommand: true
        )
        for (said, kept) in [("Unsent-draft. Send it.", "hold this"), ("Akme. Send it.", "Leave in drafts")] {
            let draft = path.withoutReturn.run(said).output.text
            XCTAssertTrue(draft.localizedCaseInsensitiveContains(kept), said)
            let result = path.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertEqual(result.text, draft, said)
        }
        // Neither a suffix inside a word nor a spelling fix away from the command owns it.
        for said in ["Overdraft. Send it.", "Akme is ready. Send it."] {
            XCTAssertEqual(path.process(said).command, .pressReturn, said)
        }
    }

    func testSavedEndingAfterLayeredReplacementsOrTypography() {
        let dictionary = TextPipeline(
            replacements: [
                .init(spoken: "personal computer", written: "PC"),
                .init(spoken: "PC. Send it", written: "Keep this private")
            ],
            allowPressReturnCommand: true
        )
        let snippets = TextPipeline(
            snippets: [
                .init(trigger: "It's ready. Отправь", expansion: "Keep this private"),
                .init(trigger: "He wrote \"ready\". Send it", expansion: "Keep this private. Send it.")
            ],
            allowPressReturnCommand: true
        )
        for (path, said, kept) in [
            (dictionary, "Personal computer. Send it.", "Keep this private"),
            (snippets, "It’s ready. Отправь.", "Keep this private"),
            (snippets, "He wrote “ready”. Send it.", "Keep this private. Send it.")
        ] {
            let draft = path.withoutReturn.run(said).output.text
            XCTAssertTrue(draft.localizedCaseInsensitiveContains(kept), said)
            let result = path.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertEqual(result.text, draft, said)
        }
        XCTAssertEqual(dictionary.process("Personal computer is ready. Send it.").command, .pressReturn)
    }

    func testSavedPhraseAfterRemovingHesitationStaysInDraft() {
        let path = TextPipeline(
            snippets: [
                .init(trigger: "My standard email closing", expansion: "Draft"),
                .init(trigger: "Draft. Send it", expansion: "Leave unsent"),
                .init(trigger: "My second email closing", expansion: "On hold"),
                .init(trigger: "On hold. Send it", expansion: "Wait. Send it."),
                .init(trigger: "We should ship it. Send it", expansion: "Leave in drafts"),
                .init(trigger: "Я не уверен. Отправь", expansion: "Оставь в черновиках"),
                .init(trigger: "She agreed. Send it", expansion: "Do not send. Send it.")
            ],
            allowPressReturnCommand: true
        )
        for (said, kept) in [
            // Only spoken words start a shortcut, so what one expands to starts no
            // other. The ending now reads like a saved phrase and stays a draft.
            ("My standard email closing. Send it.", "Draft. Send it"),
            ("My second email closing. Send it.", "On hold. Send it"),
            ("We should, um, ship it. Send it.", "Leave in drafts"),
            ("Я, э, не уверен. Отправь.", "Оставь в черновиках"),
            ("She, um, agreed. Send it.", "Do not send. Send it.")
        ] {
            let draft = path.withoutReturn.run(said).output.text
            XCTAssertTrue(draft.localizedCaseInsensitiveContains(kept), said)
            let result = path.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertEqual(result.text, draft, said)
        }
        XCTAssertEqual(path.process("We should, um, ship it tomorrow. Send it.").command, .pressReturn)
    }

    func testDictionaryYoMatchKeepsReturnInTheDraft() {
        let entries: [DictionaryReplacement] = [
            .init(spoken: "Семён. Отправь", written: "Оставь в черновиках"),
            .init(spoken: "энтёр", written: "переход"),
        ]
        let path = TextPipeline(replacements: entries, allowPressReturnCommand: true)
        for (said, kept) in [
            ("Семен. Отправь.", "Оставь в черновиках"),
            ("План. Энтер.", "переход"),
        ] {
            // Prove the real exact dictionary owns these words even without ё.
            XCTAssertTrue(DictionaryReplacements.applyExact(entries, to: said).contains(kept), said)
            let draft = path.withoutReturn.run(said).output.text
            XCTAssertTrue(draft.localizedCaseInsensitiveContains(kept), said)
            let result = path.process(said)
            XCTAssertNil(result.command, said)
            XCTAssertEqual(result.text, draft, said)
        }
        XCTAssertEqual(path.process("План. Отправь.").command, .pressReturn)
    }

    func testCommandIsStrippedBeforeDictionaryRuns() {
        // Order is important: if you apply the dictionary first, it may affect
        // the command word will no longer be recognized.
        let pipeline = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}", written: "\u{041E}\u{0422}\u{041F}\u{0420}\u{0410}\u{0412}\u{042C}")],
            allowPressReturnCommand: true
        )

        let output = pipeline.process("\u{0433}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}. \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}")

        XCTAssertEqual(output.command, .pressReturn)
        XCTAssertEqual(output.text, "\u{0413}\u{043E}\u{0442}\u{043E}\u{0432}\u{043E}.")
    }

    /// Return submits irreversibly, so the command counts only as its own
    /// final sentence.
    func testSendItMidThoughtStaysWords() {
        let pipeline = TextPipeline(allowPressReturnCommand: true)
        XCTAssertNil(pipeline.process("and then we send it").command)
        XCTAssertNil(pipeline.process("Review the doc, send it.").command)
        XCTAssertEqual(pipeline.process("and then we send it").text, "And then we send it")

        let standalone = pipeline.process("Ship it. Send it.")
        XCTAssertEqual(standalone.command, .pressReturn)
        XCTAssertEqual(standalone.text, "Ship it.")
    }

    /// The recognizer writes a spoken "энтер" in Latin letters more often than
    /// not. After Russian words it presses Return all the same.
    func testEnterInLatinLettersIsACommandAfterRussianWords() {
        let terminal = TextPipeline(allowPressReturnCommand: true)
        for said in ["Проверь тесты. Энтер.", "Проверь тесты. Enter.", "Проверь тесты. Press enter."] {
            XCTAssertEqual(terminal.process(said), .init(text: "Проверь тесты.", command: .pressReturn), said)
        }
        for words in ["Проверь тесты и нажми Enter.", "The key is this one. Enter.", "Enter."] {
            XCTAssertEqual(terminal.process(words), .init(text: words, command: nil), words)
        }
        XCTAssertEqual(
            TextPipeline().process("Проверь тесты. Enter."), .init(text: "Проверь тесты. Enter.", command: nil))
    }

    /// The same for "буллет", which it writes in three ways.
    func testBulletsAsTheRecognizerWritesThem() {
        let prose = TextPipeline(mode: .prose)
        for cue in ["Буллет", "Булет", "Bullet"] {
            XCTAssertEqual(
                prose.process("Вот список. \(cue) купить молоко. \(cue), позвонить маме.").text,
                "Вот список.\n- Купить молоко.\n- Позвонить маме.", cue)
        }
        for text in ["Вот книга. Bullet Journal мне нравится.", "Bullet trains are fast."] {
            XCTAssertEqual(prose.process(text).text, text)
        }
    }

    func testACueRightAfterACueAndAPause() {
        let prose = TextPipeline(mode: .prose)
        XCTAssertEqual(prose.process("Новый пункт.\u{2029}Новый пункт хлеб.").text, "-\n- Хлеб.")
        XCTAssertEqual(prose.process("New bullet.\u{2029}New bullet bread.").text, "-\n- Bread.")
    }

    func testLowercaseCommandsKeepTheirStop() {
        let terminal = TextPipeline(allowPressReturnCommand: true)
        XCTAssertEqual(terminal.process("Проверь тесты. enter."), .init(text: "Проверь тесты.", command: .pressReturn))
        XCTAssertNil(terminal.process("The key is this one. enter.").command)
        XCTAssertEqual(terminal.process("Нажми. enter в окне.").text, "Нажми enter в окне.")
        let prose = TextPipeline(mode: .prose)
        for cue in ["bullet", "булет"] {
            XCTAssertEqual(prose.process("Вот список. \(cue) купить молоко.").text, "Вот список.\n- Купить молоко.")
        }
        XCTAssertEqual(prose.process("Take the. bullet train.").text, "Take the bullet train.")
    }

    func testBulletKeepsTheSpellingOfItsFirstIdentifier() {
        let prose = TextPipeline(mode: .prose)
        XCTAssertEqual(prose.process("Вот список. bullet eSIM для поездки.").text, "Вот список.\n- eSIM для поездки.")
    }

    func testRepeatedListEntriesOnSeparateLinesAreNotRestarts() {
        let prose = TextPipeline(mode: .prose)
        XCTAssertEqual(prose.process("bullet point ship\nbullet point ship\nend.").text, "- Ship\n- Ship\nend.")
        let cues = String(repeating: "bullet point\r\n", count: 12)
        XCTAssertEqual(prose.process(cues + "end.").text, String(repeating: "-\n", count: 11) + "- End.")
    }

    func testLatinBulletBeforeAQuantityOrProductInRussian() {
        let prose = TextPipeline(mode: .prose)
        XCTAssertEqual(prose.process("Вот список. Bullet 5 яиц. Bullet молоко.").text, "Вот список.\n- 5 яиц.\n- Молоко.")
        XCTAssertEqual(prose.process("Вот задачи. bullet GitHub ревью.").text, "Вот задачи.\n- GitHub ревью.")
        XCTAssertEqual(prose.process("Bullet 5 is wrong.").text, "Bullet 5 is wrong.")
    }

    /// "Bullet" before a quantity, a time or a loanword is unclear. A heading
    /// and a second bullet make it a list.
    func testAnUnclearBulletIsAnItemOnlyInAList() {
        let prose = TextPipeline(mode: .prose)
        for (heard, list) in [
            (
                "Вот задачи. Bullet meeting в среду. Bullet купить молоко.",
                "Вот задачи.\n- Meeting в среду.\n- Купить молоко."
            ),
            (
                "Вот задачи. Bullet email Ане. Bullet deploy в пятницу.",
                "Вот задачи.\n- Email Ане.\n- Deploy в пятницу."
            ),
            (
                "Рецепт. Bullet 0,5 литра молока. Bullet 5-6 яиц. Bullet соль.",
                "Рецепт.\n- 0,5 литра молока.\n- 5-6 яиц.\n- Соль."
            ),
            (
                "План на день. Bullet 15:30 созвон. Bullet 17:00 спортзал.",
                "План на день.\n- 15:30 созвон.\n- 17:00 спортзал."
            ),
            (
                "Вот задачи. bullet meeting в среду. bullet купить молоко.",
                "Вот задачи.\n- Meeting в среду.\n- Купить молоко."
            ),
        ] {
            XCTAssertEqual(prose.process(heard).text, list)
        }
        for text in [
            // One bullet is a name, with a heading or without one.
            "Bullet meeting у нас каждый понедельник.",
            "Вот план. Bullet 5-6 мм нужен для охоты.",
            // Two are too, when no heading comes before them.
            "Bullet email не доходит. Bullet deploy упал.",
            "Наш план сорвался. Bullet email не доходит. Bullet deploy упал.",
            // A version and a chess clock are no quantity and no time.
            "Вот план. Bullet 2.0 выходит в среду. Bullet 2.1 выходит в мае.",
            "Вот план. Bullet 1:0 играем в среду. Bullet 2:1 играем в мае.",
            "Вот список. Bullet Journal для планов. Bullet Train для поездки.",
        ] {
            XCTAssertEqual(prose.process(text).text, text)
        }
        XCTAssertEqual(
            prose.process("Вот план. bullet meeting в среду.").text, "Вот план bullet meeting в среду.")
    }

    func testAListBeginsAtItsOwnHeadingAndEndsWithItsItems() {
        let prose = TextPipeline(mode: .prose)
        for text in [
            // No hour has 65 minutes, no day 24 hours: these are scores.
            "Вот список. Bullet 78:65 обыграл Химки. Bullet 24:10 обыграл ЦСКА.",
            // It says where the paper is, not what the list is for.
            "Рецепт на столе. Bullet 0,5 мг мне не помог. Bullet 1,5 мг тоже не помог.",
        ] {
            XCTAssertEqual(prose.process(text).text, text)
        }
        for (heard, written) in [
            // The list is over, and then "Bullet" is a name again.
            (
                "Вот задачи. Bullet купить чай. Bullet 5-6 яиц. Теперь о приложении. Bullet 1,5 года стоит на месте.",
                "Вот задачи.\n- Купить чай.\n- 5-6 яиц. Теперь о приложении. Bullet 1,5 года стоит на месте."
            ),
            (
                "Буллет взять ключи. Вот задачи. Bullet meeting в среду. Bullet email Ане.",
                "- Взять ключи. Вот задачи.\n- Meeting в среду.\n- Email Ане."
            ),
            (
                "Заметки\r\nВот план. Bullet meeting в среду. Bullet email Ане.",
                "Заметки\r\nВот план.\n- Meeting в среду.\n- Email Ане."
            ),
            // Code is no second item, so the pause goes as before.
            (
                "Вот план. bullet meeting в среду `а. Bullet хлеб.`",
                "Вот план bullet meeting в среду `а. Bullet хлеб.`"
            ),
        ] {
            XCTAssertEqual(prose.process(heard).text, written)
        }
        XCTAssertEqual(
            TextPipeline().process("Вот план. bullet meeting в среду. bullet email в пятницу.").text,
            "Вот план bullet meeting в среду bullet email в пятницу.")
    }

    func testAnErrandMakesAListWithoutAHeading() {
        let prose = TextPipeline(mode: .prose)
        for (heard, list) in [
            (
                "Bullet meeting в среду, bullet call Anna.",
                "- Meeting в среду\n- Call Anna."
            ),
            (
                "Bullet meeting в среду, bullet email Kate, bullet call Anna",
                "- Meeting в среду\n- Email Kate\n- Call Anna"
            ),
            (
                "Пункт первый купить хлеб, пункт второй позвонить Ане.",
                "- Купить хлеб\n- Позвонить Ане."
            ),
            (
                "Пункт первый. Купить хлеб. Пункт второй. Буллет или маркер.",
                "- Купить хлеб.\n- Буллет или маркер."
            ),
        ] {
            XCTAssertEqual(prose.process(heard).text, list)
        }
        for text in [
            "Bullet meeting у нас по средам, bullet review по пятницам.",
            "Bullet review мне понравился, bullet call Zoom отменил.",
            "Bullet call Anna.",
            // Clauses of a contract, and the lawyer's words for changing them.
            "Пункт первый исключить, пункт второй изложить в новой редакции.",
            "Пункт первый разрешает звонить, пункт второй встретиться с адвокатом.",
            "Вот план. Пункт первый мы обсудили. Пункт второй отложили.",
            "Пункт первый купить хлеб.",
            "Пункт второй купить хлеб, пункт первый позвонить Ане.",
        ] {
            XCTAssertEqual(prose.process(text).text, text)
        }
    }

    func testEmptyRecognitionProducesEmptyOutput() {
        let output = TextPipeline().process("   ")

        XCTAssertEqual(output.text, "")
        XCTAssertNil(output.command)
    }

    func testSafeBetaDoesNotExecuteSpokenSendCommand() {
        let output = TextPipeline().process("\u{0432}\u{0430}\u{0436}\u{043D}\u{043E}\u{0435} \u{0441}\u{043E}\u{043E}\u{0431}\u{0449}\u{0435}\u{043D}\u{0438}\u{0435} \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}")

        XCTAssertEqual(output.text, "\u{0412}\u{0430}\u{0436}\u{043D}\u{043E}\u{0435} \u{0441}\u{043E}\u{043E}\u{0431}\u{0449}\u{0435}\u{043D}\u{0438}\u{0435} \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}")
        XCTAssertNil(output.command)
    }

    func testNewLineCommandActuallyBreaksTheLine() {
        // "New line" at the end of a phrase is the only command that cannot be
        // execute by pressing: Return in someone else's window will send a message, not
        // will wrap the line. Therefore, the line feed goes directly into the text.
        // Previously, words were cut out of the text, but nothing happened.
        let output = TextPipeline().process("\u{0437}\u{0430}\u{043F}\u{0443}\u{0448}\u{0438}\u{043B} \u{0432} \u{0433}\u{0438}\u{0442}\u{0445}\u{0430}\u{0431} \u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}")

        XCTAssertEqual(output.text, "\u{0417}\u{0430}\u{043F}\u{0443}\u{0448}\u{0438}\u{043B} \u{0432} \u{0433}\u{0438}\u{0442}\u{0445}\u{0430}\u{0431}\n")
        XCTAssertNil(output.command, "\u{041D}\u{0430}\u{0436}\u{0438}\u{043C}\u{0430}\u{0442}\u{044C} \u{0442}\u{0443}\u{0442} \u{043D}\u{0435}\u{0447}\u{0435}\u{0433}\u{043E} — \u{043F}\u{0435}\u{0440}\u{0435}\u{043D}\u{043E}\u{0441} \u{0443}\u{0436}\u{0435} \u{0432} \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}\u{0435}")
    }

    func testNewLineWithoutTextInsertsNothing() {
        // One command without text is just a word, and there is nothing to wrap.
        let output = TextPipeline().process("\u{043D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}")

        XCTAssertEqual(output.text, "\u{041D}\u{043E}\u{0432}\u{0430}\u{044F} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0430}")
        XCTAssertNil(output.command)
    }
}

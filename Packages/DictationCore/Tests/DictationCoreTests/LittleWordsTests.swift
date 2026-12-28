import XCTest
@testable import DictationCore

/// Two-tier fine line: Tier A (little words) vs Tier B (all other words),
/// both when applying existing dictionaries and when learning from edits.
final class LittleWordsTests: XCTestCase {
    // MARK: - Tier A classification & sorted lists

    func testSortedListsAreStrictlyOrderedAndUnique() {
        XCTAssertEqual(LittleWords.english, Array(Set(LittleWords.english)).sorted())
        XCTAssertEqual(LittleWords.russian, Array(Set(LittleWords.russian)).sorted())
        XCTAssertGreaterThanOrEqual(LittleWords.english.count, 140)
        XCTAssertGreaterThanOrEqual(LittleWords.russian.count, 140)
    }

    func testTierACoversShortWordsAndFunctionWordsOnly() {
        for word in ["I", "a", "an", "the", "to", "and", "of", "in", "it", "us", "so", "x",
                     "и", "я", "а", "в", "не", "на", "по", "то", "это", "как", "чтобы", "ещё", "всё"] {
            XCTAssertTrue(LittleWords.isLittle(word), "expected Tier A: \(word)")
        }
        for word in ["код", "цена", "cat", "cloud", "sentry", "комет", "короче", "harbor",
                     "an I", "the the", "cloud code", "c++", ":)", "*", "т.д.", ".net"] {
            XCTAssertFalse(LittleWords.isLittle(word), "expected Tier B / multi-word: \(word)")
        }
    }

    // MARK: - Tier A applying: protect ordinary speech, repair grammar-excluded slots

    func testSingleWordIRuleNeverSpoilsOrdinaryEnglish() {
        let rules = [DictionaryReplacement(spoken: "I", written: "AI")]
        for untouched in [
            "I think this works.",
            "I believe you are right.",
            "I'm ready and I've checked what I'll need so I'd go.",
            "My friend and I went home.",
            "So I decided to wait.",
            "The book I read was great.",
            "I know that I should test it.",
            "After this I left.",
            "I told her I was coming.",
            "Well, the I think it failed.",
            "I I think so.",
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: untouched), untouched, untouched)
        }
    }

    func testSingleWordIRuleRepairsWhereGrammarExcludesPronoun() {
        let rules = [DictionaryReplacement(spoken: "I", written: "AI")]
        for (input, expected) in [
            ("We built an I model.", "We built an AI model."),
            ("Join the I startup.", "Join the AI startup."),
            ("Ask our I assistant.", "Ask our AI assistant."),
            ("Update my I workflow.", "Update my AI workflow."),
            ("We shipped an I.", "We shipped an AI."),
            ("Мы обсудили про I модели сегодня.", "Мы обсудили про AI модели сегодня."),
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: input), expected, input)
        }
    }

    func testOtherTierARulesProtectOrdinarySpeechAndRepairGrammarExcludedSlots() {
        let rules = [
            DictionaryReplacement(spoken: "it", written: "IT"),
            DictionaryReplacement(spoken: "us", written: "US"),
            DictionaryReplacement(spoken: "по", written: "ПО"),
            DictionaryReplacement(spoken: "и", written: "ИИ"),
            DictionaryReplacement(spoken: "я", written: "Яндекс"),
            DictionaryReplacement(spoken: "это", written: "ETH"),
            DictionaryReplacement(spoken: "чтобы", written: "Chtoby"),
        ]
        for untouched in [
            "Fix it and send it to us.",
            "Tell us what it does.",
            "It's working for us.",
            "Я думаю и это работает по плану.",
            "Это наше по праву, чтобы всё было ясно.",
            "Сделаем это по-моему и т.д.",
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: untouched), untouched, untouched)
        }
        XCTAssertEqual(
            DictionaryReplacements.apply(rules, to: "Ask the it team about the us market."),
            "Ask the IT team about the US market."
        )
        XCTAssertEqual(
            DictionaryReplacements.apply(rules, to: "Обновление нашего по прошло хорошо."),
            "Обновление нашего ПО прошло хорошо."
        )
        XCTAssertEqual(
            DictionaryReplacements.apply(rules, to: "Установили новое по."),
            "Установили новое ПО."
        )
    }

    func testTierARuleDoesNotBypassThroughPhoneticMatching() {
        let rules = [DictionaryReplacement(spoken: "чтобы", written: "Chtoby")]
        XCTAssertEqual(
            DictionaryReplacements.apply(rules, to: "Сделай штобы работало."),
            "Сделай штобы работало."
        )
    }

    // MARK: - Tier B applying: existing rules work exactly as before

    func testTierBExistingRulesWorkWithoutContext() {
        let rules = [
            DictionaryReplacement(spoken: "код", written: "code"),
            DictionaryReplacement(spoken: "цена", written: "$100"),
            DictionaryReplacement(spoken: "cat", written: "CAT-9"),
            DictionaryReplacement(spoken: "cloud", written: "Claude"),
            DictionaryReplacement(spoken: "sentry", written: "Sentry"),
            DictionaryReplacement(spoken: "комет", written: "commit", inflects: false),
        ]
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "код"), "code")
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "цена вопроса"), "$100 вопроса")
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "my cat"), "my CAT-9")
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "cloud"), "Claude")
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "sentry"), "Sentry")
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "сделай комет"), "сделай commit")
    }

    // MARK: - Learning from edits

    func testLearningTierAOnlyLearnsSensiblePairOrNothing() {
        // Standalone / ordinary pronoun contexts -> nothing learned.
        XCTAssertTrue(CorrectionLearning.propose(original: "I think so.", edited: "AI think so.").isEmpty)
        XCTAssertTrue(CorrectionLearning.propose(original: "And I agree.", edited: "And AI agree.").isEmpty)
        XCTAssertTrue(CorrectionLearning.propose(original: "I'm ready.", edited: "AI'm ready.").isEmpty)
        XCTAssertTrue(CorrectionLearning.propose(original: "Yes, I model.", edited: "Yes, AI model.").isEmpty)

        // Grammatical determiner slot -> learns the 2-word pair, never bare "I".
        let anPair = CorrectionLearning.propose(
            original: "We built an I model.",
            edited: "We built an AI model."
        )
        XCTAssertEqual(anPair.map(\.spoken), ["an I"])
        XCTAssertEqual(anPair.map(\.written), ["an AI"])

        let sentenceStart = CorrectionLearning.propose(
            original: "An I model is fast.",
            edited: "An AI model is fast."
        )
        XCTAssertEqual(sentenceStart.map(\.spoken), ["an I"])
        XCTAssertEqual(sentenceStart.map(\.written), ["an AI"])

        let thePair = CorrectionLearning.propose(
            original: "Join the I startup.",
            edited: "Join the AI startup."
        )
        XCTAssertEqual(thePair.map(\.spoken), ["the I"])
        XCTAssertEqual(thePair.map(\.written), ["the AI"])
    }

    func testLearningTierBOrdinaryWordPairsWithNeighbour() {
        let twoWord = CorrectionLearning.propose(
            original: "Open cloud code now.",
            edited: "Open Claude Code now."
        )
        XCTAssertEqual(twoWord.map(\.spoken), ["cloud code"])
        XCTAssertEqual(twoWord.map(\.written), ["Claude Code"])

        let rightNeighbour = CorrectionLearning.propose(
            original: "Open cloud docs now.",
            edited: "Open CloudKit docs now."
        )
        XCTAssertEqual(rightNeighbour.map(\.spoken), ["cloud docs"])
        XCTAssertEqual(rightNeighbour.map(\.written), ["CloudKit docs"])

        let russianNeighbour = CorrectionLearning.propose(
            original: "Открой код проекта.",
            edited: "Открой code проекта."
        )
        XCTAssertEqual(russianNeighbour.map(\.spoken), ["код проекта"])
        XCTAssertEqual(russianNeighbour.map(\.written), ["code проекта"])

        // Surrounded only by Tier A function words -> not learned blind.
        XCTAssertTrue(
            CorrectionLearning.propose(
                original: "The cloud is fast.",
                edited: "The CloudKit is fast."
            ).isEmpty
        )
    }

    func testLearningRejectsGluedEditsAndWrittenContainingSpoken() {
        // Space deleted between words -> glued word with inner capital.
        XCTAssertTrue(
            CorrectionLearning.propose(
                original: "Я хочу попрограммировать. Это круто.",
                edited: "Я хочу попрограммироватьЭто круто."
            ).isEmpty
        )
        // Next sentence typed onto end of previous word without space.
        XCTAssertTrue(
            CorrectionLearning.propose(
                original: "Я хочу попрограммировать",
                edited: "Я хочу попрограммироватьЭто"
            ).isEmpty
        )
        // Written side contains spoken side as whole word.
        XCTAssertTrue(
            CorrectionLearning.propose(
                original: "Open code now.",
                edited: "Open OpenAI Code now."
            ).isEmpty
        )
        XCTAssertTrue(
            CorrectionLearning.propose(
                original: "Train model fast.",
                edited: "Train AI model fast."
            ).isEmpty
        )
    }

    func testWordFixNeverTeachesTierAByDefault() {
        XCTAssertFalse(WordFix.teachesByDefault(heard: "I", written: "AI", heardIsOrdinary: false))
        XCTAssertFalse(WordFix.teachesByDefault(heard: "и", written: "ИИ", heardIsOrdinary: false))
        XCTAssertFalse(WordFix.teachesByDefault(heard: "the", written: "THE", heardIsOrdinary: false))
    }
}

extension LittleWordsTests {
    func testLearnedIStillNeedsItsNeighboursWhenApplied() {
        for (spoken, written, ordinary) in [
            ("это I модель", "это AI модель", "это I think"),
            ("the I model", "the AI model", "Look at the I in ITEM"),
            ("the it team", "the IT team", "Check the it works example")
        ] {
            let rules = CorrectionLearning.propose(original: spoken, edited: written)
            XCTAssertEqual(rules.count, 1)
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: spoken), written)
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: ordinary), ordinary)
        }
    }

    func testExistingPhrasesCheckEachChangedLittleWordAtItsActualPosition() {
        for (spoken, written, text) in [
            ("это I", "это AI", "это I think"),
            ("это I", "это AI Lab", "это I think"),
            ("the I", "the AI", "Look at the I in ITEM"),
            ("the I", "The AI", "Look at the I in ITEM"),
            ("the I", "the AI", "Keep the I’m example"),
            ("look at the I", "look at the AI", "look at the I in ITEM"),
            ("это I think", "это AI think", "это I think"),
            ("I think", "AI think", "Well, I think so."),
            ("новое по", "новое ПО", "новое по праву")
        ] {
            let rule = DictionaryReplacement(spoken: spoken, written: written, inflects: false)
            XCTAssertEqual(DictionaryReplacements.apply([rule], to: text), text)
        }
        let saved = DictionaryReplacement(spoken: "the I", written: "the AI")
        XCTAssertEqual(
            DictionaryReplacements.apply([saved], to: "Look at the I in ITEM and the I model"),
            "Look at the I in ITEM and the AI model"
        )
    }

    func testContextWordsThatDidNotChangeAreNotGuarded() {
        let rules = [
            DictionaryReplacement(spoken: "in the cloud", written: "in the CloudKit"),
            DictionaryReplacement(spoken: "open a", written: "OpenAI")
        ]
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "open a file in the cloud"), "OpenAI file in the CloudKit")
    }

    func testPersonalPhrasesWithTheMacStarterDictionaryAndTermPack() {
        let learned = CorrectionLearning.propose(original: "the I model", edited: "the AI model")
            + CorrectionLearning.propose(original: "это I модель", edited: "это AI модель")
        XCTAssertFalse(StarterDictionary.developer.contains(where: \.needsWordContext))
        XCTAssertEqual(learned.filter(\.needsWordContext).count, 2)
        let pipeline = TextPipeline(
            replacements: StarterDictionary.missing(from: learned) + learned, context: .init(useBuiltInPack: true)
        )
        let input = "Look at the I in ITEM and the I model"
        XCTAssertEqual(pipeline.run(input).provenance.afterDictionary, "Look at the I in ITEM and the AI model")
        XCTAssertEqual(pipeline.run("это I think").provenance.afterDictionary, "это I think")
        XCTAssertEqual(pipeline.run("это I модель").provenance.afterDictionary, "это AI модель")
    }

    func testJob5FourSpeechGroupsAreFixedWhileRepairsStayIntact() {
        let rules = [
            DictionaryReplacement(spoken: "I", written: "AI"),
            DictionaryReplacement(spoken: "it", written: "IT"),
            DictionaryReplacement(spoken: "us", written: "US"),
            DictionaryReplacement(spoken: "or", written: "OR"),
            DictionaryReplacement(spoken: "по", written: "ПО"),
            DictionaryReplacement(spoken: "the I", written: "the AI", inflects: false),
            DictionaryReplacement(spoken: "новое по", written: "новое ПО", inflects: false),
        ]

        // 1. Russian "по" after oblique/neuter modifier: governed stays "по", ungoverned becomes "ПО".
        for untouched in [
            "Мы перенесли встречу из-за нового по плану аудита.",
            "Для нашего по сути дела небольшого проекта это лишнее.",
            "После нового по форме отчёта попросили справку.",
            "Для нашего по характеру спокойного коллектива это редкость.",
            "Из-за нового по смыслу требования перечитали договор.",
            "Это наше по праву и новое по закону решение.",
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: untouched), untouched, untouched)
        }
        for (input, expected) in [
            ("установка нового по на сервер", "установка нового ПО на сервер"),
            ("обновление нашего по.", "обновление нашего ПО."),
            ("новое по работает", "новое ПО работает"),
            ("новое по не тормозит", "новое ПО не тормозит"),
            ("новое по уже установили", "новое ПО уже установили"),
            ("Обновление нашего по прошло спокойно.", "Обновление нашего ПО прошло спокойно."),
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: input), expected, input)
        }

        // 2. English "the us" / "the or" / "the it" + clause or keyword.
        for untouched in [
            "We need to drop the us versus them attitude.",
            "We debated the us or them framing in the draft.",
            "Nobody liked the us first slogan.",
            "Honestly, the or condition timed out the dashboard.",
            "Is that block the or gate on the diagram?",
            "Please don't give me the it depends answer again.",
            "Why does the it feels right argument keep returning?",
            "Tell the it happens crowd that data loss matters.",
            "Ignore the it just works slogan and check logs.",
            "Fix the it crashed again bug before release.",
            "He keeps repeating the I told you so line.",
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: untouched), untouched, untouched)
        }
        for (input, expected) in [
            ("Check the us market forecast today.", "Check the US market forecast today."),
            ("Ask the it team to reset access.", "Ask the IT team to reset access."),
            ("Check the it systems and the it guys.", "Check the IT systems and the IT guys."),
            ("The or nurse checked the or schedule.", "The OR nurse checked the OR schedule."),
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: input), expected, input)
        }

        // 3. Latin "I" after Russian numbered / formula nouns stays "I".
        for untouched in [
            "Вариант I нам явно не подходит, посмотри часть I договора.",
            "Этап I займёт неделю, а в разделе I всё описано.",
            "Класс I по надёжности и глава I учебника.",
            "В томе I мемуаров и для прибора типа I.",
            "В формуле закона Ома сила тока I равна U делить на R.",
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: untouched), untouched, untouched)
        }
        XCTAssertEqual(
            DictionaryReplacements.apply(rules, to: "Мы обсудили про I модели и это I модель."),
            "Мы обсудили про AI модели и это AI модель."
        )

        // 4. English "the I" + locative preposition or symbol noun stays "I".
        for untouched in [
            "Look at the I on the top row of the keyboard.",
            "Press the I key and the I button.",
            "Measure the I value, the I curve, and the I channel.",
            "The I beam and the I column need review.",
            "Notice the I under the microscope and the I after the dash.",
            "Compare the I and II columns in the balance sheet.",
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: untouched), untouched, untouched)
        }
        for (input, expected) in [
            ("We shipped an I for local voice.", "We shipped an AI for local voice."),
            ("She joined the I startup and built the I model.", "She joined the AI startup and built the AI model."),
            ("Ask the I to draft notes.", "Ask the AI to draft notes."),
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: input), expected, input)
        }
    }

    /// "a i." is AI, "my i. o. s." is no AI, and nobody but AI is an "I assistant".
    func testAnISpelledAsALetterIsNoAI() {
        let rules = [DictionaryReplacement(spoken: "I", written: "AI")]
        let process = { (text: String) in TextPipeline(replacements: rules).process(text).text }
        for (heard, written) in [
            ("We build a i. based tools with them.", "We build AI based tools with them."),
            ("This is about the chips and a i. Then we eat.", "This is about the chips and AI. Then we eat."),
            ("The text was written by i assistants again.", "The text was written by AI assistants again."),
            ("Ask the I assistant for the list.", "Ask the AI assistant for the list."),
        ] {
            XCTAssertEqual(process(heard), written)
        }
        XCTAssertEqual(process("Then open it in my i. s. version."), "Then open it in my i. s. version.")
        XCTAssertFalse(process("Look at your i. and the colors there.").contains("AI"))
        XCTAssertEqual(process("Am I assistant coach now?"), "Am I assistant coach now?")
    }

    /// An entry that deletes a hesitation deletes it, and only that.
    func testAnEntryThatDeletesAHesitationIsCarriedOut() {
        let rules = ["ну", "э", "ээ", "не"].map { DictionaryReplacement(spoken: $0, written: "") }
        for (heard, written) in [
            ("Выбери ну сегодня.", "Выбери сегодня."),
            ("Ну выбери сегодня.", "Выбери сегодня."),
            ("Это э важно.", "Это важно."),
            ("Это ээ ээ важно.", "Это важно."),
            ("Это ну ну ну важно.", "Это важно."),
            ("Ну, выбери сегодня.", "Выбери сегодня."),
            ("Это э важно, э, для всех.", "Это важно для всех."),
            ("Да ну его.", "Да ну его."),
            ("Ну и ну!", "Ну и ну!"),
            ("Он не пришёл.", "Он не пришёл."),
        ] {
            XCTAssertEqual(TextPipeline(replacements: rules).process(heard).text, written)
        }
        // Beside a mark the entry leaves the word to the cleaning, which takes its
        // comma along.
        for (heard, written) in [("Ээ, напиши завтра.", "Напиши завтра."), ("Это, ээ, важно.", "Это важно.")] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: heard), heard)
            XCTAssertEqual(TextPipeline(replacements: rules).process(heard).text, written)
        }
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "Это важно ээ"), "Это важно ")
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "Ну"), "Ну")
    }

    /// "ё" as one character and as "е" with its dots are the same word.
    func testBothSpellingsOfYoAreTheSameNeighbour() {
        let rules = [DictionaryReplacement(spoken: "I", written: "AI")]
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "Добавь ещё I модель."), "Добавь ещё AI модель.")
        XCTAssertEqual(DictionaryReplacements.apply(rules, to: "Добавь еще\u{0308} I модель."), "Добавь еще\u{0308} AI модель.")
    }

    /// A letter taken out of the word that holds it, or named as its letter.
    func testALetterNamedBesideItsWordStaysALetter() {
        let rules = [
            DictionaryReplacement(spoken: "I", written: "AI"),
            DictionaryReplacement(spoken: "the I model", written: "the AI model"),
        ]
        for untouched in [
            "Remove the I from IT before you print it.",
            "Please drop the I from ITEM and read it again.",
            "The I of API stands for interface.",
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: untouched), untouched)
        }
        for (heard, written) in [
            ("We tried the I from IBM last week.", "We tried the AI from IBM last week."),
            ("Remove the I from our website.", "Remove the AI from our website."),
            ("Compare the I from Intel with ours.", "Compare the AI from Intel with ours."),
            ("The I of tomorrow is small.", "The AI of tomorrow is small."),
            ("Show me the I model.", "Show me the AI model."),
        ] {
            XCTAssertEqual(DictionaryReplacements.apply(rules, to: heard), written)
        }
    }

    /// What the words around it forbid, the names of the technical talk may not
    /// write either.
    func testTheTermPassKeepsWhatTheWordsAroundItForbid() {
        let rules = [
            DictionaryReplacement(spoken: "the it", written: "the IT"),
            DictionaryReplacement(spoken: "the us", written: "the US"),
            DictionaryReplacement(spoken: "the or", written: "the OR"),
        ]
        let pipeline = TextPipeline(replacements: rules, context: DictationContext(useBuiltInPack: true))
        for untouched in [
            "Please skip the it depends answer.",
            "We should drop the us versus them talk.",
            "Check the or condition in the API server.",
        ] {
            XCTAssertEqual(pipeline.process(untouched).text, untouched)
        }
        XCTAssertEqual(pipeline.process("Ask the it team about the us market.").text, "Ask the IT team about the US market.")
    }
}

extension LittleWordsTests {
    func testADeletionDoesNotStrandPunctuation() {
        for (word, input, expected) in [
            ("uh", "Try uh uh again.", "Try   again."),
            ("uh", "Try, uh, again.", "Try, uh, again."),
            ("э", "Это э важно.", "Это  важно."),
            ("ну", "Ну, выбери сегодня.", "Ну, выбери сегодня."),
            ("ну", "Да ну его.", "Да ну его."),
            ("ну", "Ну и ну!", "Ну и ну!"),
            ("не", "Он не пришёл.", "Он не пришёл."),
        ] {
            let entry = DictionaryReplacement(spoken: word, written: "")
            XCTAssertEqual(DictionaryReplacements.apply([entry], to: input), expected)
        }
    }
}

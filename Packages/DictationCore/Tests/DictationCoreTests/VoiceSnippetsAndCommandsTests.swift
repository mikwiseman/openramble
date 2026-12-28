import XCTest
@testable import DictationCore

final class VoiceSnippetsAndCommandsTests: XCTestCase {
    func testShortcutsSurviveTheStarterDictionaryAndYo() {
        for (trigger, heard, expected) in [
            ("мой отчет", "Мой отчет.", "DONE"),
            ("еще раз", "Повтори еще раз завтра.", "Повтори DONE завтра."),
            ("зеленый шаблон", "Возьми зеленый шаблон сейчас.", "Возьми DONE сейчас."),
            ("мой деплой", "Проверь мой деплой.com сегодня.", "Проверь мой deploy.com сегодня."),
            ("пул реквест", "Отмени пул реквест. Забудь это. Send a pull request now.", "Send a pull request now."),
            ("мой гитхаб", "Вот мой гитхаб и `code`.", "Вот DONE и `code`."),
            ("кабинет сорок пять", "Нужен кабинет сорок пять.", "Нужен DONE."),
            ("mom’s address", "Send mom's address today.", "Send DONE today."),
            ("мой деплой", "Мой деплой.", "DONE"),
            ("дизайн ревью", "Вставь дизайн ревью сюда.", "Вставь DONE сюда."),
            ("чеклист релиза", "Вот чеклист релиза.", "Вот DONE."),
            ("мой гитхаб", "Вот мой гитхаб для тебя.", "Вот DONE для тебя."),
            ("ссылка на фигму", "Ссылка на фигму.", "DONE"),
            ("пул реквест", "Вставь пул реквест сюда.", "Вставь DONE сюда."),
            ("мой деплой", "Проверь мой деплоймент.", "Проверь мой deployment."),
            ("мой гитхаб", "Вот мой GitHub для тебя.", "Вот мой GitHub для тебя."),
            ("пул реквест", "Review my pull request today.", "Review my pull request today."),
        ] {
            let pipeline = TextPipeline(
                replacements: StarterDictionary.developer,
                snippets: [VoiceSnippet(trigger: trigger, expansion: "DONE")]
            )
            XCTAssertEqual(pipeline.process(heard).text, expected, heard)
        }
    }

    func testOnlySpokenTriggersExpand() {
        let pipeline = TextPipeline(snippets: [
            VoiceSnippet(trigger: "my signoff", expansion: "working from home today"),
            VoiceSnippet(trigger: "home", expansion: "ADDRESS"),
        ], mode: .prose)
        XCTAssertEqual(pipeline.process("Please add my signoff.").text, "Please add working from home today.")
    }

    func testOriginalRangesAndVerbatimExpansions() {
        let cases: [(String, [(String, String)], String)] = [
            ("Добавь мою подпись.", [("мою подпись", "работаю дома сегодня"), ("дома", "АДРЕС")], "Добавь работаю дома сегодня."),
            ("Use my signoff and HOME.", [("home", "ADDRESS"), ("my signoff", "from Home")], "Use from Home and ADDRESS."),
            ("Say alpha beta and gamma delta.", [("alpha beta", "one two"), ("gamma delta", "two one"), ("one", "1"), ("two", "2")], "Say one two and two one."),
            ("Use echo and echo.", [("echo", "echo echo")], "Use echo echo and echo echo."),
            ("Try alpha and beta.", [("alpha", "beta"), ("beta", "alpha")], "Try beta and alpha."),
            ("Use long signoff today.", [("long signoff", "from home"), ("home today", "BAD")], "Use from home today."),
            ("Use red sky tonight.", [("red sky", "short"), ("sky tonight", "long")], "Use red long."),
            ("Use red sky tonight.", [("red sky", "short"), ("red sky tonight", "long")], "Use long."),
            ("Say sun red sky.", [("sun red", "late"), ("red sky", "early")], "Say sun early."),
            ("Try HOME today.", [("Home", "first"), ("HOME", "second")], "Try first today."),
            ("Try home today.", [("home", "first"), ("home", "second")], "Try first today."),
            ("Say blue go go go.", [("go go", "pair"), ("blue go", "start")], "Say start pair."),
            ("Use `home` and home.", [("home", "ADDRESS")], "Use `home` and ADDRESS."),
            ("Visit https://example.org/home and home.", [("home", "ADDRESS")], "Visit https://example.org/home and ADDRESS."),
            ("Try my signoff. Then home.", [("my signoff", "home!"), ("home", "address.")], "Try home! Then address."),
            ("MY SIGNOFF?", [("my signoff", "home"), ("home", "ADDRESS")], "home"),
            ("Use long signoff.", [("long signoff", "$1 home\\xyz\n"), ("home", "ADDRESS")], "Use $1 home\\xyz\n"),
            ("Try homeowner and home.", [("home", "ADDRESS")], "Try homeowner and ADDRESS."),
            ("Use sign here today.", [("sign here", "sign here"), ("here", "BAD")], "Use sign here today."),
            ("🙂 До моей подписи и дома.", [("моей подписи", "дома"), ("дома", "АДРЕС")], "🙂 До дома и АДРЕС."),
            ("Send MY\t  SIGNOFF and home.", [(" my signoff ", "home"), ("home", "ADDRESS")], "Send home and ADDRESS."),
        ]
        for (text, pairs, expected) in cases {
            let rules = pairs.map { VoiceSnippet(trigger: $0.0, expansion: $0.1) }
            let spans = ProtectedSpanDetector.detect(in: text)
            XCTAssertEqual(VoiceSnippets.apply(rules, to: text, protecting: spans), expected, text)
        }
    }

    /// й as и and a breve, é as e and an accent: the mark is part of the word.
    func testAMarkWrittenApartBelongsToItsLetter() {
        for (text, trigger, expected) in [
            ("Эти дома\u{301}шние дела и дома.", "дома", "Эти дома\u{301}шние дела и DONE."),
            ("Ask Jose\u{301} to call Jose.", "Jose", "Ask Jose\u{301} to call DONE."),
            ("Позови Анну\u{301} на встречу.", "Анну", "Позови Анну\u{301} на встречу."),
            ("Пишем и\u{306}од на банке.", "од", "Пишем и\u{306}од на банке."),
            ("Скажи мои\u{306} адрес.", "мои", "Скажи мои\u{306} адрес."),
            ("Возьми мои\u{306} адрес сейчас.", "мои\u{306} адрес", "Возьми DONE сейчас."),
            ("Люблю ❤\u{FE0F}дома.", "дома", "Люблю ❤\u{FE0F}DONE."),
            ("1\u{FE0F}\u{20E3}дома.", "дома", "1\u{FE0F}\u{20E3}DONE."),
            // Hebrew vowels, a mark outside the usual block, a Persian joiner.
            ("אני או\u{5B9}כל כל יום.", "כל", "אני או\u{5B9}כל DONE יום."),
            ("Это дома\u{1AB0}шние дела и дома.", "дома", "Это дома\u{1AB0}шние дела и DONE."),
            ("این می\u{200C}شود.", "شود", "این می\u{200C}شود."),
        ] {
            let rules = [VoiceSnippet(trigger: trigger, expansion: "DONE")]
            XCTAssertEqual(VoiceSnippets.apply(rules, to: text), expected, text)
        }
    }

    /// й in one sign or in two: said alone, it is the same shortcut.
    func testAShortcutSaidAloneMayBeSavedInTheOtherSpelling() {
        for (saved, said) in [
            ("мои\u{306} адрес", "Мой адрес."), ("мой адрес", "Мои\u{306} адрес."),
            ("Jose\u{301}", "José."), ("José", "Jose\u{301}."), ("мои\u{306} имеи\u{306}л", "Мой email."),
        ] {
            let rules = [VoiceSnippet(trigger: saved, expansion: "DONE")]
            XCTAssertEqual(VoiceSnippets.apply(rules, to: said), "DONE", said)
        }
    }

    func testAWindowsLineBreakTakesTheFullStopToo() {
        for ending in ["\n", "\r\n", "\r\n\r\n", ".\r\n"] {
            let rules = [VoiceSnippet(trigger: "urgent note", expansion: "home" + ending)]
            for (text, expected) in [
                ("Add the urgent note.", "Add the home" + ending),
                ("Add the urgent note. Then go.", "Add the home" + ending + " Then go."),
            ] {
                let result = VoiceSnippets.apply(rules, to: text)
                XCTAssertTrue(result.utf8.elementsEqual(expected.utf8), result.debugDescription)
            }
        }
    }

    func testStandaloneSnippetDropsTrailingSentencePeriod() {
        let snippets = [
            VoiceSnippet(trigger: "my calendar", expansion: "https://cal.com/mik"),
            VoiceSnippet(trigger: "my email", expansion: "hi@example.com"),
        ]
        let pipeline = TextPipeline(snippets: snippets, mode: .prose)
        XCTAssertEqual(pipeline.process("Um, my calendar.").text, "https://cal.com/mik")
        XCTAssertEqual(pipeline.process("My email.").text, "hi@example.com")
    }

    func testLongestTriggerWinsAndMidSentencePreservesContext() {
        let snippets = [
            VoiceSnippet(trigger: "my calendar", expansion: "https://cal.com/mik"),
            VoiceSnippet(trigger: "my calendar link", expansion: "https://cal.com/mik/30min"),
        ]
        let pipeline = TextPipeline(snippets: snippets, mode: .prose)
        XCTAssertEqual(
            pipeline.process("Book time on my calendar link tomorrow.").text,
            "Book time on https://cal.com/mik/30min tomorrow."
        )
        XCTAssertEqual(
            pipeline.process("Book time on my calendar.").text,
            "Book time on https://cal.com/mik"
        )
    }

    func testSnippetDoesNotExpandInsideBackticks() {
        let snippets = [
            VoiceSnippet(trigger: "my calendar", expansion: "https://cal.com/mik"),
        ]
        let pipeline = TextPipeline(snippets: snippets, mode: .verbatim)
        XCTAssertEqual(
            pipeline.process("Rename `my calendar` to calendarURL.").text,
            "Rename `my calendar` to calendarURL."
        )
    }

    func testSnippetExportAndImportRoundTripAndBackwardsCompat() throws {
        let replacements = [DictionaryReplacement(spoken: "сенчури", written: "Sentry")]
        let snippets = [VoiceSnippet(trigger: "zoom link", expansion: "https://zoom.us/j/12345")]
        let data = try DictionaryTransfer.export(replacements, snippets: snippets)
        let bundle = try DictionaryTransfer.readBundle(data)
        XCTAssertEqual(bundle.replacements.map(\.written), ["Sentry"])
        XCTAssertEqual(bundle.snippets.map(\.trigger), ["zoom link"])
        XCTAssertEqual(bundle.snippets.map(\.expansion), ["https://zoom.us/j/12345"])
        // Legacy read(_:) still returns replacements seamlessly.
        XCTAssertEqual(try DictionaryTransfer.read(data).map(\.written), ["Sentry"])
    }

    func testRussianSelfCorrectionParityWithScratchThat() {
        let pipeline = TextPipeline(mode: .prose)
        XCTAssertEqual(
            pipeline.process("Релиз сегодня. Ой, отмени последнее. Релиз завтра.").text,
            "Релиз завтра."
        )
        XCTAssertEqual(
            pipeline.process("Отправь письмо, удали последнее, напиши в чат.").text,
            "Напиши в чат."
        )
        XCTAssertEqual(
            pipeline.process("Встреча в три. Забудь это. Встреча в пять.").text,
            "Встреча в пять."
        )
        // Quoted after a speech verb stays intact.
        XCTAssertEqual(
            pipeline.process("Если я скажу, отмени последнее, система удалит фразу.").text,
            "Если я скажу, отмени последнее, система удалит фразу."
        )
    }

    func testSpokenBulletsFormatInProseOnly() {
        let prose = TextPipeline(mode: .prose)
        XCTAssertEqual(
            prose.process("Agenda: bullet point ship mac app. Bullet point test iOS keyboard.").text,
            "Agenda:\n- Ship mac app.\n- Test iOS keyboard."
        )
        XCTAssertEqual(
            prose.process("План: новый пункт проверить диктовку. Новый пункт собрать релиз.").text,
            "План:\n- Проверить диктовку.\n- Собрать релиз."
        )
        // Never adds newlines in terminal/code verbatim mode.
        let verbatim = TextPipeline(mode: .verbatim)
        XCTAssertEqual(
            verbatim.process("Bullet point ship mac app.").text,
            "Bullet point ship mac app."
        )
        // Normal prose with "point" or "пункт" is untouched.
        XCTAssertEqual(
            prose.process("That is a good point. Это важный пункт плана.").text,
            "That is a good point. Это важный пункт плана."
        )
    }
}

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

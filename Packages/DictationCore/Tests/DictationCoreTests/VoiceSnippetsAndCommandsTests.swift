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

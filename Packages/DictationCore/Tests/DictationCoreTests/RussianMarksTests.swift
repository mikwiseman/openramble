import XCTest
@testable import DictationCore

final class RussianMarksTests: XCTestCase {
    func testMissingMarksInShortRussianDictations() {
        let pipeline = TextPipeline()
        for (said, expected) in [
            ("Проверь. пожалуйста финальную версию", "Проверь, пожалуйста, финальную версию"),
            ("пожалуйста позвони завтра", "Пожалуйста, позвони завтра"),
            ("передайте, пожалуйста счёт", "Передайте, пожалуйста, счёт"),
            ("отмените заказ пожалуйста", "Отмените заказ, пожалуйста"),
            ("да спасибо я уже разобрался", "Да, спасибо, я уже разобрался"),
            ("спасибо что предупредил", "Спасибо, что предупредил"),
            ("Дима посмотри мой макет", "Дима, посмотри мой макет"),
            ("привет Аня ты уже в офисе", "Привет, Аня, ты уже в офисе"),
            ("Доктор подскажите по анализам", "Доктор, подскажите по анализам"),
            ("я думаю что мы успеем", "Я думаю, что мы успеем"),
            ("напиши если сможешь", "Напиши, если сможешь"),
            ("позвони когда будешь свободен", "Позвони, когда будешь свободен"),
            ("Во сколько приедет курьер.", "Во сколько приедет курьер?"),
            ("есть ли свободное время", "Есть ли свободное время?"),
            ("почему не открывается ссылка", "Почему не открывается ссылка?"),
            ("как дела", "Как дела?"),
            ("позвони сергею после обеда", "Позвони Сергею после обеда"),
            ("муж андрей тоже заболел", "Муж Андрей тоже заболел"),
            ("Привет. аня ты уже в офисе", "Привет, Аня, ты уже в офисе"),
            ("привет саша как дела", "Привет, Саша, как дела?"),
            ("Сообщите мне пожалуйста когда будут готовы результаты анализов", "Сообщите мне, пожалуйста, когда будут готовы результаты анализов"),
        ] {
            let result = pipeline.process(said).text
            XCTAssertEqual(result, expected, said)
            XCTAssertEqual(pipeline.process(result).text, result, said)
        }

        let chat = TextPipeline(mode: .prose, toneProfile: .casual)
        XCTAssertEqual(chat.process("Во сколько приедет курьер.").text, "Во сколько приедет курьер?")
    }

    func testKeepsSubjectsListsAndAmbiguousPhrases() {
        let pipeline = TextPipeline()
        for text in [
            "Оля уже проверила файл.",
            "Доктор назначил таблетки.",
            "Катя и Максим ждут ответ.",
            "Передай Саше документ.",
            "Купи молоко, сыр и хлеб.",
            "Вариант а или б.",
            "Витамин а нужен всем.",
            "Есть одно но.",
            "Ты что делаешь?",
            "Скажи что угодно.",
            "Я только что пришёл.",
            "Ты когда приедешь?",
            "Даже если поздно.",
            "Спасибо Саше за помощь.",
            "Спасибо большое за ответ.",
            "Слово пожалуйста пишется так.",
            "Вряд ли успеем.",
            "Где тонко там и рвётся.",
            "Кто ищет тот найдёт.",
            "Когда приедешь позвони.",
            "Как красиво.",
            "Сколько раз просил.",
            "Можно сделать проще.",
            "Нет света в офисе.",
            "Купи семена томатов.",
            "У меня болят кости.",
            "Проверь please этот файл.",
            "Проверь пожалуйста README.",
            "Напиши `пожалуйста` в коде.",
            "Скажи «пожалуйста» ещё раз.",
            "Проверь пожалуйста цей звіт.",
            "Где мой заказ!",
            "Скажи пожалуйста как мне лучше сделать это завтра утром",
        ] {
            XCTAssertEqual(pipeline.process(text).text, text)
        }
    }

    func testSavedTextSpokenMarksAndCodeTakePrecedence() {
        let plain = "Проверь пожалуйста"
        for category in [ContextAppCategory.terminal, .codeEditor] {
            let path = TextPipeline(context: DictationContext(appCategory: category))
            XCTAssertEqual(path.process(plain).text, plain)
        }
        for tone in [ToneProfile.literal, .codeTerminal] {
            XCTAssertEqual(TextPipeline(toneProfile: tone).process(plain).text, plain)
        }
        let saved = TextPipeline(
            replacements: [.init(spoken: "псевдоним", written: "иван")],
            snippets: [.init(trigger: "мой ответ", expansion: plain),
                       .init(trigger: "проверь пожалуйста", expansion: "Готово")]
        )
        XCTAssertEqual(saved.process("мой ответ").text, plain)
        XCTAssertEqual(saved.process(plain).text, "Готово")
        XCTAssertEqual(saved.process("пишет псевдоним").text, "Пишет иван")
        XCTAssertEqual(saved.process("пишет иван").text, "Пишет иван")
        XCTAssertEqual(saved.process("как дела точка").text, "Как дела.")
    }
}

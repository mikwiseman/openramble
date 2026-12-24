import XCTest
@testable import DictationCore

/// The same cases as `punctuation.rs`. The conformance fixtures check the two
/// against each other through the whole pipeline.
final class SpokenPunctuationTests: XCTestCase {
    func testWritesSaidMarks() {
        for (input, expected) in [
            ("Привет запятая как дела вопросительный знак", "Привет, как дела?"),
            ("Привет, запятая, как дела? Вопросительный знак.", "Привет, как дела?"),
            ("Привет, запятая. Как дело вопросительный знак?", "Привет, как дело?"),
            ("Купить двоеточие молоко запятая хлеб запятая сыр", "Купить: молоко, хлеб, сыр"),
            ("Это важно восклицательный знак. Спасибо", "Это важно! Спасибо"),
            ("Смотри открыть скобку приложение закрыть скобку", "Смотри (приложение)"),
            ("Он сказал: открыть кавычки \"привет\", закрыть кавычки.", "Он сказал: «привет»"),
            ("Москва тире столица России", "Москва — столица России"),
            ("Привет точка как дела", "Привет точка как дела"),
            ("Привет точка Как дела", "Привет. Как дела"),
            ("Один запятая два запятая три", "Один, два, три"),
            ("Подожди многоточие ладно", "Подожди… ладно"),
            ("Первое точка с запятой второе", "Первое; второе"),
        ] {
            XCTAssertEqual(SpokenPunctuation.apply(input, mode: .verbatim), expected, input)
        }
    }

    /// A line break only in prose, and only between words.
    func testBreaksLinesInProseOnly() {
        let text = "Первый пункт точка новая строка второй пункт"
        XCTAssertEqual(SpokenPunctuation.apply(text, mode: .prose), "Первый пункт.\nВторой пункт")
        XCTAssertEqual(SpokenPunctuation.apply(text, mode: .verbatim), "Первый пункт. Новая строка второй пункт")
        XCTAssertEqual(
            SpokenPunctuation.apply("Итоги точка новый абзац дальше", mode: .prose),
            "Итоги.\n\nДальше"
        )
    }

    /// A mark that is talked about, a word that only sounds like one, a
    /// decimal, an unpaired bracket, and anything in a terminal stay words.
    func testKeepsWhatIsNotSaidPunctuation() {
        for text in [
            "Здесь нужна запятая",
            "Запятая перед что не нужна.",
            "С моей точки зрения это верно.",
            "Это конечная точка",
            "Ну и точка.",
            "Мой адрес яндекс точка ру",
            "Поставь вопросительный знак в конце",
            "Это важный восклицательный знак.",
            "два запятая три",
            "он сказал открыть кавычки привет закрыть кавышки",
            "закрыть скобку",
            "Запятая",
            "Здесь нужна точка, а не запятая.",
            "Напиши `запятая` в коде",
        ] {
            XCTAssertEqual(SpokenPunctuation.apply(text, mode: .prose), text)
        }
        XCTAssertEqual(
            SpokenPunctuation.apply("Привет запятая мир", mode: .prose, appCategory: .terminal),
            "Привет запятая мир"
        )
        XCTAssertEqual(
            SpokenPunctuation.apply("Привет запятая мир", mode: .prose, appCategory: .codeEditor),
            "Привет запятая мир"
        )
    }

    /// The whole pipeline: a decimal said with its comma reaches the number
    /// reader, and the polisher keeps the marks where they were put.
    func testThePipelineWritesTheMarks() {
        XCTAssertEqual(
            TextPipeline().process("привет запятая как дела вопросительный знак").text,
            "Привет, как дела?"
        )
        XCTAssertEqual(TextPipeline().process("рост три запятая пять процента").text, "Рост 3,5%")
    }
}

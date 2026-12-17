import XCTest
@testable import DictationCore

/// The same cases as `yo.rs`. The conformance fixtures check the two against
/// each other through the whole pipeline.
final class YoRestorationTests: XCTestCase {
    func testWritesYoWhereEIsAlwaysAMisspelling() {
        for (input, expected) in [
            ("Он пришел с зеленым чемоданом.", "Он пришёл с зелёным чемоданом."),
            ("Ее отчет готов.", "Её отчёт готов."),
            ("Нас ждет теплый прием.", "Нас ждёт тёплый приём."),
            ("Березы и клены желтые.", "Берёзы и клёны жёлтые."),
            ("Мы живем в Орле.", "Мы живём в Орле."),
            ("Ежик шел по лесу", "Ёжик шёл по лесу"),
            ("ЕЩЕ РАЗ", "ЕЩЁ РАЗ"),
            ("Артем придет завтра.", "Артём придёт завтра."),
            ("темно-зеленый (поделенное", "темно-зелёный (поделённое"),
        ] {
            XCTAssertEqual(YoRestoration.restore(input), expected, input)
            XCTAssertEqual(YoRestoration.restore(expected), expected, "idempotent: \(input)")
        }
    }

    /// A word that is another word with е, a name in lower case, a word that
    /// already has ё, and text in backticks stay as they are.
    func testKeepsWhatIsNotSafe() {
        for text in [
            "Все ещё идёт дождь.",
            "небо, все, берет",
            "артем придёт",
            "Напиши `еще` в коде.",
            "Hello world",
            "Можемо зустрітися в середу о третій?",
            "Това е черен котел.",
        ] {
            XCTAssertEqual(YoRestoration.restore(text), text)
        }
        XCTAssertEqual(YoRestoration.restore("Все еще идет дождь."), "Все ещё идёт дождь.")
    }

    /// A word the person taught is written the way they taught it.
    func testKeepsATaughtWord() {
        let taught = YoRestoration.taughtWords(from: [DictionaryReplacement(spoken: "семенов", written: "Семенов")])
        XCTAssertEqual(YoRestoration.restore("Позвони Семенову еще раз", taught: taught), "Позвони Семенову ещё раз")
        XCTAssertEqual(YoRestoration.restore("Позвони Семенову еще раз"), "Позвони Семёнову ещё раз")
    }

    /// The whole pipeline, with a taught surname next to a word that takes ё.
    func testThePipelineWritesYo() {
        XCTAssertEqual(TextPipeline().process("он пришел еще вчера").text, "Он пришёл ещё вчера")
        XCTAssertEqual(
            TextPipeline(replacements: [DictionaryReplacement(spoken: "семенов", written: "Семенов")])
                .process("семенов пришел").text,
            "Семенов пришёл"
        )
    }
}

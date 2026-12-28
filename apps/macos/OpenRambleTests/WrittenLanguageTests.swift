import XCTest

/// The language a dictation is labelled with. It was the keyboard's, whatever was said.
final class WrittenLanguageTests: XCTestCase {
    private func code(_ text: String, _ current: String?, _ enabled: [String]) -> String? {
        WrittenLanguage.code(of: text, keyboards: KeyboardLanguages(current: current, enabled: enabled))
    }

    func testTheWordsDecideAndNotTheKeyboard() {
        XCTAssertEqual(code("Давай завтра созвонимся и обсудим план", "en", ["en", "ru"]), "ru")
        XCTAssertEqual(code("Let's talk tomorrow and go through the plan", "ru", ["en", "ru"]), "en")
        XCTAssertEqual(code("Wir müssen morgen den Drucker anrufen", "en", ["en"]), "de")
        XCTAssertEqual(code("Це дуже гарна ідея, давай зробимо це завтра", "ru", ["en", "ru"]), "uk")
        XCTAssertEqual(code("אני אתקשר אליך מחר בבוקר", "en", ["en", "he"]), "he")
        XCTAssertEqual(code("Давай задеплоим новый build на staging", "en", ["en", "ru"]), "ru")
    }

    /// The system takes "да" for Bulgarian. A keyboard in the same letters knows better.
    func testAFewWordsAreInTheKeyboardsLanguageWithTheirLetters() {
        XCTAssertEqual(code("Да", "en", ["en", "ru"]), "ru")
        XCTAssertEqual(code("Ok", "ru", ["en", "ru"]), "en")
        XCTAssertEqual(code("Ok", "de", ["en", "de"]), "de")
        XCTAssertNil(code("Да", "en", ["en"]), "no label is better than a wrong one")
    }

    /// The system knows no Slovenian and calls it Croatian.
    func testAKeyboardSpeaksForALanguageTheSystemDoesNotKnow() {
        let words = "Poslali smo sporočilo včeraj zvečer"
        XCTAssertEqual(code(words, "en", ["en", "sl"]), "sl")
        XCTAssertEqual(code(words, "hr", ["hr", "sl"]), "hr")
        XCTAssertEqual(code("Let's talk tomorrow and go through the plan", "sl", ["en", "sl"]), "en")
    }

    func testWhereTheWordsSayNothingTheKeyboardStays() {
        XCTAssertEqual(code("2026", "ru", ["en", "ru"]), "ru")
        XCTAssertNil(code("", nil, []))
    }

    func testLetterCountTiePrefersMatchingCurrentKeyboardDeterministically() {
        XCTAssertEqual(code("да OK", "en", ["en", "ru"]), "en")
        XCTAssertEqual(code("да OK", "ru", ["en", "ru"]), "ru")
        XCTAssertEqual(code("OK да", "en", ["en", "ru"]), "en")
        XCTAssertEqual(code("OK да", "ru", ["en", "ru"]), "ru")
    }
}

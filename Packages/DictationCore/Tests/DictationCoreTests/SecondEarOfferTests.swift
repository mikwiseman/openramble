import XCTest
@testable import DictationCore

/// Who is offered a second recognizer: whoever dictates in its language.
final class SecondEarOfferTests: XCTestCase {
    func testAHabitIsFiveDictationsInALanguage() {
        let russian = Array(repeating: "Мы идём домой.", count: 5)
        let english = Array(repeating: "We are going home now.", count: 4)
        XCTAssertEqual(SecondEarOffer.spoken(in: russian + english) { _ in true }, [.russian])
        XCTAssertEqual(SecondEarOffer.spoken(in: russian + english + ["This one makes it five."]) { _ in true }, [.russian, .english])
        XCTAssertEqual(SecondEarOffer.spoken(in: russian + english + ["This one makes it five."]) { _ in false }, [.russian])
        XCTAssertEqual(SecondEarOffer.spoken(in: [String]()) { _ in true }, [])
    }

    /// Short answers and other languages say nothing.
    func testOtherLanguagesAndShortTextsDoNotCount() {
        let texts = Array(repeating: "Ще се видим в сряда.", count: 9) + Array(repeating: "Yes, please.", count: 9)
        XCTAssertEqual(SecondEarOffer.spoken(in: texts) { _ in true }, [])
    }

    func testTheMacsOwnLanguagesAreKnownWithAndWithoutARegion() {
        XCTAssertEqual(SecondEarOffer.known(from: ["ru-RU", "de", "en_GB"]), [.russian, .english])
        XCTAssertEqual(SecondEarOffer.known(from: ["RU"]), [.russian])
        XCTAssertEqual(SecondEarOffer.known(from: ["rue", "enm-Latn", "el-GR", ""]), [])
    }
}

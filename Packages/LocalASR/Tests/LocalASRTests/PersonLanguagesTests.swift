import LocalASR
import XCTest

final class PersonLanguagesTests: XCTestCase {
    func testKeyboardsAndSystemLanguagesCountOnceEach() {
        XCTAssertEqual(
            PersonLanguages.codes(keyboards: ["en-US", "ru", "en"], preferred: ["ru-RU", "de-DE"]),
            ["de", "en", "ru"]
        )
        XCTAssertEqual(PersonLanguages.codes(keyboards: ["pt_BR"], preferred: []), ["pt"])
    }

    func testWithoutAKeyboardNothingIsKnown() {
        XCTAssertEqual(PersonLanguages.codes(keyboards: [], preferred: ["en-US"]), [])
        XCTAssertEqual(PersonLanguages.codes(keyboards: ["emoji", "mul"], preferred: ["en-US"]), [])
    }

    func testKeyboardsForNoLanguageAreLeftOut() {
        XCTAssertEqual(
            PersonLanguages.codes(keyboards: ["en-US", "emoji", "mul", ""], preferred: []),
            ["en"]
        )
    }

    func testHebrewHasOneCode() {
        XCTAssertEqual(PersonLanguages.codes(keyboards: ["iw", "he-IL", "en"], preferred: []), ["en", "he"])
    }

    /// The recognizer turns its help off for a language it has no letters for,
    /// so the language has to reach it.
    func testALanguageTheModelCannotWriteStays() {
        XCTAssertEqual(PersonLanguages.codes(keyboards: ["en", "ja", "fil-PH"], preferred: []), ["en", "fil", "ja"])
    }
}

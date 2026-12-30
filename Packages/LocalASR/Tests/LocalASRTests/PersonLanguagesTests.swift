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

    func testHebrewHasOneCode() {
        XCTAssertEqual(PersonLanguages.codes(keyboards: ["iw", "he-IL", "en"], preferred: []), ["en", "he"])
    }
}

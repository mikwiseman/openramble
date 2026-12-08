import XCTest
@testable import DictationCore

/// Text takes its direction from its first letter, so a Hebrew sentence that
/// opens with "OpenRamble" or "macOS" was drawn left to right, its full stop
/// at the wrong end.
final class RightToLeftTextTests: XCTestCase {
    private let mark = "\u{200F}"

    func testAHebrewSentenceThatOpensWithALatinNameKeepsItsDirection() {
        XCTAssertEqual(AppLanguage.hebrew.inItsDirection("OpenRamble מקשיב."), mark + "OpenRamble מקשיב.")
        XCTAssertEqual(AppLanguage.hebrew.inItsDirection("“Allow” בוחרים."), mark + "“Allow” בוחרים.")
        XCTAssertEqual(AppLanguage.hebrew.inItsDirection("Command ימני"), mark + "Command ימני")
    }

    func testTextThatAlreadyReadsFromTheRightIsLeftAlone() {
        for text in ["מקשיב ל-OpenRamble.", "25 שפות", "״דילוג״", "⌘ ימני", mark + "OpenRamble מקשיב.", ""] {
            XCTAssertEqual(AppLanguage.hebrew.inItsDirection(text), text)
        }
    }

    func testANameOrAnEnglishExampleStaysLeftToRight() {
        for text in ["OpenRamble Voice", "Um, let’s meet Tuesday. Scratch that.", "500 MB", "⌘ + 2"] {
            XCTAssertEqual(AppLanguage.hebrew.inItsDirection(text), text)
        }
    }

    func testLanguagesWrittenFromTheLeftAreNeverTouched() {
        for language in AppLanguage.allCases where !language.isRightToLeft {
            XCTAssertEqual(language.inItsDirection("OpenRamble מקשיב."), "OpenRamble מקשיב.")
        }
    }

    func testEveryHebrewStringTheAppShowsReadsFromTheRight() throws {
        let path = try XCTUnwrap(Bundle.module.path(forResource: "he", ofType: "lproj"))
        let catalog = try XCTUnwrap(NSDictionary(contentsOfFile: path + "/Localizable.strings") as? [String: String])
        XCTAssertGreaterThan(catalog.count, 1000)
        var anchored = 0
        for key in catalog.keys {
            let shown = L10n.tr(key, language: .hebrew)
            let hebrew: (Unicode.Scalar) -> Bool = { (0x0590...0x05FF).contains($0.value) }
            guard shown.unicodeScalars.contains(where: hebrew) else { continue }
            // The first character that has a direction of its own.
            let first = try XCTUnwrap(
                shown.unicodeScalars.first { $0.properties.isAlphabetic || $0.value == 0x200F || hebrew($0) }, key)
            XCTAssertTrue(first.value == 0x200F || hebrew(first), "reads from the left: \(key)")
            if first.value == 0x200F { anchored += 1 }
        }
        XCTAssertGreaterThan(anchored, 10, "the catalog has sentences that open with OpenRamble or macOS")
    }

    func testAKeyNameThatArrivesAsAnArgumentIsAnchoredToo() {
        let shown = L10n.tr("Hold %@, talk, then let go.", "Command", language: .hebrew)
        XCTAssertFalse(shown.contains("%@"))
        let firstLetter = shown.unicodeScalars.first { $0.properties.isAlphabetic || $0.value == 0x200F }
        XCTAssertTrue(firstLetter.map { $0.value == 0x200F || (0x0590...0x05FF).contains($0.value) } ?? false)
    }
}

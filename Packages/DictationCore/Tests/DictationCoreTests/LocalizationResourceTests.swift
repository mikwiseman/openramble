import Foundation
import XCTest
@testable import DictationCore

final class LocalizationResourceTests: XCTestCase {
    /// Every language carries every string, and every string can be formatted:
    /// a missing `%@` shows a person a sentence with a hole in it, and a stray
    /// percent sign crashes the app when the sentence is filled in.
    func testEveryLanguageHasEveryStringWithItsArguments() throws {
        let english = try catalog(.english)
        XCTAssertGreaterThan(english.count, 500)
        for language in AppLanguage.allCases where language != .english {
            let translated = try catalog(language)
            XCTAssertEqual(
                Set(english.keys).symmetricDifference(translated.keys).sorted(), [],
                "\(language): keys differ from English"
            )
            for key in english.keys {
                guard let value = translated[key] else { continue }
                XCTAssertFalse(value.isEmpty, "\(language): \(key)")
                let wanted = arguments(in: key), found = arguments(in: value)
                XCTAssertEqual(found.count, wanted.count, "\(language): \(key)")
                let numbered = found.filter { $0.contains("$") }
                if !numbered.isEmpty {
                    XCTAssertEqual(
                        numbered.sorted(), (1...found.count).map { "%\($0)$@" },
                        "\(language): numbered arguments must number all of them: \(key)"
                    )
                }
                if !wanted.isEmpty {
                    XCTAssertNil(
                        value.replacingOccurrences(of: "%%", with: "")
                            .range(of: #"%(?!(\d+\$)?@)"#, options: .regularExpression),
                        "\(language): a percent sign that is not an argument: \(key)"
                    )
                }
            }
        }
    }

    /// "87,290 words": the number is grouped as the language writes it, and the
    /// word takes the form that goes with it.
    func testWordsAreCountedInTheLanguage() throws {
        func words(_ count: Int, _ language: AppLanguage) -> String {
            // Languages group with spaces that do not break; any space will do here.
            L10n.tr("%lld words", count, language: language).replacing(/\s/, with: " ")
        }
        XCTAssertEqual(words(1, .english), "1 word")
        XCTAssertEqual(words(87_290, .english), "87,290 words")
        XCTAssertEqual(words(21, .russian), "21 слово")
        XCTAssertEqual(words(3, .russian), "3 слова")
        XCTAssertEqual(words(87_290, .russian), "87 290 слов")
        XCTAssertEqual(words(1_234, .german), "1.234 Wörter")
        XCTAssertTrue(words(1_234, .hebrew).contains("1,234 מילים"))
        for language in AppLanguage.allCases where language != .english {
            XCTAssertFalse(words(5, language).contains("words"), "\(language)")
        }
    }

    /// A catalog that is only a copy of the English one would pass the test
    /// above. One everyday word settles that each language is really there.
    func testEveryLanguageIsItsOwn() throws {
        for language in AppLanguage.allCases where language != .english {
            XCTAssertNotEqual(L10n.tr("Settings", language: language), "Settings", "\(language)")
            XCTAssertNotEqual(L10n.tr("Allow", language: language), "Allow", "\(language): Allow left in English")
            XCTAssertNotEqual(L10n.tr("Shortcuts", language: language), "Shortcuts", "\(language): Shortcuts left in English")
        }
        // Hebrew has an explicit dual plural category (`two`) in CLDR.
        let hePath = try XCTUnwrap(Bundle.module.path(forResource: "he", ofType: "lproj"))
        let dictData = try Data(contentsOf: URL(fileURLWithPath: hePath).appendingPathComponent("Localizable.stringsdict"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: dictData, format: nil) as? [String: Any])
        let entry = try XCTUnwrap(plist["%lld words"] as? [String: Any])
        let words = try XCTUnwrap(entry["words"] as? [String: Any])
        XCTAssertEqual(words["two"] as? String, "%lld מילים")
    }

    /// The privacy lead names every network use (updates, models, extra models,
    /// lesson files, and local-network device sync) and is translated in all 26 languages.
    func testPrivacyLeadNamesAllNetworkUsesInEveryLanguage() throws {
        let current = "Speech is recognized on this Mac. Ramble goes online only for updates and to download speech models, extra models, or lesson files you ask for. If you add another device, it syncs over your local network only."
        let outdated = "Speech is recognized on this Mac. Ramble goes online only to download the speech model and to check for updates."
        let english = try catalog(.english)
        XCTAssertEqual(english[current], current)
        XCTAssertNil(english[outdated])
        // Where nobody can have the extra models yet, the lead leaves them out.
        let withoutExtras = "Speech is recognized on this Mac. Ramble goes online only for updates and to download speech models you ask for. If you add another device, it syncs over your local network only."
        XCTAssertEqual(english[withoutExtras], withoutExtras)
        // Extra models can be had, but "Learn my voice" is not in this copy.
        let withoutLessons = "Speech is recognized on this Mac. Ramble goes online only for updates and to download speech models and extra models you ask for. If you add another device, it syncs over your local network only."
        XCTAssertEqual(english[withoutLessons], withoutLessons)
        for language in AppLanguage.allCases where language != .english {
            for lead in [current, withoutExtras, withoutLessons] {
                let translated = try XCTUnwrap(try catalog(language)[lead], "\(language): missing privacy lead")
                XCTAssertFalse(translated.isEmpty, "\(language)")
                XCTAssertNotEqual(translated, lead, "\(language): privacy lead still English")
            }
            let words = try catalog(language)
            XCTAssertEqual(Set([current, withoutExtras, withoutLessons].compactMap { words[$0] }).count, 3, "\(language): two leads say the same")
        }
    }

    func testUnlockedHistoryRetryLabelIsTranslatedInEveryLanguage() throws {
        let key = "Read again without the Lock"
        let english = try catalog(.english)
        XCTAssertEqual(english[key], key)
        for language in AppLanguage.allCases where language != .english {
            let translated = try XCTUnwrap(try catalog(language)[key], "\(language): missing unlocked retry label")
            XCTAssertFalse(translated.isEmpty, "\(language)")
            XCTAssertNotEqual(translated, key, "\(language): unlocked retry label still English")
        }
    }

    private func catalog(_ language: AppLanguage) throws -> [String: String] {
        let path = try XCTUnwrap(
            Bundle.module.path(forResource: language.rawValue, ofType: "lproj"), "\(language) has no catalog"
        )
        let data = try Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("Localizable.strings"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    private func arguments(in text: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"%(\d+\$)?@"#)
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
}

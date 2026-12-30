import XCTest
@testable import DictationCore

/// Replacement of a term in case.
///
/// The Russian word is inflected, but the Latin term is not. The man says "before"
/// release" and waits "before release". Exact match didn't work here
/// never, and the dictionary was silent exactly where it was needed.
final class DictionaryDeclensionTests: XCTestCase {
    private func apply(_ pairs: [(String, String)], to text: String) -> String {
        DictionaryReplacements.apply(
            pairs.map { DictionaryReplacement(spoken: $0.0, written: $0.1) },
            to: text
        )
    }
}

/// Declinability is a property of a record, not an inference from its letters.
final class DictionaryInflectionFlagTests: XCTestCase {
    func testDictionariesSavedBeforeTheFlagExistedStillInflect() throws {
        // People have dictionaries on their disks without this key. His absence
        // means “leans” - exactly how these dictionaries worked.
        let saved = Data("""
            [{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","spoken":"\u{0440}\u{0435}\u{043B}\u{0438}\u{0437}","written":"release"}]
            """.utf8)

        let decoded = try JSONDecoder().decode([DictionaryReplacement].self, from: saved)

        XCTAssertEqual(decoded.count, 1)
        XCTAssertTrue(decoded[0].inflects)
        XCTAssertEqual(
            DictionaryReplacements.apply(decoded, to: "\u{043F}\u{0435}\u{0440}\u{0435}\u{0434} \u{0440}\u{0435}\u{043B}\u{0438}\u{0437}\u{043E}\u{043C}"),
            "\u{043F}\u{0435}\u{0440}\u{0435}\u{0434} release"
        )
    }
}

/// What a dictionary cannot do—and should not try.
final class DictionaryAmbiguityTests: XCTestCase {
}

/// A written form that is itself Russian declines with what was said, and the
/// letter yo never keeps an entry from matching.
final class DictionaryRussianWrittenFormTests: XCTestCase {
    private func apply(_ pairs: [(String, String)], to text: String) -> String {
        DictionaryReplacements.apply(
            pairs.map { DictionaryReplacement(spoken: $0.0, written: $0.1) },
            to: text
        )
    }

    /// The phonetic pass finds the surname the model spelled its own way, and
    /// must keep the case just as the exact pass does.
    func testAMisspelledRussianWordKeepsTheCaseItWasSaidIn() {
        XCTAssertEqual(apply([("\u{0428}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}", "\u{0428}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}")], to: "\u{043F}\u{0435}\u{0440}\u{0435}\u{0434}\u{0430}\u{0439} \u{0448}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{0430}\u{0432}\u{0443} \u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}"), "\u{043F}\u{0435}\u{0440}\u{0435}\u{0434}\u{0430}\u{0439} \u{0428}\u{0430}\u{0445}\u{043D}\u{0430}\u{0437}\u{0430}\u{0440}\u{043E}\u{0432}\u{0443} \u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}")
        XCTAssertEqual(apply([("\u{0410}\u{043D}\u{0434}\u{0440}\u{0435}\u{0439}", "\u{0410}\u{043D}\u{0434}\u{0440}\u{0435}\u{0439}")], to: "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} \u{043E}\u{043D}\u{0434}\u{0440}\u{0435}\u{044E}"), "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} \u{0410}\u{043D}\u{0434}\u{0440}\u{0435}\u{044E}")
        XCTAssertEqual(apply([("\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}", "deploy")], to: "\u{043F}\u{043E}\u{0441}\u{043B}\u{0435} \u{0434}\u{0438}\u{043F}\u{043B}\u{043E}\u{044F}"), "\u{043F}\u{043E}\u{0441}\u{043B}\u{0435} deploy")
    }

    // MARK: - The letter yo

    /// The model never writes the letter yo, and people write it in names. An
    /// entry that could not match what the model writes would do nothing.
    func testYoAndYeAreOneLetterWhenMatching() {
        let pairs = [("\u{0441}\u{0435}\u{043C}\u{0451}\u{043D}", "\u{0421}\u{0435}\u{043C}\u{0451}\u{043D}")]
        XCTAssertEqual(apply(pairs, to: "\u{043F}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438} \u{0441}\u{0435}\u{043C}\u{0435}\u{043D}\u{0443}"), "\u{043F}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438} \u{0421}\u{0435}\u{043C}\u{0451}\u{043D}\u{0443}")
        XCTAssertEqual(apply(pairs, to: "\u{0441}\u{0435}\u{043C}\u{0435}\u{043D} \u{043D}\u{0430} \u{0441}\u{0432}\u{044F}\u{0437}\u{0438}"), "\u{0421}\u{0435}\u{043C}\u{0451}\u{043D} \u{043D}\u{0430} \u{0441}\u{0432}\u{044F}\u{0437}\u{0438}")
        // And the other way round: an entry without it, text with it.
        XCTAssertEqual(apply([("\u{043A}\u{043E}\u{0440}\u{043E}\u{043B}\u{0435}\u{0432}", "\u{041A}\u{043E}\u{0440}\u{043E}\u{043B}\u{0451}\u{0432}")], to: "\u{0443}\u{043B}\u{0438}\u{0446}\u{0430} \u{043A}\u{043E}\u{0440}\u{043E}\u{043B}\u{0451}\u{0432}\u{0430}"), "\u{0443}\u{043B}\u{0438}\u{0446}\u{0430} \u{041A}\u{043E}\u{0440}\u{043E}\u{043B}\u{0451}\u{0432}\u{0430}")
    }
}

import XCTest
@testable import DictationCore

/// Splitting the dictionary into exact and phonetic passages.
///
/// Service splitting: span detection comes between the passes. Therefore
/// the main thing here is to prove that the splitting itself did not change anything.
final class DictionaryPassSplitTests: XCTestCase {
    private let dictionary = [
        DictionaryReplacement(spoken: "\u{043F}\u{043E}\u{0443}\u{0441}\u{0442} \u{0433}\u{0435}\u{0440}\u{0437}", written: "Postgres", inflects: false),
        DictionaryReplacement(spoken: "\u{043A}\u{043E}\u{0434}", written: "code", inflects: false),
        DictionaryReplacement(spoken: "\u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}", written: "pull request", inflects: false),
    ]

    func testExactPassAloneEqualsThePipelineWithPhoneticOff() {
        let corpus = [
            "\u{043E}\u{0442}\u{043A}\u{0440}\u{043E}\u{0439} \u{043F}\u{043E}\u{0443}\u{0441}\u{0442} \u{0433}\u{0435}\u{0440}\u{0437} \u{0438} \u{043F}\u{0440}\u{043E}\u{0432}\u{0435}\u{0440}\u{044C}",
            "\u{044D}\u{0442}\u{043E} \u{043A}\u{043E}\u{0434}, \u{0430} \u{044D}\u{0442}\u{043E} \u{043A}\u{043E}\u{0434}\u{0438}\u{0440}\u{043E}\u{0432}\u{043A}\u{0430}",
            "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442} \u{0441}\u{0435}\u{0439}\u{0447}\u{0430}\u{0441}",
            "\u{043E}\u{0431}\u{044B}\u{0447}\u{043D}\u{0430}\u{044F} \u{0440}\u{0443}\u{0441}\u{0441}\u{043A}\u{0430}\u{044F} \u{0444}\u{0440}\u{0430}\u{0437}\u{0430} \u{0431}\u{0435}\u{0437} \u{0442}\u{0435}\u{0440}\u{043C}\u{0438}\u{043D}\u{043E}\u{0432}",
            "",
        ]
        for text in corpus {
            XCTAssertEqual(
                DictionaryReplacements.applyExact(dictionary, to: text),
                DictionaryReplacements.apply(dictionary, to: text, phoneticMatching: false),
                "\u{0440}\u{0430}\u{0441}\u{0449}\u{0435}\u{043F}\u{043B}\u{0435}\u{043D}\u{0438}\u{0435} \u{043D}\u{0435} \u{0438}\u{043C}\u{0435}\u{0435}\u{0442} \u{043F}\u{0440}\u{0430}\u{0432}\u{0430} \u{043C}\u{0435}\u{043D}\u{044F}\u{0442}\u{044C} \u{0442}\u{043E}\u{0447}\u{043D}\u{044B}\u{0439} \u{043F}\u{0440}\u{043E}\u{0445}\u{043E}\u{0434}"
            )
        }
    }
}

/// Phonetic selection and protected spans are collision fixtures.
final class PhoneticMatchingSpanTests: XCTestCase {
    /// “sentry” is phonetically close to Sentry - this makes the fixture a collision.
    private let dictionary = [
        DictionaryReplacement(spoken: "\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}", written: "Sentry", inflects: false)
    ]

    private func phonetic(_ text: String) -> String {
        let spans = ProtectedSpanDetector.detect(in: text)
        return DictionaryReplacements.applyPhonetic(dictionary, to: text, protecting: spans)
    }

    /// Collision 1: dictionary term inside backticks.
    func testPhoneticDoesNotFireInsideBackticks() {
        let result = phonetic("\u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} `\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}` \u{0438} \u{043F}\u{0440}\u{043E}\u{0441}\u{0442}\u{043E} \u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}")
        XCTAssertTrue(result.contains("`\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}`"), "\u{0432}\u{043D}\u{0443}\u{0442}\u{0440}\u{0438} \u{0431}\u{044D}\u{043A}\u{0442}\u{0438}\u{043A}\u{043E}\u{0432} \u{0434}\u{043E}\u{043B}\u{0436}\u{043D}\u{043E} \u{043E}\u{0441}\u{0442}\u{0430}\u{0442}\u{044C}\u{0441}\u{044F} \u{043A}\u{0430}\u{043A} \u{0435}\u{0441}\u{0442}\u{044C}")
        XCTAssertTrue(result.contains("\u{043F}\u{0440}\u{043E}\u{0441}\u{0442}\u{043E} Sentry"), "\u{0441}\u{043D}\u{0430}\u{0440}\u{0443}\u{0436}\u{0438} — \u{0437}\u{0430}\u{043C}\u{0435}\u{043D}\u{0438}\u{0442}\u{044C}\u{0441}\u{044F}")
    }

    /// Collision 2: phonetic neighbor inside the path.
    func testPhoneticDoesNotFireInsideAPath() {
        let result = phonetic("\u{043B}\u{0435}\u{0436}\u{0438}\u{0442} \u{0432} /Users/mik/\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}/log")
        XCTAssertEqual(result, "\u{043B}\u{0435}\u{0436}\u{0438}\u{0442} \u{0432} /Users/mik/\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}/log")
    }

    /// Collision 3: the same two pieces, but in brackets.
    ///
    /// A quotation mark or a bracket before the piece used to disable the
    /// protection entirely, and the selection worked right inside the path and
    /// inside the backticks - exactly where a person dictated the writing verbatim.
    func testPhoneticDoesNotFireInsideABracketedPathOrBackticks() {
        XCTAssertEqual(
            phonetic("\u{043B}\u{0435}\u{0436}\u{0438}\u{0442} \u{0432} (/Users/mik/\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}/log)"),
            "\u{043B}\u{0435}\u{0436}\u{0438}\u{0442} \u{0432} (/Users/mik/\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}/log)"
        )
        XCTAssertEqual(phonetic("\u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} (`\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}`) \u{0442}\u{0443}\u{0442}"), "\u{0441}\u{043C}\u{043E}\u{0442}\u{0440}\u{0438} (`\u{0441}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}`) \u{0442}\u{0443}\u{0442}")
    }
}

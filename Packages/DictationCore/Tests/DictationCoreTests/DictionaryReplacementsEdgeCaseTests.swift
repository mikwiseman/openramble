import XCTest
@testable import DictationCore

/// The user fills the dictionary with his hands, and anything goes there:
/// "etc", "c++", ":)", empty right side. Replacement inside is regular
/// expression, which means that any such character can turn from text into
/// instructions. A damaged replacement breaks not just one word, but the entire phrase, and
/// a person finds out about this after inserting it into someone else’s window.
final class DictionaryReplacementsEdgeCaseTests: XCTestCase {

    // MARK: - Special characters in what is heard

    // MARK: - Special characters in what is written

    func testBackslashInTheWrittenFormSurvives() {
        let replacements = [DictionaryReplacement(spoken: "\u{043F}\u{0435}\u{0440}\u{0435}\u{043D}\u{043E}\u{0441}", written: #"\n"#)]

        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{0442}\u{0443}\u{0442} \u{043F}\u{0435}\u{0440}\u{0435}\u{043D}\u{043E}\u{0441} \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0438}"),
            "\u{0442}\u{0443}\u{0442} \\n \u{0441}\u{0442}\u{0440}\u{043E}\u{043A}\u{0438}"
        )
    }

    // MARK: - Degenerate records

    // MARK: - Word boundaries

    func testReplacementWorksAtBothEndsOfTheText() {
        let replacements = [DictionaryReplacement(spoken: "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}", written: "deploy")]

        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439} \u{043F}\u{0440}\u{043E}\u{0448}\u{0451}\u{043B}, \u{043F}\u{043E}\u{0432}\u{0442}\u{043E}\u{0440}\u{0438}\u{043C} \u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}"),
            "deploy \u{043F}\u{0440}\u{043E}\u{0448}\u{0451}\u{043B}, \u{043F}\u{043E}\u{0432}\u{0442}\u{043E}\u{0440}\u{0438}\u{043C} deploy"
        )
    }

    // MARK: - Order of rules

    func testLaterRuleCanRewriteWhatAnEarlierRuleProduced() {
        // The rules are applied one by one to the already modified text, long
        // first. This means that the short rule sees the result of the long one - and this
        // exactly what happens when a person turns on each other
        // intersecting replacements. Behavior is fixed intentionally: it must
        // be predictable rather than dependent on the order of the lines in the list.
        let replacements = [
            DictionaryReplacement(spoken: "\u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}", written: "PR"),
            DictionaryReplacement(spoken: "PR", written: "\u{043F}\u{0438}\u{0430}\u{0440}"),
        ]

        XCTAssertEqual(
            DictionaryReplacements.apply(replacements, to: "\u{043E}\u{0442}\u{043A}\u{0440}\u{043E}\u{0439} \u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}"),
            "\u{043E}\u{0442}\u{043A}\u{0440}\u{043E}\u{0439} \u{043F}\u{0438}\u{0430}\u{0440}"
        )
    }

    // MARK: - Large dictionary
}

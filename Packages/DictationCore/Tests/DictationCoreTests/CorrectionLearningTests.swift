import XCTest
@testable import DictationCore

/// Rules for learning a dictionary for editing the last dictation.
///
/// A person edits the text in our window - diff suggests replacements. Rules
/// intentionally conservative: learning garbage is worse than learning nothing,
/// because a bad replacement breaks future dictations silently.
final class CorrectionLearningTests: XCTestCase {
    func testScenario002() {
        // “Fast” → “faster” is an edit of speech, not a term. Learn this
        // means replacing a person’s words in subsequent dictations.
        let proposals = CorrectionLearning.propose(
            original: "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{044D}\u{0442}\u{043E} \u{0431}\u{044B}\u{0441}\u{0442}\u{0440}\u{043E} \u{0438} \u{0430}\u{043A}\u{043A}\u{0443}\u{0440}\u{0430}\u{0442}\u{043D}\u{043E}.",
            edited: "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{044D}\u{0442}\u{043E} \u{0431}\u{044B}\u{0441}\u{0442}\u{0440}\u{0435}\u{0435} \u{0438} \u{0430}\u{043A}\u{043A}\u{0443}\u{0440}\u{0430}\u{0442}\u{043D}\u{043E}."
        )

        XCTAssertTrue(proposals.isEmpty)
    }

    func testScenario004() {
        let existing = [DictionaryReplacement(spoken: "\u{043F}\u{043E}\u{0443}\u{0441}\u{0442} \u{0433}\u{0435}\u{0440}\u{0437}", written: "Postgres")]

        let proposals = CorrectionLearning.propose(
            original: "\u{041E}\u{0442}\u{043A}\u{0440}\u{043E}\u{0439} \u{043F}\u{043E}\u{0443}\u{0441}\u{0442} \u{0433}\u{0435}\u{0440}\u{0437} \u{0441}\u{0435}\u{0439}\u{0447}\u{0430}\u{0441}.",
            edited: "\u{041E}\u{0442}\u{043A}\u{0440}\u{043E}\u{0439} Postgres \u{0441}\u{0435}\u{0439}\u{0447}\u{0430}\u{0441}.",
            existing: existing
        )

        XCTAssertTrue(proposals.isEmpty)
    }

    func testScenario007() {
        XCTAssertTrue(CorrectionLearning.propose(original: "", edited: "").isEmpty)
        XCTAssertTrue(
            CorrectionLearning.propose(
                original: "\u{041E}\u{0434}\u{0438}\u{043D} \u{0438} \u{0442}\u{043E}\u{0442} \u{0436}\u{0435} \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}.",
                edited: "\u{041E}\u{0434}\u{0438}\u{043D} \u{0438} \u{0442}\u{043E}\u{0442} \u{0436}\u{0435} \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}."
            ).isEmpty
        )
    }

    func testScenario012() {
        // The only sign of a term that works in the entire text
        // in Latin: capital is not at the beginning of the word.
        for (spoken, written) in [("api", "API"), ("iphone", "iPhone"), ("mac os", "macOS")] {
            let proposals = CorrectionLearning.propose(
                original: "open \(spoken) now",
                edited: "open \(written) now"
            )
            XCTAssertEqual(proposals.map(\.written), [written], "«\(spoken)» → «\(written)»")
        }
    }

    func testScenario014() {
        // Not editing terms, but different text: anchor words are in place, but between
        // everything is replaced by them. Set so many silent rules at once
        // irreversible - it’s more honest to learn nothing.
        var original = ""
        var edited = ""
        for index in 0..<40 {
            original += "\u{0441}\u{043B}\u{043E}\u{0432}\u{043E}\(index) sep "
            edited += "Term\(index)X sep "
        }

        XCTAssertTrue(CorrectionLearning.propose(original: original, edited: edited).isEmpty)
    }

    func testScenario017() {
        // An edit of thousands of words is not a term correction, and the diff
        // behind it is quadratic in both time and memory - and it runs on the
        // MainActor right after the insertion, while the person is still typing.
        // Measurement before the ceiling: 2000 words - 0.92 s and 31 MB, 4000 -
        // 3.36 s and 125 MB, 6000 - 7.50 s and 282 MB. The limit on the number of
        // proposals saved nothing: it is applied to the finished diff.
        var original = ""
        var edited = ""
        for index in 0..<6000 {
            original += "\u{0441}\u{043B}\u{043E}\u{0432}\u{043E}\(index) "
            edited += index == 0 ? "GitHub " : "\u{0441}\u{043B}\u{043E}\u{0432}\u{043E}\(index) "
        }

        let started = Date()
        let proposals = CorrectionLearning.propose(original: original, edited: edited)
        let spent = Date().timeIntervalSince(started)

        XCTAssertTrue(proposals.isEmpty, "\u{0418}\u{0437} \u{043F}\u{0435}\u{0440}\u{0435}\u{043F}\u{0438}\u{0441}\u{0430}\u{043D}\u{043D}\u{043E}\u{0433}\u{043E} \u{0442}\u{0435}\u{043A}\u{0441}\u{0442}\u{0430} \u{0443}\u{0447}\u{0438}\u{0442}\u{044C}\u{0441}\u{044F} \u{043D}\u{0435}\u{0447}\u{0435}\u{043C}\u{0443}")
        // The bound is deliberately loose: this is not a benchmark, but a check
        // that the work is refused before it starts, and not after it.
        XCTAssertLessThan(spent, 2.0, "\u{0420}\u{0430}\u{0437}\u{0431}\u{043E}\u{0440} \u{043F}\u{0440}\u{0430}\u{0432}\u{043A}\u{0438} \u{0438}\u{0434}\u{0451}\u{0442} \u{043D}\u{0430} MainActor \u{0438} \u{043D}\u{0435} \u{0438}\u{043C}\u{0435}\u{0435}\u{0442} \u{043F}\u{0440}\u{0430}\u{0432}\u{0430} \u{043F}\u{043E}\u{0434}\u{0432}\u{0435}\u{0448}\u{0438}\u{0432}\u{0430}\u{0442}\u{044C} \u{0438}\u{043D}\u{0442}\u{0435}\u{0440}\u{0444}\u{0435}\u{0439}\u{0441}")
    }

    func testScenario019() {
        // The brand register is not a Latin privilege. A Russian abbreviation or
        // brand has a capital that is not at the start of the word too, and
        // while only Latin letters counted, correcting one taught nothing.
        for (spoken, written) in [("\u{0440}\u{0436}\u{0434}", "\u{0420}\u{0416}\u{0414}"), ("\u{0432}\u{043A}\u{043E}\u{043D}\u{0442}\u{0430}\u{043A}\u{0442}\u{0435}", "\u{0412}\u{041A}\u{043E}\u{043D}\u{0442}\u{0430}\u{043A}\u{0442}\u{0435}"), ("\u{0442}-\u{0431}\u{0430}\u{043D}\u{043A}", "\u{0422}-\u{0411}\u{0430}\u{043D}\u{043A}")] {
            let proposals = CorrectionLearning.propose(
                original: "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} \u{0432} \(spoken) \u{0437}\u{0430}\u{0432}\u{0442}\u{0440}\u{0430}",
                edited: "\u{043D}\u{0430}\u{043F}\u{0438}\u{0448}\u{0438} \u{0432} \(written) \u{0437}\u{0430}\u{0432}\u{0442}\u{0440}\u{0430}"
            )
            XCTAssertEqual(proposals.map(\.spoken), [spoken], "\(spoken) \(written)")
            XCTAssertEqual(proposals.map(\.written), [written], "\(spoken) \(written)")
        }
    }
}

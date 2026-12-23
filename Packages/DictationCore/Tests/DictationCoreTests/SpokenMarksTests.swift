import XCTest
@testable import DictationCore

/// The same cases as `spoken_marks.rs`.
final class SpokenMarksTests: XCTestCase {
    func testJoinsMarksSaidInsideAName() {
        for (said, written) in [
            (
                "It is in budget underscore twenty twenty six dot xlsx, and data underscore two.",
                "It is in budget_2026.xlsx, and data_2."
            ),
            ("Attach the file called final dash report dot pdf now.", "Attach the file called final-report.pdf now."),
            (
                "Read en. Dot wikipedia.org, slash wiki, slash coffee, please.",
                "Read en.wikipedia.org slash wiki slash coffee, please."
            ),
            ("Call plus 1 617 5550173 or plus 49 30 23125 194.", "Call +1 617-555-0173 or +49 30 23125 194."),
            ("Open http s. colon slash slash ramble dot io.", "Open https colon slash slash ramble.io."),
            ("My email is anna at gmail. Dot com.", "My email is anna at gmail.com."),
            ("Send it to billing at ramble. Dot is.", "Send it to billing at ramble.is."),
            ("Write to sales at acme dot co dot uk.", "Write to sales at acme.co.uk."),
            ("Apply deployment dot yaml.", "Apply deployment.yaml."),
            ("Open main dot pie and fix it.", "Open main.py and fix it."),
            ("Write to anna at company.co. Uk today.", "Write to anna at company.co.uk today."),
            ("It was on news dot ycombinator dot com yesterday.", "It was on news.ycombinator.com yesterday."),
            ("Try plus one 212-555-0178, or plus 49-3023125-012.", "Try +1 212-555-0178, or +49-3023125-012."),
            ("Open main. Dot py and fix it.", "Open main.py and fix it."),
            ("Paste https. Colon slash, slash ramble. Dot. Is.", "Paste https colon slash slash ramble.is."),
            ("Open local host, colon 3000.", "Open localhost colon 3000."),
            ("Use the user underscore id column.", "Use the user_id column."),
            ("Run git commit dash m and push.", "Run git commit -m and push."),
            ("Use dash dash dry dash run first.", "Use --dry-run first."),
            (
                "Swift build dash dash warnings as errors, then dash dash all dash targets.",
                "Swift build --warnings-as-errors, then --all-targets."
            ),
            ("Run it with dash dash no verify.", "Run it with --no-verify."),
            ("Run it with dash dash no. Edit it later.", "Run it with --no. Edit it later."),
            ("We got a $4.29 error.", "We got a 429 error."),
        ] {
            XCTAssertEqual(SpokenMarks.join(said), written, "said: \(said)")
            XCTAssertEqual(SpokenMarks.join(written), written, "twice: \(said)")
        }
    }

    func testKeepsMarksThatAreMeant() {
        for text in [
            "I like the plan dash report.pdf has it.",
            "We have 5 plus 10 and plus 200 300 more.",
            "Use a comma, slash or dash.",
            "There is a red dot in the middle.",
            "Draw a dot pie chart, plus one 5-1 score.",
            "The dot com bubble was in 2000.",
            "Put an underscore at the end.",
            "Add a dash of salt.",
            "The results underscore its value and underscore how it works.",
            "The dot is red. Dot it again.",
            "We made a dash for the door.",
            "It costs $4.29 a month.",
            "The colon is part of the body.",
            "Look at `main dot py` first.",
            "My local host, a friend, was late.",
        ] {
            XCTAssertEqual(SpokenMarks.join(text), text)
        }
    }

    /// The question asked before any rule runs: a whole word, in any case.
    func testFindsAWordWithoutReadingLetterTables() {
        let words = AsciiWords(["dot", "underscore"])
        for text in ["dot", "Gmail. DOT com", "наш dot", "a (dot)", "user underscore id"] {
            XCTAssertTrue(words.isIn(text), text)
        }
        for text in ["", "anecdote", "dots", "Точка.", "underscored", "do t"] {
            XCTAssertFalse(words.isIn(text), text)
        }
    }
}

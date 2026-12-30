import XCTest
@testable import DictationCore

/// A dictionary name in the spelling the recognizer gave it.
///
/// The recognizer hears "TestFlight" and writes "test flight", hears
/// "Antigravity" and writes "anti-gravity", hears "ElevenLabs" and writes
/// "11 labs". The letters are right and only the spelling is not, so the
/// dictionary can put it back. Each test here is one rule of when it may.
final class NameSpellingTests: XCTestCase {
    private func name(_ written: String) -> DictionaryReplacement {
        DictionaryReplacement(spoken: written, written: written)
    }

    private func spell(_ names: [String], _ text: String) -> String {
        let dictionary = names.map(name)
        return NameSpelling.apply(dictionary, to: text, protecting: ProtectedSpanDetector.detect(in: text))
    }

    // MARK: - One word with hyphens: at once

    func testAHyphenatedSpellingBecomesTheName() {
        XCTAssertEqual(
            spell(["Antigravity"], "Open the project in anti-gravity and run it."),
            "Open the project in Antigravity and run it."
        )
        XCTAssertEqual(spell(["TestFlight"], "It is on test-flight now."), "It is on TestFlight now.")
        XCTAssertEqual(spell(["Claude Code"], "Ask Claude-Code to fix it."), "Ask Claude Code to fix it.")
    }

    // MARK: - Separate words: only with a reason

    func testTheNameItselfNearbyIsAReason() {
        XCTAssertEqual(
            spell(["TestFlight"], "It is in TestFlight. Open test flight and check."),
            "It is in TestFlight. Open TestFlight and check."
        )
    }

    func testANameInItsOwnSpellingNearbyIsAReasonToo() {
        XCTAssertEqual(
            spell(["Antigravity", "TestFlight"], "anti-gravity builds go to test flight"),
            "Antigravity builds go to TestFlight"
        )
        // A bare number is no name, so it is no reason either.
        let text = "We made 11 test flight runs."
        XCTAssertEqual(spell(["Eleven", "TestFlight"], text), text)
    }

    func testAReasonCountsTwelveWordsEachWay() {
        XCTAssertEqual(
            spell(["TestFlight", "build"], "The build is one two three four five six seven eight nine ten test flight."),
            "The build is one two three four five six seven eight nine ten TestFlight."
        )
        let past = "The build is one two three four five six seven eight nine ten eleven test flight."
        XCTAssertEqual(spell(["TestFlight", "build"], past), past)
    }

    func testShortWordsAreNeverJoined() {
        // "to get her" has the letters of "Together", and so does a great deal
        // of ordinary speech for any name built from little words.
        let text = "I want to get her into the build."
        XCTAssertEqual(spell(["Together", "build"], text), text)
    }

    // MARK: - What is never touched

    func testAGluedWordIsNeverSplit() {
        let text = "See producthunt for the build."
        XCTAssertEqual(spell(["Product Hunt", "build"], text), text)
    }

    func testOneSpellingForTwoNamesIsDroppedRatherThanGuessed() {
        let text = "Open ai-gid for the build."
        XCTAssertEqual(spell(["AiGid", "AI gid", "build"], text), text)
    }

    func testANameWithOtherSignsIsLeftToTheExactPass() {
        let text = "Use node-js for the build."
        XCTAssertEqual(spell(["Node.js", "build"], text), text)
    }

    // MARK: - The known cost, written down

    func testAnOrdinaryPhraseBesideADictionaryWordIsRewritten() {
        // The reason check reads the words nearby, not the meaning. A real test
        // flight described next to a dictionary word is taken for the product.
        XCTAssertEqual(
            spell(["TestFlight", "build"], "After the build, the first test flight lasted nine minutes."),
            "After the build, the first TestFlight lasted nine minutes."
        )
    }

    // MARK: - In the pipeline
}

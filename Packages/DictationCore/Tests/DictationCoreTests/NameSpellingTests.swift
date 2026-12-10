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

    func testLettersSpelledOutWithHyphensBecomeTheAcronym() {
        XCTAssertEqual(spell(["MCP"], "The M-C-P server is up."), "The MCP server is up.")
    }

    func testANumberMayBeDigitsOrAWord() {
        XCTAssertEqual(spell(["ElevenLabs"], "Made with 11-labs."), "Made with ElevenLabs.")
        XCTAssertEqual(spell(["ElevenLabs"], "Made with 11labs."), "Made with ElevenLabs.")
        XCTAssertEqual(spell(["1Password"], "Open one-password."), "Open 1Password.")
    }

    func testABareNumberIsANumber() {
        let text = "The build has 11 files."
        XCTAssertEqual(spell(["Eleven", "build"], text), text)
    }

    // MARK: - Separate words: only with a reason

    func testSeparateWordsAreJoinedBesideAnotherDictionaryWord() {
        XCTAssertEqual(
            spell(["TestFlight", "build"], "Upload the new build to test flight."),
            "Upload the new build to TestFlight."
        )
        XCTAssertEqual(
            spell(["ElevenLabs", "Whisper"], "Compare Whisper with 11 labs."),
            "Compare Whisper with ElevenLabs."
        )
        XCTAssertEqual(
            spell(["ElevenLabs", "Whisper"], "Compare eleven labs with Whisper."),
            "Compare ElevenLabs with Whisper."
        )
        XCTAssertEqual(
            spell(["RedMadRobot", "pull request"], "The pull request from red mad robot is ready."),
            "The pull request from RedMadRobot is ready."
        )
    }

    func testSeparateWordsWithoutAReasonStayAsTheyWere() {
        let ordinary = "The first test flight lasted nine minutes."
        XCTAssertEqual(spell(["TestFlight", "build"], ordinary), ordinary)
        let labs = "The voice was made with 11 labs."
        XCTAssertEqual(spell(["ElevenLabs", "Whisper"], labs), labs)
    }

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

    func testCapitalsFromTheRecognizerAreAReason() {
        XCTAssertEqual(spell(["OpenRamble"], "I tried Open Ramble today."), "I tried OpenRamble today.")
        XCTAssertEqual(spell(["ElevenLabs"], "I tried 11 Labs today."), "I tried ElevenLabs today.")
        // A capital on the first word alone is how any sentence starts.
        let sentence = "Test flight went well."
        XCTAssertEqual(spell(["TestFlight"], sentence), sentence)
    }

    func testAReasonMustBeClose() {
        let far = "The build is ready and after that we all went home and slept and then the first test flight began."
        XCTAssertEqual(spell(["TestFlight", "build"], far), far)
    }

    func testShortWordsAreNeverJoined() {
        // "to get her" has the letters of "Together", and so does a great deal
        // of ordinary speech for any name built from little words.
        let text = "I want to get her into the build."
        XCTAssertEqual(spell(["Together", "build"], text), text)
    }

    func testACommaBetweenTheWordsMeansTwoPlaces() {
        let text = "The build passed the test, flight is tomorrow."
        XCTAssertEqual(spell(["TestFlight", "build"], text), text)
    }

    // MARK: - What is never touched

    func testAGluedWordIsNeverSplit() {
        let text = "See producthunt for the build."
        XCTAssertEqual(spell(["Product Hunt", "build"], text), text)
    }

    func testCaseAloneIsLeftToTheExactPass() {
        // "Swift" is in the dictionary as a written form; "swift" the adjective
        // is not a spelling of it that this pass may decide.
        let dictionary = [DictionaryReplacement(spoken: "\u{0441}\u{0432}\u{0438}\u{0444}\u{0442}", written: "Swift")]
        let text = "A swift reply came."
        XCTAssertEqual(NameSpelling.apply(dictionary, to: text, protecting: []), text)
    }

    func testAWordWithoutACapitalIsNotAName() {
        // "roll back the release" is a verb and its object, not the noun.
        let text = "We need to roll back the release."
        XCTAssertEqual(spell(["rollback", "release"], text), text)
        let hyphen = "Use the front-end build."
        XCTAssertEqual(spell(["frontend", "build"], hyphen), hyphen)
    }

    func testOneSpellingForTwoNamesIsDroppedRatherThanGuessed() {
        let text = "Open ai-gid for the build."
        XCTAssertEqual(spell(["AiGid", "AI gid", "build"], text), text)
    }

    func testAnEntryThatOptsOutOfGuessingIsNotACandidate() {
        let dictionary = [
            DictionaryReplacement(spoken: "Antigravity", written: "Antigravity", allowsPhoneticMatching: false),
        ]
        let text = "Open anti-gravity."
        XCTAssertEqual(NameSpelling.apply(dictionary, to: text, protecting: []), text)
    }

    func testANameWithOtherSignsIsLeftToTheExactPass() {
        let text = "Use node-js for the build."
        XCTAssertEqual(spell(["Node.js", "build"], text), text)
    }

    func testAPluralIsAnotherWord() {
        let text = "Two test flights reached the build."
        XCTAssertEqual(spell(["TestFlight", "build"], text), text)
    }

    func testNothingInsideAProtectedPieceIsTouched() {
        let code = "Run `cd anti-gravity` first."
        XCTAssertEqual(spell(["Antigravity"], code), code)
        let path = "Open ~/code/anti-gravity/main.py now."
        XCTAssertEqual(spell(["Antigravity"], path), path)
    }

    func testWordsAreNotJoinedAcrossAProtectedPiece() {
        let text = "The build ran test `x` flight."
        XCTAssertEqual(spell(["TestFlight", "build"], text), text)
    }

    func testAnEmptyDictionaryOrTextChangesNothing() {
        XCTAssertEqual(NameSpelling.apply([], to: "anti-gravity", protecting: []), "anti-gravity")
        XCTAssertEqual(spell(["Antigravity"], ""), "")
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

    func testThePipelineSpellsNamesAfterTheDictionary() {
        let pipeline = TextPipeline(replacements: [name("Antigravity"), name("TestFlight"), name("build")])
        XCTAssertEqual(
            pipeline.process("Open the project in anti-gravity and upload the build to test flight.").text,
            "Open the project in Antigravity and upload the build to TestFlight."
        )
        XCTAssertEqual(
            pipeline.run("Open anti-gravity.").provenance.afterDictionary,
            "Open Antigravity."
        )
    }

    func testThePipelineWithGuessingOffSpellsNothing() {
        let pipeline = TextPipeline(replacements: [name("Antigravity")], phoneticMatching: false)
        XCTAssertEqual(pipeline.process("Open anti-gravity.").text, "Open anti-gravity.")
    }

    func testAnExactRuleStillWinsFirst() {
        // What a person taught is applied before anything is guessed.
        let pipeline = TextPipeline(replacements: [
            DictionaryReplacement(spoken: "test flight", written: "TestFlight"),
        ])
        XCTAssertEqual(
            pipeline.process("The first test flight lasted nine minutes.").text,
            "The first TestFlight lasted nine minutes."
        )
    }
}

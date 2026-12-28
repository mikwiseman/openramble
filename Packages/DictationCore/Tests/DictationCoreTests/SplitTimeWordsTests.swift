import XCTest
@testable import DictationCore

/// "How may I help you to day?": the recognizer often leaves "today",
/// "tonight" and "tomorrow" in two parts.
/// The same examples are in `core/ramble-text/src/split_time.rs`.
final class SplitTimeWordsTests: XCTestCase {
    func testJoinsWhatWasSplit() {
        for (said, written) in [
            ("How may I help you to day?", "How may I help you today?"),
            ("They will call you to night.", "They will call you tonight."),
            ("Again, his birthday is to morrow it is his gift.", "Again, his birthday is tomorrow it is his gift."),
            ("They come either to day or to morrow, um, maybe.", "They come either today or tomorrow, um, maybe."),
            ("The office is closed to-day, and to-morrow too.", "The office is closed today, and tomorrow too."),
            ("What's on to-night at eight?", "What's on tonight at eight?"),
            ("I think to day we'll finish.", "I think today we'll finish."),
            ("That is to day's plan and to night’s game.", "That is today's plan and tonight’s game."),
            ("Welcome back to day, all of you.", "Welcome back today, all of you."),
            ("You want to to day.", "You want to today."),
        ] {
            XCTAssertEqual(SplitTimeWords.join(said), written)
            XCTAssertEqual(SplitTimeWords.join(written), written, "twice is the same as once")
        }
    }

    func testCapitalLettersStay() {
        for (said, written) in [
            ("To day we ship what you made.", "Today we ship what you made."),
            ("To night is the launch.", "Tonight is the launch."),
            ("Then we rest. To morrow we test.", "Then we rest. Tomorrow we test."),
            ("To-morrow they start.", "Tomorrow they start."),
            ("WE SHIP THIS TO DAY.", "WE SHIP THIS TODAY."),
        ] {
            XCTAssertEqual(SplitTimeWords.join(said), written)
        }
    }

    func testLeavesDayAndNightThatAreMeant() {
        for text in [
            "Roads are a main part of the day to day lives.",
            "This changes from day to day.",
            "The noise differs from night to night.",
            "When it comes to day to day work, they are good.",
            "Our day-to-day work and the night-to-night noise.",
            "The answer is from day four to day",
            "They went from night 1 to night.",
            "Skip to day 3 of the plan.",
            "Then we go back to day one.",
            "Switch the phone to night mode.",
            "She moved to night shift.",
            "They went to night school.",
            "They moved the patient to day surgery.",
            "He's used to day and she isn't.",
            "I'm looking forward to night and the stars.",
            "They work from morning to night.",
            "Then the light turns to night, and this gives way to day.",
            "That slow moment of transitioning to night.",
            "What you give yourself to day in and day out matters.",
            "We give our time to day and night care.",
            "They talk to Day about it.",
            "Read what To Day wrote.",
        ] {
            XCTAssertEqual(SplitTimeWords.join(text), text)
        }
    }

    func testMarksBetweenTheTwoPartsKeepThemApart() {
        for text in [
            "What do they listen to, day after day?",
            "That is what we came to. Day by day it grows.",
            "We had to, night or not, go there.",
            "They know what to. Night fell.",
            "They had to; morrow or not.",
            "This is what we came to\nday and night.",
        ] {
            XCTAssertEqual(SplitTimeWords.join(text), text)
        }
    }

    func testLeavesOtherLanguagesAndCode() {
        for text in [
            "To day jest po angielsku.",
            "Co to night znaczy?",
            "Das Lied heißt to night und ist schön.",
            "Vi ses to night i byen.",
            "Песня называется to day, она старая.",
            "Run `move to day` with this flag.",
        ] {
            XCTAssertEqual(SplitTimeWords.join(text), text)
        }
    }

    /// The person's own phrase is found as they saved it, and what it ends with
    /// is no command.
    func testASavedPhraseKeepsItsOwnToNight() {
        let shortcut = TextPipeline(
            snippets: [VoiceSnippet(trigger: "Set the display to night. Send it", expansion: "Leave in drafts")],
            allowPressReturnCommand: true, mode: .prose
        )
        let own = shortcut.process("Set the display to night. Send it.")
        XCTAssertNil(own.command)
        XCTAssertEqual(own.text, "Leave in drafts")
        let other = shortcut.process("Help the team to night. Send it.")
        XCTAssertEqual(other.command, .pressReturn)
        XCTAssertEqual(other.text, "Help the team tonight.")

        let entry = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "the to-night. Send it", written: "hold this")],
            allowPressReturnCommand: true, mode: .prose
        )
        XCTAssertNil(entry.process("Show the to-night. Send it.").command)
    }

    /// Only the phrase itself keeps its two words, whatever else is said around it.
    func testASavedSplitDayLeavesTheOthersToBeJoined() {
        func path(_ saved: KeyValuePairs<String, String>) -> TextPipeline {
            TextPipeline(
                snippets: saved.map { VoiceSnippet(trigger: $0.key, expansion: $0.value) },
                allowPressReturnCommand: true, mode: .prose
            )
        }
        let possessive = path(["That is to day's plan. Send it": "Leave in drafts"])
            .process("That is to day's plan. Send it.")
        XCTAssertNil(possessive.command)
        XCTAssertEqual(possessive.text, "Leave in drafts")

        let two = path(["I work to day": "On site", "Help the team tonight. Send it": "Leave in drafts"])
        let own = two.process("I work to day. Help the team to night. Send it.")
        XCTAssertNil(own.command)
        XCTAssertEqual(own.text, "On site. Leave in drafts.")
        let other = two.process("I work to day. Call the team to night. Send it.")
        XCTAssertEqual(other.command, .pressReturn)
        XCTAssertEqual(other.text, "On site. Call the team tonight.")
    }

    func testRunsWithTheOtherStepsAndNeverInLiteral() {
        let said = "How may I help you to day?"
        XCTAssertEqual(TextPipeline(mode: .prose).process(said).text, "How may I help you today?")
        XCTAssertEqual(TextPipeline(mode: .verbatim).process(said).text, "How may I help you today?")
        XCTAssertEqual(TextPipeline(toneProfile: .literal).process(said).text, said)
    }
}

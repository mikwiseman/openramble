import DictationCore
import XCTest

/// Half a sentence, a pause, and the sentence from its beginning: what is there stays, and only what is new goes in.
final class BegunAgainTests: XCTestCase {
    /// What stands there after the second dictation, or nil where the rule does nothing.
    private func text(_ written: String, then said: String) -> String? {
        guard let again = BegunAgain(said, after: written) else { return nil }
        return String(written.dropLast(again.erasing)) + again.rest
    }

    func testFourWordsSaidAgainStandThereOnce() {
        XCTAssertEqual(
            text("Hi Anna. I will send you the", then: "I will send you the report by Friday."),
            "Hi Anna. I will send you the report by Friday."
        )
        XCTAssertEqual(
            text("Завтра я отправлю тебе весь", then: "Я отправлю тебе весь отчёт, как обещал."),
            "Завтра я отправлю тебе весь отчёт, как обещал."
        )
        // The longest repeat counts, and what is there keeps its wording.
        XCTAssertEqual(
            text("When we go we have to go to the", then: "We have to go to The Hague"), "When we go we have to go to the Hague"
        )
    }

    /// The recognizer ends a take with a full stop wherever the person stopped.
    func testTheMarkOfTheNewTakeCounts() {
        XCTAssertEqual(
            text("This is the real medicine.", then: "This is the real medicine for the battle."),
            "This is the real medicine for the battle."
        )
        XCTAssertEqual(
            text("I will send you the report. ", then: "I will send you the report, and the numbers. "),
            "I will send you the report, and the numbers. "
        )
        let same = BegunAgain("I will send you the report. Then we talk.", after: "I will send you the report.")
        XCTAssertEqual(same, BegunAgain(rest: " Then we talk.", erasing: 0), "a mark that both have is left alone")
        XCTAssertEqual(
            BegunAgain("I will send you the report", after: "I will send you the "), BegunAgain(rest: "report", erasing: 0)
        )
    }

    func testEverythingElseGoesInWhole() {
        for (written, said) in [
            ("I will send", "I will send you the report"),
            ("I will send you", "You are right about the report"),
            // Said twice and meant, word for word. Nothing new comes after it.
            ("I will send you the report.", "I will send you the report."),
            // A list: every line begins the same way.
            ("Please check the new door.\n", "Please check the new door handle."),
            ("Please check the new door", "Please check the new\ndoor handle."),
            // Counted, not begun again.
            ("0 0 0 0", "0 0 0 0 5"),
            ("No, no, no, no", "no, no, no, no way."),
            // Ramble takes nothing away but the end of a sentence.
            ("I will send you the report 🙂", "I will send you the report by Friday"),
            ("I will send you (the report)", "I will send you the report by Friday"),
            ("", "I will send you the report"),
            ("I will send you the report", ""),
        ] {
            XCTAssertNil(BegunAgain(said, after: written), "\(written) + \(said)")
        }
    }
}

import XCTest
@testable import DictationCore

/// Parsing the final command is the most dangerous part of the pipeline.
///
/// An error in one direction eats a word from the text, in the other direction it presses Return
/// in someone else's window. The click cannot be recalled: the message will go away and the form will be sent.
/// Therefore, the command should be recognized only where the person intended it.
final class TrailingCommandEdgeCaseTests: XCTestCase {

    // MARK: - Command inside a word

    func testWordThatMerelyEndsLikeACommandIsNotACommand() {
        // “Resend” and “send” are common words. If you consider them a team,
        // the word will disappear from the text, and pressing Return will go to the application.
        for text in ["\u{043F}\u{0438}\u{0441}\u{044C}\u{043C}\u{043E} \u{043F}\u{0435}\u{0440}\u{0435}\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}", "\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{044C}\u{0442}\u{0435}", "\u{043D}\u{0430}\u{0434}\u{043E} \u{043F}\u{0435}\u{0440}\u{0435}\u{043E}\u{0442}\u{043F}\u{0440}\u{0430}\u{0432}\u{0438}\u{0442}\u{044C}"] {
            let result = TrailingCommandParser.parse(text)

            XCTAssertNil(result.command, "\u{0422}\u{0435}\u{043A}\u{0441}\u{0442}: \(text)")
            XCTAssertEqual(result.text, text)
        }
    }

    // MARK: - Register

    // MARK: - Unicode

    // MARK: - Several commands in a row

    // MARK: - Empty after the command

    // MARK: - Tail of the phrase

    // MARK: - Empty input
}

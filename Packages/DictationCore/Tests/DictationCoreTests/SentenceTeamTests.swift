import DictationCore
import Foundation
import XCTest

/// Which of the three sentences comes out. The port gave the original's text
/// (`research/sentence-team-2026-12/rule.py`) in 20,000 made-up takes on 28 December 2026.
final class SentenceTeamTests: XCTestCase {
    private func sentence(_ text: String, locked: Double? = -3, open: Double? = -3, word: Double = -0.2) -> SentenceTeam.Sentence {
        let count = text.split(separator: " ").count
        return .init(text, locked: text.isEmpty ? nil : locked, open: text.isEmpty ? nil : open,
                     english: text.isEmpty ? [] : Array(repeating: word, count: count + 1))
    }

    private func chosen(
        _ locked: SentenceTeam.Sentence, _ english: SentenceTeam.Sentence, _ open: SentenceTeam.Sentence, likeness: Double = 0.35
    ) -> String {
        SentenceTeam.choose(.init(locked: locked, english: english, open: open, likeness: likeness))
    }

    func testTheSameWordsAreWrittenAsTheEnglishModelWritesThem() {
        XCTAssertEqual(
            chosen(sentence("tovi peka 25 davo"), sentence("Tovi peka twenty-five davo."), sentence("")),
            "Tovi peka twenty-five davo."
        )
        XCTAssertTrue(SentenceTeam.same("Tovi, peka 25", "um tovi peka twenty five."))
        XCTAssertFalse(SentenceTeam.same("", ""), "nothing isn't a sentence")
    }

    func testNearlyTheSameIsTheEnglishModels() {
        let text = chosen(
            sentence("tovi beka davo luma", locked: -5), sentence("tovi peka davo luma", locked: -6), sentence("tovi beka davo")
        )
        XCTAssertEqual(text, "tovi peka davo luma")
    }

    /// The English model likes to leave out small words. The Lock heard them.
    func testAWordThatTheLockIsSureOfStays() {
        let text = chosen(
            sentence("tovi peka ve davo luma keri", locked: -2), sentence("tovi peka davo luma keri", locked: -9), sentence("")
        )
        XCTAssertEqual(text, "tovi peka ve davo luma keri")
    }

    /// Beside colleagues the English model writes down whoever is loudest.
    func testAColleaguesSentenceStaysOut() {
        let text = chosen(
            sentence("tovi peka davo", locked: -1), sentence("nalu veko bivo ranu sako", locked: -60, open: -2),
            sentence("nalu veko bivo ranu", locked: -50, open: -1), likeness: 0.2
        )
        XCTAssertEqual(text, "tovi peka davo")
    }

    func testWhereTheLockHeardNothingTheVoiceDecides() {
        let english = sentence("tovi peka davo", locked: -20), open = sentence("tovi peka luma", locked: -15)
        XCTAssertEqual(chosen(sentence(""), english, open, likeness: 0.3), "tovi peka davo", "it is the person's")
        XCTAssertEqual(chosen(sentence(""), english, open, likeness: 0.14), "", "it is somebody else")
        XCTAssertEqual(chosen(sentence(""), sentence(""), sentence(""), likeness: 0.5), "", "nobody said anything")
    }

    /// The ear without the Lock helps out where the one with it is only guessing.
    func testTheEarWithoutTheLockCanWin() {
        let guess = sentence("ve mi loru", locked: -9, open: -20, word: -5)
        let heard = sentence("tovi mi loru davo luma", locked: -9.5, open: -2)
        XCTAssertEqual(chosen(guess, sentence("sako rovi nalu dema", locked: -30), heard), "tovi mi loru davo luma")
    }

    func testWhoGaveNoAnswerDecidesNothing() {
        let mute = { (text: String) in SentenceTeam.Sentence(text, locked: nil, open: nil, english: []) }
        XCTAssertEqual(chosen(mute("tovi peka davo"), mute("nalu veko"), mute("bivo ranu")), "")
    }

    func testSmallLettersAndNoMarks() {
        XCTAssertEqual(SentenceTeam.plain("Tovi’s full-time peka, 25%."), "tovi's full time peka 25")
        XCTAssertEqual(SentenceTeam.plain(" …"), "")
    }
}

import DictationCore
import Foundation
import XCTest

/// Whose sentence comes out where the camera saw the person whisper. The port chose
/// like the original (`research/sentence-team-2026-12/lips_rule.py`) in the 303
/// practice takes and in 20,000 made-up ones on 28 December 2026.
final class LipTeamTests: XCTestCase {
    private func sentence(_ text: String, lips: Double = -1, english: Double = -0.5) -> LipTeam.Sentence {
        let count = text.isEmpty ? 0 : text.split(separator: " ").count + 1
        return .init(text, lips: Array(repeating: lips, count: count), english: Array(repeating: english, count: count))
    }

    private func chosen(
        _ locked: LipTeam.Sentence, _ english: LipTeam.Sentence, _ lips: LipTeam.Sentence, likeness: Double = 0.35
    ) -> LipTeam.Side? {
        LipTeam.choose(locked: locked, english: english, lips: lips, likeness: likeness)
    }

    func testWhatTheEarsHearAndTheLipsBearOutStands() {
        let side = chosen(
            sentence("tovi beka davo luma", lips: -1.5, english: -2), sentence("tovi peka davo luma", lips: -0.8),
            sentence("tovi pega davo lumo", lips: -0.7, english: -4)
        )
        XCTAssertEqual(side, .english)
    }

    /// Beside colleagues the ears may both have somebody else's sentence.
    func testTheLipsLeadWhereTheEarsFollowSomebodyElse() {
        let side = chosen(
            sentence("nalu veko", lips: -6), sentence("nalu veko bivo ranu sako", lips: -7), sentence("tovi peka davo", lips: -0.3),
            likeness: 0.15
        )
        XCTAssertEqual(side, .lips)
    }

    func testLipsThatGoRoundInCirclesAreNotBelieved() {
        let ears = sentence("tovi peka davo luma keri", lips: -2.5)
        XCTAssertEqual(
            chosen(ears, ears, sentence("davo davo davo davo davo davo", lips: -0.2, english: -3)), .english
        )
    }

    func testAnEmptySentenceIsNeverChosen() {
        XCTAssertEqual(chosen(sentence(""), sentence(""), sentence("tovi peka")), .lips)
        XCTAssertNil(chosen(sentence(""), sentence(""), sentence("")))
    }

    /// Nobody could say how likely a sentence is, so it costs as much as a bad one.
    func testWhereNobodyCanTellNothingBreaks() {
        let mute = LipTeam.Sentence("tovi peka", lips: [], english: [])
        XCTAssertEqual(chosen(mute, sentence("tovi peka davo"), sentence("tovi peka davo")), .english)
        XCTAssertNotNil(chosen(mute, mute, mute))
    }
}

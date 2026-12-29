@testable import DictationCore
import Foundation
import XCTest

/// Whose sentence comes out where the camera saw the person whisper. The port chose
/// like the original in the 303 practice takes and in 20,000 made-up ones on 28 December
/// 2026, with three sentences (`research/lip-team-2026-12/rule.py`) and with
/// four, except where a sentence is nothing but "um".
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

    /// Beside a loud colleague the reading that follows the person's voice has their words.
    func testTheReadingThatFollowsTheVoiceIsOnTheTable() {
        let colleague = sentence("nalu veko bivo ranu", lips: -7), own = sentence("tovi peka davo", lips: -0.6)
        let lips = sentence("tovi pega davo", lips: -0.4, english: -5)
        XCTAssertEqual(LipTeam.choose(locked: colleague, english: colleague, lips: lips, following: own, likeness: 0.1), .following)
        XCTAssertEqual(
            LipTeam.choose(locked: own, english: own, lips: own, following: own, likeness: 0.4), .english, "all say the same"
        )
        XCTAssertEqual(
            LipTeam.choose(locked: sentence(""), english: sentence(""), lips: lips, following: sentence(""), likeness: 0), .lips
        )
    }

    /// The free reading is sure of a colleague's sentence, and neither of those that listen for the person heard it.
    func testASentenceThatNobodyHeardFromThePersonIsNotOnTheTable() {
        let colleague = sentence("nalu veko bivo ranu", lips: -1, english: -0.01)
        let own = sentence("tovi peka davo luma", lips: -1.2, english: -4)
        for locked in ["tovi beka tavo", ""] {
            XCTAssertEqual(
                LipTeam.choose(
                    locked: sentence(locked, lips: -3, english: -5), english: colleague, lips: sentence("pavi seka", lips: -1, english: -7),
                    following: own, likeness: 0.3
                ), .following
            )
        }
        // Where nobody heard anything else it may be theirs.
        XCTAssertEqual(
            LipTeam.choose(
                locked: sentence(""), english: colleague, lips: sentence("nalu peko bivo", english: -6), following: sentence(""), likeness: 0.3
            ), .english
        )
    }

    /// Once in a while they write one word over and over, and are sure of it.
    func testLipsInCirclesAreNotOnTheTableEither() {
        let circles = sentence("davo davo davo davo davo davo davo", lips: -0.1, english: -0.5)
        let ears = sentence("pavi seka mino", lips: -9, english: -9)
        XCTAssertEqual(
            LipTeam.choose(locked: sentence(""), english: ears, lips: circles, following: ears, likeness: 0), .english
        )
        XCTAssertEqual(
            LipTeam.choose(locked: sentence(""), english: sentence(""), lips: circles, following: sentence(""), likeness: 0), .lips,
            "nobody has another one"
        )
    }

    /// Where the two sides are level, the ears have it.
    func testTheLipsHaveToKnowItClearlyBetter() {
        let ears = sentence("tovi peka davo luma", lips: -1.6)
        func choice(_ lips: Double) -> LipTeam.Side? {
            LipTeam.choose(
                locked: ears, english: ears, lips: sentence("tovi peka gavo lemi", lips: lips, english: -1), following: ears, likeness: 0.3
            )
        }
        XCTAssertEqual(choice(-0.2), .lips)
        XCTAssertEqual(choice(-0.3), .english, "a tenth is not enough")
    }

    /// Without the lips: whose words they are knows the one, how they are written the other.
    func testWhoWritesBesideOthersWithoutTheLips() {
        let heard = { LipTeam.heardBesideOthers(locked: $0, english: $1, following: $2) }
        XCTAssertEqual(heard("tovi beka", "Tovi peka davo luma.", "tovi peka davo lumo"), .english, "one word of four")
        XCTAssertEqual(heard("tovi beka", "nalu veko bivo ranu", "tovi peka davo lumo"), .following)
        XCTAssertEqual(heard("", "nalu veko bivo ranu", "tovi peka davo"), .following)
        XCTAssertEqual(heard("tovi beka davo luma keri", "nalu veko", "tovi peka"), .locked, "more than half is lost")
        XCTAssertEqual(heard("tovi beka", "nalu veko", ""), .locked)
        XCTAssertFalse(LipTeam.isNearly("", ""))
        XCTAssertFalse(LipTeam.isNearly("tovi", "tovi peka davo luma"))
    }

    /// Nobody taught a voice: the free reading has everybody in it who was heard.
    func testWhoWritesBesideOthersForSomebodyNew() {
        let heard = { LipTeam.heardFromSomebodyNew(free: $0, following: $1) }
        let own = "tovi peka davo lumo keri", colleague = " nalu veko bivo ranu sipa"
        XCTAssertEqual(heard("Tovi peka davo luma keri.", own), .english, "one word of five")
        XCTAssertEqual(heard(own + colleague, own), .following)
        XCTAssertEqual(heard(own + colleague + colleague + colleague, own), .following, "three colleagues")
        XCTAssertEqual(heard(own + colleague + colleague + colleague + colleague, own), .locked, "hardly anything is left")
        XCTAssertEqual(heard("tovi peka davo lumo keri", "tovi peka"), .locked, "a short sentence would lose three words")
        XCTAssertEqual(heard("tovi peka davo nalu", "sipa bivo"), .following)
        XCTAssertEqual(heard(own, ""), .locked)
    }

    /// Nobody could say how likely a sentence is, so it costs as much as a bad one.
    func testWhereNobodyCanTellNothingBreaks() {
        let mute = LipTeam.Sentence("tovi peka", lips: [], english: [])
        XCTAssertEqual(chosen(mute, sentence("tovi peka davo"), sentence("tovi peka davo")), .english)
        XCTAssertNotNil(chosen(mute, mute, mute))
    }
}

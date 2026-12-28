@testable import DictationCore
import Foundation
import XCTest

/// When the lips are believed where nobody heard the same.
final class KnownMouthTests: XCTestCase {
    private let mouth = KnownMouth()
    private let start = ContinuousClock.now

    private func mayCount(
        _ lips: String, locked: String = "", english: String = "", following: String? = nil, likeness: Double = 0.1,
        after seconds: Int = 0
    ) -> Bool {
        mouth.mayCount(
            lips: lips, locked: locked, english: english, following: following, likeness: likeness, now: start + .seconds(seconds)
        )
    }

    func testAMouthIsBelievedOnceItSaidWhatTheEarsHeard() {
        XCTAssertFalse(mayCount("tovi peka davo luma", locked: "bin ruga"))
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "Tovi beka davo luma."))
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "bin ruga", after: 60))
        XCTAssertTrue(mayCount("nalu veko bivo", after: 599), "also where they heard nothing")
        XCTAssertFalse(mayCount("nalu veko bivo", after: 601))
    }

    /// The English model also writes what the colleague in the picture says.
    func testOnlyVoiceLockVouches() {
        XCTAssertFalse(mayCount("tovi peka davo luma", english: "tovi peka davo luma"))
        XCTAssertFalse(mouth.isKnown(now: start))
    }

    /// It vouches where it follows the person's voice.
    func testTheEnglishModelVouchesOnceItFollowsTheVoice() {
        XCTAssertTrue(mayCount("tovi peka davo luma", english: "nalu veko", following: "tovi beka davo luma"))
        XCTAssertTrue(mayCount("bivo ranu sako keri", english: "nalu veko", following: "", after: 60))
    }

    /// The camera looks at a colleague who is heard, and not heard as soon as somebody
    /// follows the person's voice.
    func testAColleaguesLipsAreNotBelieved() {
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "tovi peka davo luma"))
        XCTAssertFalse(mayCount("nalu veko bivo ranu", english: "nalu veko bivo ranu", following: "tovi peka"))
        XCTAssertTrue(mayCount("bivo ranu sako keri", english: "nalu veko", following: "tovi peka"), "the next take")
    }

    /// Covered lips say nothing, also nothing against the person.
    func testLipsThatSayNothingTakeNothingBack() {
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "tovi peka davo luma"))
        _ = mayCount("", locked: "send the new files", english: "send the new file", likeness: 0.4)
        XCTAssertTrue(mouth.isKnown(now: start))
    }

    func testSomebodyElseSatDown() {
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "tovi peka davo luma"))
        XCTAssertFalse(mayCount("nalu veko bivo ranu", locked: "send the new files", english: "send the new file", likeness: 0.4))
        XCTAssertFalse(mayCount("nalu veko bivo ranu"))
    }

    /// Beside loud colleagues both ears can agree on somebody else's words.
    func testAStrangersVoiceSaysNothingAgainstTheMouth() {
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "tovi peka davo luma"))
        XCTAssertTrue(mayCount("nalu veko bivo ranu", locked: "send the new files", english: "send the new file", likeness: 0.1))
    }

    func testOneShortWordProvesOnlyItself() {
        XCTAssertTrue(mayCount("tovi", locked: "tovi"))
        XCTAssertFalse(mayCount("nalu veko bivo ranu"))
        XCTAssertFalse(mayCount("", locked: "tovi peka"))
    }

    /// Spoken aloud there is one text. Without Voice Lock it may be a colleague's,
    /// so it can't make a mouth known.
    func testWithoutVoiceLockAgreeingCountsForThisTakeOnly() {
        XCTAssertTrue(mouth.mayCount(lips: "tovi peka davo luma", heard: "tovi beka davo luma", throughLock: false))
        XCTAssertFalse(mouth.mayCount(lips: "nalu veko bivo ranu", heard: "send the new files", throughLock: false))
        XCTAssertTrue(mouth.mayCount(lips: "tovi peka davo luma", heard: "tovi beka davo luma", throughLock: true))
        XCTAssertTrue(mouth.mayCount(lips: "nalu veko bivo ranu", heard: "send the new files", throughLock: true))
    }
}

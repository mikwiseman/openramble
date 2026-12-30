@testable import DictationCore
import Foundation
import XCTest

/// When the lips are believed where nobody heard the same.
final class KnownMouthTests: XCTestCase {
    private let mouth = KnownMouth()
    private let start = ContinuousClock.now

    private func mayCount(
        _ lips: String, locked: String = "", english: String = "", following: String? = nil, likeness: Double = 0.1,
        sureness: Double = -.infinity, after seconds: Int = 0
    ) -> Bool {
        mouth.mayCount(
            lips: lips, locked: locked, english: english, following: following, likeness: likeness, sureness: sureness,
            now: start + .seconds(seconds)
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

    /// Beside loud colleagues the ears are too unsure to say that somebody else sits there. But lips that are sure of
    /// themselves and fit no word of any ear, twice in a row, are rarely the person's: from then on they have to fit.
    func testSureLipsThatFitNothingTwiceHaveToFitAgain() {
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "tovi peka davo luma"))
        let heard = "send the new files"
        for _ in 0..<2 { XCTAssertTrue(mayCount("bivo ruka kopa dalu", locked: heard, sureness: -0.2), "that can be chance") }
        for _ in 0..<3 { XCTAssertFalse(mayCount("bivo ruka kopa dalu", locked: heard, sureness: -0.2)) }
        XCTAssertFalse(mayCount("bivo ruka kopa dalu", sureness: -0.2), "also where nobody heard a word")
        XCTAssertTrue(mouth.isKnown(now: start), "nothing is forgotten")
        // A third of the letters lets this take in, and half of them end the doubt.
        XCTAssertTrue(mayCount("bivo ruka kopa dalu", english: "bivo ruga ten miles", sureness: -0.2))
        XCTAssertFalse(mayCount("bivo ruka kopa dalu", locked: heard, sureness: -0.2))
        XCTAssertFalse(mayCount("bivo ruka kopa dalu", english: "bivo ruka kopa dalu", following: heard, sureness: -0.2), "the colleague's")
        XCTAssertFalse(mayCount("bivo ruka kopa dalu", locked: heard, sureness: -0.2))
        XCTAssertTrue(mayCount("bivo ruka kopa dalu", locked: "bivo ruka kopa", sureness: -0.2))
        XCTAssertTrue(mayCount("bivo ruka kopa dalu", locked: heard, sureness: -0.2), "and it is believed as before")
    }

    func testLipsThatGuessAndEarsThatHearNothingDoubtNoMouth() {
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "tovi peka davo luma"))
        for _ in 0..<4 {
            XCTAssertTrue(mayCount("bivo ruka kopa dalu", locked: "send the new files", sureness: -0.5))
            XCTAssertTrue(mayCount("bivo ruka kopa dalu", sureness: -0.2))
            XCTAssertTrue(mayCount("bivo", locked: "send the new files", sureness: -0.2), "a short word")
        }
    }

    /// What was in doubt is over once the lips said a line that the person read.
    func testAReadLineEndsTheDoubt() {
        XCTAssertTrue(mayCount("tovi peka davo luma", locked: "tovi peka davo luma"))
        for _ in 0..<3 { _ = mayCount("bivo ruka kopa dalu", locked: "send the new files", sureness: -0.2) }
        mouth.meet(now: start)
        XCTAssertTrue(mayCount("bivo ruka kopa dalu", locked: "send the new files", sureness: -0.2))
    }

    func testOneShortWordProvesOnlyItself() {
        XCTAssertTrue(mayCount("tovi", locked: "tovi"))
        XCTAssertFalse(mayCount("nalu veko bivo ranu"))
        XCTAssertFalse(mayCount("", locked: "tovi peka"))
    }

    // MARK: - For good

    private final class Kept: @unchecked Sendable { var words: [Bool] = [] }

    /// A take on which both ears agree, typed for its voice where nobody doubts it.
    private func sure(_ mouth: KnownMouth, _ lips: String, isAccepted: Bool = true, after seconds: Int = 0) -> Bool {
        let locked = "send the new files today", english = "send the new file today", now = start + .seconds(seconds)
        let counts = mouth.mayCount(lips: lips, locked: locked, english: english, likeness: 0.4, now: now)
        let proof = KnownMouth.Evidence(lips: lips, locked: locked, english: english, following: nil, likeness: 0.4).proof(typed: locked)
        if let proof, isAccepted { mouth.accept(proof, now: now) }
        return counts
    }

    /// What a take shows. The voice has to be a little like the person's, and the lips have to
    /// say more than a word that fits by chance.
    func testWhatATakeShowsAboutTheMouth() {
        func proof(
            _ lips: String, _ locked: String, _ english: String, _ following: String? = nil, _ likeness: Double = 0.4,
            typed: String? = nil
        ) -> KnownMouth.Proof? {
            KnownMouth.Evidence(lips: lips, locked: locked, english: english, following: following, likeness: likeness)
                .proof(typed: typed ?? lips)
        }
        let said = "tovi peka davo luma"
        XCTAssertEqual(proof(said, said, said), .forGood)
        XCTAssertEqual(proof(said, said, "nalu veko"), .forAWhile, "only one ear")
        XCTAssertEqual(proof(said, "", "nalu veko", said), .forAWhile, "whoever follows the voice")
        XCTAssertNil(proof(said, "", said), "anybody's words")
        XCTAssertNil(proof(said, said, said, said, 0.24), "somebody else's voice")
        XCTAssertNil(proof("nalu veko bivo", said, said))
        XCTAssertNil(proof("tovi", "tovi", "tovi"))
        XCTAssertNil(proof(said, said, said, typed: "Nalu veko bivo."), "other words went in")
    }

    /// Agreeing makes nobody the person. A take of theirs does, for a while.
    func testAMouthIsThePersonsOnceTheVoiceWasAccepted() {
        let said = "tovi peka davo luma"
        XCTAssertTrue(mayCount(said, locked: said, likeness: 0.4))
        XCTAssertTrue(mouth.isKnown(now: start))
        XCTAssertFalse(mouth.isThePersons(now: start))
        mouth.accept(.forAWhile, now: start)
        XCTAssertTrue(mouth.isThePersons(now: start + .seconds(599)))
        XCTAssertFalse(mouth.isThePersons(now: start + .seconds(601)))
        XCTAssertTrue(mouth.forPractice().isThePersons(now: start))
        XCTAssertFalse(mayCount("nalu veko bivo ranu", locked: "send the new files", english: "send the new file", likeness: 0.4))
        XCTAssertFalse(mouth.isThePersons(now: start), "somebody else sat down")
    }

    /// The words that anybody hears in the room, on the lips that the camera sees, in a voice
    /// that isn't the person's: that is somebody else, whoever sat there before.
    func testAKnownMouthVouchesForNoOtherVoice() {
        let said = "tovi peka davo luma"
        for (english, likeness, vouches) in [(said, 0.4, true), (said, 0.1, false), ("nalu veko bivo", 0.1, true)] {
            XCTAssertEqual(mouth.vouches(
                for: said, lips: said, locked: said, english: english, following: said, likeness: likeness
            ), vouches, "\(english) \(likeness)")
        }
    }

    /// One sure whisper is enough, and the app hears of it once.
    func testAMouthIsKnownForGoodWhereBothEarsAreSure() {
        let kept = Kept(), mouth = KnownMouth { kept.words.append($0) }
        XCTAssertTrue(sure(mouth, "send a new file today"))
        XCTAssertTrue(sure(mouth, "send the new pile today", after: 1))
        XCTAssertEqual(kept.words, [true])
        XCTAssertTrue(mouth.isKnown(now: start + .seconds(100_000)))
        let later = KnownMouth(isKnownForGood: true)
        XCTAssertTrue(later.mayCount(lips: "nalu veko bivo", locked: "", english: "", likeness: 0.1))
        XCTAssertFalse(later.mayCount(lips: "nalu veko bivo ranu", heard: "send it", throughLock: true), "whispers only")
    }

    func testWhatOneEarHeardIsForgottenAfterAWhile() {
        let kept = Kept(), mouth = KnownMouth { kept.words.append($0) }
        XCTAssertTrue(mouth.mayCount(lips: "tovi peka davo", locked: "tovi peka davo", english: "nalu", likeness: 0.4, now: start))
        mouth.accept(.forAWhile, now: start)
        XCTAssertFalse(mouth.isKnown(now: start + .seconds(601)))
        XCTAssertEqual(kept.words, [])
    }

    /// Lips are misread now and then: once is no proof that somebody else sits there.
    func testTwoSureTakesInARowTakeItBack() {
        let kept = Kept(), mouth = KnownMouth(isKnownForGood: true) { kept.words.append($0) }
        XCTAssertFalse(sure(mouth, "nalu veko bivo ranu"), "this take is the ears'")
        XCTAssertTrue(mouth.isKnown(now: start))
        XCTAssertTrue(sure(mouth, "send a new file today"))
        XCTAssertFalse(sure(mouth, "nalu veko bivo ranu"))
        XCTAssertEqual(kept.words, [])
        XCTAssertFalse(sure(mouth, "bivo ranu sako keri"))
        XCTAssertFalse(mouth.isKnown(now: start))
        XCTAssertEqual(kept.words, [false])
    }

    /// Beside a loud colleague the free English reading writes them, and the one that follows
    /// the voice hears the same as Voice Lock. Lips that say something else are the colleague's.
    func testTwoReadingsThatFollowTheVoiceTakeItBackToo() {
        let kept = Kept(), mouth = KnownMouth(isKnownForGood: true) { kept.words.append($0) }
        for _ in 0..<2 {
            XCTAssertFalse(mouth.mayCount(
                lips: "nalu veko bivo ranu", locked: "send the new files today", english: "nalu veko bivo ranu",
                following: "send the new file today", likeness: 0.4, now: start
            ))
        }
        XCTAssertEqual(kept.words, [false])
    }

    /// A whisper that waits for a click proves nothing for good.
    func testADoubtfulWhisperIsNotRemembered() {
        let kept = Kept(), mouth = KnownMouth { kept.words.append($0) }
        XCTAssertTrue(sure(mouth, "send a new file today", isAccepted: false))
        XCTAssertFalse(mouth.isKnown(now: start + .seconds(601)))
        XCTAssertEqual(kept.words, [])
    }

    /// Too soft for whoever follows a voice, and still the person's.
    func testASoftVoiceIsNoColleague() {
        for (likeness, isBelieved) in [(0.3, true), (0.1, false)] {
            let mouth = KnownMouth(isKnownForGood: true)
            XCTAssertEqual(mouth.mayCount(
                lips: "nalu veko bivo ranu", locked: "", english: "nalu veko bivo ranu", following: "", likeness: likeness
            ), isBelieved)
        }
    }

    func testATakeFromBeforeCantUndoForgetting() {
        let kept = Kept(), takes = LipTakeCoordinator(knowsMouth: true) { kept.words.append($0) }
        let running = takes.mouth
        takes.forgetMouth()
        XCTAssertFalse(sure(running, "send a new file today"))
        XCTAssertFalse(running.mayCount(lips: "tovi peka davo", heard: "tovi peka davo", throughLock: true))
        XCTAssertFalse(takes.remembersMouth)
        XCTAssertEqual(kept.words, [false])
        XCTAssertTrue(sure(takes.mouth, "send a new file today"), "the next take proves it anew")
        XCTAssertTrue(takes.remembersMouth)
        XCTAssertEqual(kept.words, [false, true])
    }

    /// Its film was taken before, and is looked at only afterwards.
    func testATakeFilmedBeforeForgettingShowsTheOldMouth() {
        let takes = LipTakeCoordinator(knowsMouth: true)
        let first = DictationSessionID(), second = DictationSessionID()
        let before = takes.beginTake(sessionID: first)
        takes.setPractice(first, isForThePad: true)
        takes.forgetMouth()
        let after = takes.beginTake(sessionID: second)
        XCTAssertFalse(takes.mouth(for: first, take: before).mayCount(lips: "tovi peka davo", heard: "tovi peka davo", throughLock: true))
        XCTAssertTrue(takes.mouth(for: second, take: after).mayCount(lips: "tovi peka davo", heard: "tovi peka davo", throughLock: true))
    }

    func testForgetIsForgetting() {
        let kept = Kept(), mouth = LipTakeCoordinator(knowsMouth: true) { kept.words.append($0) }
        mouth.forgetMouth()
        XCTAssertFalse(mouth.mouth.isKnown())
        XCTAssertEqual(kept.words, [false])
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

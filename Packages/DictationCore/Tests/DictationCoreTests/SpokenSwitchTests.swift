import XCTest
@testable import DictationCore

/// What counts as a sentence for Ramble itself, and what stays dictation.
final class SpokenSwitchTests: XCTestCase {
    private func check(_ sentences: [String], _ meaning: SpokenSwitch?, line: UInt = #line) {
        for sentence in sentences {
            XCTAssertEqual(SpokenSwitch.asked(in: sentence), meaning, sentence, line: line)
        }
    }

    func testTheSentencesThatTheAppProposes() {
        check(["Ramble, only me."], .onlyMe)
        check(["Ramble, everyone."], .everyone)
        check(["Ramble, read my lips."], .readLips)
        check(["Ramble, lips off."], .lipsOff)
    }

    func testOtherWaysToSayThem() {
        check([
            "Ramble, just me.", "Ramble, only my voice", "Ramble, listen only to me.", "Ramble, only me on.",
            "Ramble, turn on only me.", "Ramble, turn only me on.",
        ], .onlyMe)
        check([
            "Ramble, everybody.", "Ramble, everyone here.", "Ramble, listen to everyone.", "Ramble, only me off.",
            "Ramble, turn off only me.", "Ramble, not only me.",
        ], .everyone)
        check([
            "Ramble, read lips.", "Ramble, lips on.", "Ramble, turn on read my lips.", "Ramble, turn on lips.",
            "Ramble, turn on lip-reading.", "Ramble, turn the camera on.",
        ], .readLips)
        check([
            "Ramble, stop reading my lips.", "Ramble, don't read my lips.", "Ramble, don’t read my lips.",
            "Ramble, read my lips off.", "Ramble, turn off lips.", "Ramble, camera off.",
        ], .lipsOff)
    }

    func testInRussian() {
        check([
            "Рэмбл, только я.", "Рембл, только меня.", "Рамбл, слушай только меня.", "Рэмбл, включи только я.",
            "Рэмбл, только мой голос.", "Рэмбл, онли ми.", "Ramble, только я.",
        ], .onlyMe)
        check([
            "Рэмбл, все.", "Рэмбл, все рядом.", "Рэмбл, слушай всех.", "Рэмбл, только я выключи.", "Рэмбл, не только меня.",
        ], .everyone)
        check([
            "Рэмбл, читай по губам.", "Рэмбл, читай губы.", "Рэмбл, включи губы.", "Рэмбл, включи чтение по губам.",
        ], .readLips)
        check([
            "Рэмбл, не читай по губам.", "Рэмбл, губы выключи.", "Рэмбл, выключи губы.", "Рэмбл, выключи камеру.",
            "Рэмбл, перестань читать по губам.",
        ], .lipsOff)
    }

    /// "Рэмбл, всё" is said by somebody who is done.
    func testDoneIsNotEverybody() {
        check(["Рэмбл, всё.", "Рэмбл, ВСЁ!"], nil)
    }

    func testCaseMarksGreetingsAndCourtesyDoNotCount() {
        check([
            "ramble only me", "RAMBLE! ONLY ME!", "Ramble. Only me.", "Ramble: only — me", " Ramble,\nonly me… ",
            "Hey Ramble, only me.", "OK, Ramble, only me, please.", "Ramble, please, only me.", "Um, Ramble, only me.",
            "Эй, Рэмбл, только я, пожалуйста.", "Привет, Рэмбл! Только я.",
        ], .onlyMe)
    }

    func testTheNameIsWrittenInManyWays() {
        for name in [
            "Ramble", "Rambl", "Rambo", "Rambel", "Rambol", "Remble", "Ram bull", "Ram ball",
            "Рэмбл", "Рембл", "Рамбл", "Рембла", "Рэмбле", "Рембль", "Рэм бл", "Рэмбо",
        ] {
            check(["\(name), only me.", "\(name), только я."], .onlyMe)
        }
    }

    func testWithoutTheNameItIsDictation() {
        check(["Only me.", "Everyone.", "Read my lips.", "Lips off.", "Только я.", "Все.", "Читай по губам.", "Hey, only me."], nil)
    }

    /// A word that somebody could mean is never the name. They would lose the whole take.
    func testWordsThatOnlySoundLikeTheNameAreDictation() {
        for word in [
            "Amble", "Rumble", "Gamble", "Bramble", "Rambled", "Rambler", "Rambles", "Rambling", "Rambla", "Rabble",
            "Grumble", "Scramble", "Humble", "Tremble", "Trample", "Campbell", "Ramp", "Ram", "Marble", "Рамблер", "Рамп",
        ] {
            check(["\(word), everyone!", "\(word), only me."], nil)
        }
        check([
            "I ramble, everyone.", "I ramble, only me.", "A ramble, everyone.", "Ramble on, everyone.",
            "Amble, everybody, please.", "We ramble, everyone.", "Ramble I, everyone.",
        ], nil)
    }

    func testAnythingMoreIsDictation() {
        check([
            "Ramble, everyone loves it.", "Ramble, only me and two flat whites.", "Tell Ramble, only me.",
            "Ramble only me is a switch.", "Ramble.", "Ramble, please.", "Hey Ramble.", "", " ", "...",
            "Ramble, only me. Ramble, everyone.", "Ramble, only.", "Ramble, lips.", "Рэмбл, все это любят.",
            "Scramble, only me.", "Example, only me.", "Table, everyone.", "People, everyone.", "Рамблер, только я.",
            "Say Ramble, everyone.", "Ramble the only me",
        ], nil)
    }

    func testWhatIsQuotedIsNotAsked() {
        check([
            "“Ramble, only me.”", "\"Ramble, only me.\"", "«Рэмбл, только я»", "Ramble, “only me”.", "`Ramble, only me`",
            "'Ramble, only me'",
        ], nil)
    }

    func testALongTakeIsNeverOne() {
        check([String(repeating: "Ramble, only me. ", count: 200)], nil)
        XCTAssertNil(SpokenSwitch.asked(in: "Ramble, only me" + String(repeating: ".", count: SpokenSwitch.longest)))
    }

    /// Every language says it in its own words, and the English ones go on.
    func testTheAppsOwnSentences() {
        let german: [SpokenSwitch: [String]] = [
            .onlyMe: ["nur ich"], .everyone: ["alle"], .readLips: ["lies von den Lippen"], .lipsOff: ["Lippen aus"],
        ]
        XCTAssertEqual(SpokenSwitch.asked(in: "Ramble, nur ich.", sayings: german), .onlyMe)
        XCTAssertEqual(SpokenSwitch.asked(in: "Ramble, alle!", sayings: german), .everyone)
        XCTAssertEqual(SpokenSwitch.asked(in: "Ramble, lies von den Lippen, please.", sayings: german), .readLips)
        XCTAssertEqual(SpokenSwitch.asked(in: "Hey Ramble, Lippen aus.", sayings: german), .lipsOff)
        XCTAssertEqual(SpokenSwitch.asked(in: "Ramble, only me.", sayings: german), .onlyMe)
        XCTAssertNil(SpokenSwitch.asked(in: "Ramble, alle kommen.", sayings: german))
        XCTAssertNil(SpokenSwitch.asked(in: "Ramble, nur ich."))
        let accents: [SpokenSwitch: [String]] = [.onlyMe: ["sólo yo"], .everyone: ["רק אני"], .lipsOff: ["", "…"]]
        XCTAssertEqual(SpokenSwitch.asked(in: "Ramble, solo yo", sayings: accents), .onlyMe)
        XCTAssertEqual(SpokenSwitch.asked(in: "Ramble, רק אני.", sayings: accents), .everyone)
        XCTAssertEqual(SpokenSwitch.asked(in: "\u{200F}Ramble, רק אני.", sayings: accents), .everyone, "as the app writes it")
        XCTAssertNil(SpokenSwitch.asked(in: "Ramble.", sayings: accents))
        XCTAssertNil(SpokenSwitch.asked(in: "Ramble, please.", sayings: accents))
    }

    func testTwoWaysOfEachSwitch() {
        for one in SpokenSwitch.allCases {
            XCTAssertNotEqual(one.isOn, one.opposite.isOn)
            XCTAssertEqual(one.opposite.opposite, one)
        }
        XCTAssertEqual(SpokenSwitch.onlyMe.opposite, .everyone)
        XCTAssertTrue(SpokenSwitch.readLips.isOn)
    }
}

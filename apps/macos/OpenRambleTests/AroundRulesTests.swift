import XCTest

/// The walk around Ramble: what comes next, and which words the wind takes.
final class AroundRulesTests: XCTestCase {
    /// A Mac on which everything is here.
    private let ready = AroundFacts(
        hearsYou: true, typesForYou: true, knowsTheWords: true, knowsYourVoice: false,
        canLearnYourVoice: true, hasCafe: true, canWhisper: true, readsLips: false, followsYou: true
    )

    private func walk(_ facts: AroundFacts, toTheLesson: Bool = false) -> [AroundScene] {
        var walk = AroundWalk()
        var scenes = [walk.scene]
        while walk.scene != .done, scenes.count < 20 {
            walk.goOn(facts, toTheLesson: toTheLesson)
            scenes.append(walk.scene)
        }
        return scenes
    }

    func testEverythingIsHereAndTheVoiceIsNew() {
        XCTAssertEqual(walk(ready), [.hello, .say, .key, .mind, .onlyYou, .whisper, .done])
    }

    func testWhoWantsTheLessonGetsItOnceAndItsOwnCafe() {
        var facts = ready
        var walk = AroundWalk(at: .onlyYou)
        walk.goOn(facts, toTheLesson: true)
        XCTAssertEqual(walk.scene, .lesson)
        facts.knowsYourVoice = true
        var early = walk
        early.goOn(facts)
        XCTAssertEqual(early.scene, .cafe, "Done was pressed before the café was mixed")
        facts.heardTheCafe = true
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .whisper, "the lesson showed the café already")
    }

    /// Whoever passed the lesson over can still have it where the lips ask for a voice.
    func testTheLipsLeadIntoTheLesson() {
        var facts = ready
        facts.readsLips = true
        var walk = AroundWalk()
        while walk.scene != .lips { walk.goOn(facts, past: walk.scene == .onlyYou ? [.cafe] : []) }
        walk.goOn(facts, toTheLesson: true)
        XCTAssertEqual(walk.scene, .lesson)
        (facts.knowsYourVoice, facts.heardTheCafe) = (true, true)
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .lips, "and now they can be tried")
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .done)
    }

    // MARK: Only to try something

    func testAWhisperIsTriedAndTheLipsAfterIt() {
        var facts = ready
        var walk = AroundWalk(trying: .whisper)
        XCTAssertTrue(walk.isTrial)
        XCTAssertEqual(walk.scene, .whisper)
        XCTAssertTrue(walk.isLast(facts), "this Mac reads no lips")
        facts.readsLips = true
        XCTAssertFalse(walk.isLast(facts))
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .lips)
        XCTAssertTrue(walk.isLast(facts))
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .done)
        XCTAssertFalse(AroundWalk().isTrial)
    }

    func testOnlyTheLipsAreTried() {
        var facts = ready
        facts.readsLips = true
        var walk = AroundWalk(trying: .lips)
        walk.goOn(facts, toTheLesson: true)
        XCTAssertEqual(walk.scene, .lesson)
        facts.knowsYourVoice = true
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .lips, "and no café in between")
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .done)
    }

    func testAVoiceThatIsKnownGoesToTheCafe() {
        var facts = ready
        facts.knowsYourVoice = true
        XCTAssertEqual(walk(facts, toTheLesson: true), [.hello, .say, .key, .mind, .onlyYou, .cafe, .whisper, .done])
    }

    func testWhatNeedsTheModelComesOnceTheModelIsThere() {
        var facts = ready
        facts.knowsTheWords = false
        facts.typesForYou = false
        var walk = AroundWalk()
        var scenes: [AroundScene] = []
        for _ in 0..<4 {
            walk.goOn(facts)
            scenes.append(walk.scene)
        }
        XCTAssertEqual(scenes, [.say, .typing, .onlyYou, .wait])
        facts.knowsTheWords = true
        facts.typesForYou = true
        scenes = []
        while walk.scene != .done {
            walk.goOn(facts)
            scenes.append(walk.scene)
        }
        XCTAssertEqual(scenes, [.key, .mind, .whisper, .done])
    }

    func testALessonBeforeTheModelLeavesTheCafeForLater() {
        var facts = ready
        facts.knowsTheWords = false
        var walk = AroundWalk()
        walk.goOn(facts)
        walk.goOn(facts)
        walk.goOn(facts, toTheLesson: true)
        XCTAssertEqual(walk.scene, .lesson)
        facts.knowsYourVoice = true
        walk.goOn(facts)
        XCTAssertEqual(walk.scene, .wait)
        facts.knowsTheWords = true
        var scenes: [AroundScene] = []
        while walk.scene != .done {
            walk.goOn(facts)
            scenes.append(walk.scene)
        }
        XCTAssertEqual(scenes, [.key, .mind, .cafe, .whisper, .done])
    }

    func testWithoutAMicrophoneNothingIsSpoken() {
        var facts = ready
        facts.hearsYou = false
        facts.knowsYourVoice = true
        XCTAssertEqual(walk(facts), [.hello, .say, .onlyYou, .done])
        XCTAssertFalse(facts.isReady)
    }

    func testAnotherLanguageHasNoChangeOfMindAndNoGoose() {
        var facts = ready
        facts.followsYou = false
        facts.canWhisper = false
        facts.readsLips = true
        XCTAssertEqual(walk(facts), [.hello, .say, .key, .onlyYou, .lips, .done])
    }

    func testTheReedsStandOneByOne() {
        var walk = AroundWalk()
        XCTAssertEqual(walk.steps(ready).stand, 0)
        let of = walk.steps(ready).of
        XCTAssertEqual(of, 5)
        var stand: [Int] = []
        while walk.scene != .done {
            walk.goOn(ready)
            XCTAssertEqual(walk.steps(ready).of, of)
            stand.append(walk.steps(ready).stand)
        }
        XCTAssertEqual(stand, [0, 1, 2, 3, 4, 5])
    }

    func testTheDownloadDoesNotChangeTheNumberOfReeds() {
        var facts = ready
        facts.knowsTheWords = false
        XCTAssertEqual(AroundWalk().steps(facts).of, AroundWalk().steps(ready).of)
    }

    // MARK: Hello

    func testAVoiceIsHeardAndAClickIsNot() {
        var hearing = AroundHearing()
        for step in 0..<40 { hearing.hear(0.12, at: Double(step) * 0.05) }
        XCTAssertFalse(hearing.isHeard, "a room is not a voice")
        hearing.hear(0.8, at: 2)
        hearing.hear(0.8, at: 2.05)
        hearing.hear(0, at: 2.1)
        XCTAssertFalse(hearing.isHeard, "a click is over too soon")
        for step in 0..<8 { hearing.hear(0.5, at: 3 + Double(step) * 0.05) }
        XCTAssertTrue(hearing.isHeard)
    }

    func testTimeWithoutSoundIsNotSpeech() {
        var hearing = AroundHearing()
        hearing.hear(0.6, at: 0)
        hearing.hear(0.6, at: 60)
        XCTAssertFalse(hearing.isHeard, "the Mac was asleep in between")
    }

    func testAWhisperLetsTheGooseSleep() {
        var hearing = AroundHearing(over: AroundHearing.wakes)
        for step in 0..<100 { hearing.hear(0.3, at: Double(step) * 0.05) }
        XCTAssertFalse(hearing.isHeard)
        for step in 100..<110 { hearing.hear(0.7, at: Double(step) * 0.05) }
        XCTAssertTrue(hearing.isHeard, "this was a voice")
    }

    // MARK: The lips

    func testWhatTheLipsDidIsSaidAsItIs() {
        let brought = WindLine(heard: "Meet me by the liver.", written: "Meet me by the river.")
        XCTAssertTrue(brought.brings)
        XCTAssertEqual(brought.arrivals, "river.")
        XCTAssertEqual(LipsTold(isWhispered: true, sawLips: true, line: brought), .brought)
        let sent = WindLine(heard: "Meet me two flat whites by the river.", written: "Meet me by the river.")
        XCTAssertFalse(sent.brings)
        XCTAssertEqual(LipsTold(isWhispered: true, sawLips: true, line: sent), .tookAway)
        let same = WindLine(heard: "meet me by the river", written: "Meet me by the river.")
        XCTAssertEqual(LipsTold(isWhispered: true, sawLips: true, line: same), .nothing)
        XCTAssertEqual(LipsTold(isWhispered: true, sawLips: true, line: nil), .nothing)
        XCTAssertEqual(LipsTold(isWhispered: true, sawLips: false, line: nil), .notRead)
        XCTAssertEqual(LipsTold(isWhispered: false, sawLips: false, line: nil), .notWhispered)
    }

    // MARK: The wind

    func testTheBracketsNameWhatGoes() {
        let line = WindLine(marked: "Launch on Tuesday [did you feed the cat] and show everybody.")
        XCTAssertEqual(line.before, "Launch on Tuesday did you feed the cat and show everybody.")
        XCTAssertEqual(line.after, "Launch on Tuesday and show everybody.")
        XCTAssertFalse(line.isCalm)
    }

    func testWhatWasTakenBackIsFound() {
        let line = WindLine(heard: "The release is on monday, I mean, tuesday.", written: "The release is on Tuesday.")
        XCTAssertEqual(line.words.filter { $0.fate == .goes }.map(\.text), ["monday,", "I", "mean,"])
        XCTAssertEqual(line.after, "The release is on Tuesday.")
    }

    func testTheEndIsAlwaysWhatIsWritten() {
        let cases = [
            ("this is my voice the train was late on an ordinary day", "This is my voice on an ordinary day."),
            ("something else entirely", "This is my voice."),
            ("", "This is my voice."),
            ("two flat whites please", ""),
            ("one two one two", "two one"),
            ("— a dash —", "a — dash"),
        ]
        for (heard, written) in cases {
            XCTAssertEqual(WindLine(heard: heard, written: written).after, written, heard)
            XCTAssertEqual(
                WindLine(heard: heard, written: written).words.filter { $0.fate != .comes }.count,
                heard.split(separator: " ").count, heard
            )
        }
        XCTAssertTrue(WindLine(heard: "the same words", written: "The same words.").isCalm)
    }

    func testAChangeOfMindIsFollowed() {
        let said = "The release is on Monday, I mean Tuesday."
        XCTAssertTrue(WindLine(heard: said, written: "The release is on Tuesday.").letsGo)
        XCTAssertFalse(WindLine(heard: said, written: said).letsGo)
        XCTAssertEqual(ChangedMind.line(in: "en")?.before, said)
        XCTAssertEqual(ChangedMind.line(in: "en")?.after, "The release is on Tuesday.")
        XCTAssertNil(ChangedMind.line(in: "de"))
    }
}

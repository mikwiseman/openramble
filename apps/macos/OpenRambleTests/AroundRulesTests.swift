import AppKit
import DictationCore
import SwiftUI
import XCTest

/// The walk around Ramble: what comes next, and what the wind does to a line.
final class AroundRulesTests: XCTestCase {
    /// A Mac on which everything is here.
    private let ready = AroundFacts(hearsYou: true, typesForYou: true, knowsTheWords: true)

    private func walk(_ facts: AroundFacts) -> [AroundScene] {
        var walk = AroundWalk()
        var scenes = [walk.scene]
        while walk.scene != .over, scenes.count < 20 {
            walk.goOn(facts)
            scenes.append(walk.scene)
        }
        return scenes
    }

    /// Hello, say hello, let it type, hold and talk, whisper: nobody has more to do.
    func testAFewScenesAndNoMore() {
        XCTAssertEqual(walk(ready), [.hello, .say, .key, .whisper, .over])
        var new = ready
        new.typesForYou = false
        XCTAssertEqual(walk(new), [.hello, .say, .typing, .key, .whisper, .over])
    }

    // MARK: Only to try something

    func testOneThingIsTriedAndNothingElse() {
        for scene in [AroundScene.whisper, .lips, .reading, .teachLips] {
            var walk = AroundWalk(trying: scene)
            XCTAssertTrue(walk.isTrial)
            XCTAssertEqual(walk.scene, scene)
            XCTAssertTrue(walk.isLast(ready))
            walk.goOn(ready)
            XCTAssertEqual(walk.scene, .over)
        }
        XCTAssertFalse(AroundWalk().isTrial)
        XCTAssertFalse(AroundWalk(at: .key).isLast(ready))
        XCTAssertTrue(AroundWalk(at: .whisper).isLast(ready))
    }

    // MARK: The better English

    /// It comes last, for somebody who speaks English on a Mac that can have it.
    func testTheBetterEnglishIsOfferedAtTheEnd() {
        var facts = ready
        facts.canGetEnglish = true
        XCTAssertEqual(walk(facts), [.hello, .say, .key, .whisper, .over], "Ramble speaks another language with them")
        facts.isInEnglish = true
        XCTAssertEqual(walk(facts), [.hello, .say, .key, .whisper, .better, .over])
        XCTAssertFalse(AroundWalk(at: .whisper).isLast(facts), "“Next”, not “Done”")
        XCTAssertEqual(AroundWalk(at: .better).steps(facts).of, AroundWalk(at: .whisper).steps(facts).of, "it is no step")
        facts.canGetEnglish = false
        XCTAssertEqual(walk(facts), [.hello, .say, .key, .whisper, .over])
        XCTAssertTrue(AroundWalk(trying: .whisper).isLast(facts))
    }

    /// What somebody says on the way counts more than the language of the buttons.
    func testWhatWasSaidTellsWhoSpeaksEnglish() {
        var facts = ready
        facts.canGetEnglish = true
        func next(after heard: [SecondEar.Language?], isInEnglish: Bool) -> AroundScene {
            facts.isInEnglish = isInEnglish
            var walk = AroundWalk(at: .whisper)
            for language in heard { walk.hear(language) }
            walk.goOn(facts)
            return walk.scene
        }
        XCTAssertEqual(next(after: [.russian], isInEnglish: true), .over)
        XCTAssertEqual(next(after: [.english], isInEnglish: false), .better)
        XCTAssertEqual(next(after: [.english, .russian], isInEnglish: false), .better, "they speak both")
        XCTAssertEqual(next(after: [.russian, .english], isInEnglish: false), .better)
        XCTAssertEqual(next(after: [nil], isInEnglish: true), .better, "too short to tell")
    }

    func testWhatNeedsTheModelComesOnceTheModelIsThere() {
        var facts = AroundFacts(hearsYou: true)
        var walk = AroundWalk()
        var scenes: [AroundScene] = []
        for _ in 0..<3 {
            walk.goOn(facts)
            scenes.append(walk.scene)
        }
        XCTAssertEqual(scenes, [.say, .typing, .wait])
        facts.knowsTheWords = true
        facts.typesForYou = true
        scenes = []
        while walk.scene != .over {
            walk.goOn(facts)
            scenes.append(walk.scene)
        }
        XCTAssertEqual(scenes, [.key, .whisper, .over])
    }

    func testWithoutAMicrophoneNothingIsSpoken() {
        var facts = ready
        facts.hearsYou = false
        XCTAssertEqual(walk(facts), [.hello, .say, .over])
        XCTAssertFalse(facts.isReady)
    }

    func testTheReedsStandOneByOne() {
        var facts = ready
        facts.typesForYou = false
        var walk = AroundWalk()
        XCTAssertEqual(walk.steps(facts).stand, 0)
        var stand: [Int] = []
        while walk.scene != .over {
            walk.goOn(facts)
            XCTAssertEqual(walk.steps(facts).of, 4)
            stand.append(walk.steps(facts).stand)
        }
        XCTAssertEqual(stand, [0, 1, 2, 3, 4])
    }

    /// Neither the download nor the question for the microphone changes how many there are.
    func testTheNumberOfReedsStays() {
        var walk = AroundWalk()
        XCTAssertEqual(walk.steps(AroundFacts()).of, 4)
        walk.goOn(AroundFacts())
        XCTAssertEqual(walk.steps(AroundFacts()).of, 4)
        XCTAssertEqual(walk.steps(AroundFacts(hearsYou: true)).of, 4)
        walk.goOn(AroundFacts())
        XCTAssertEqual(walk.steps(AroundFacts()).of, 2, "without a microphone nothing more comes")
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
        XCTAssertEqual(LipsTold(isWhispered: true, sawLips: false, line: nil), .without(nil))
        XCTAssertEqual(LipsTold(isWhispered: false, sawLips: false, line: nil), .without(.aloud))
    }

    func testWhyTheLipsHadNoSayIsSaid() {
        func told(_ outcome: LipsReport.Outcome, isCameraOpen: Bool = true, sawLips: Bool = false) -> LipsTold {
            LipsTold(
                isWhispered: true, sawLips: sawLips, line: nil,
                report: LipsReport(isCameraOpen: isCameraOpen, face: nil, outcome: outcome)
            )
        }
        XCTAssertEqual(told(.noSay), .nothing, "they were read, and the ears had it already")
        XCTAssertEqual(told(.noSay, isCameraOpen: false), .without(.noCamera))
        XCTAssertEqual(told(.severalFaces), .without(.severalFaces))
        XCTAssertEqual(told(.spokenAloud), .without(.aloud))
        XCTAssertEqual(told(.noAnswer), .without(nil))
        for outcome in LipsReport.Outcome.allCases {
            XCTAssertEqual(told(outcome, sawLips: true), .nothing, "what they did comes first")
            XCTAssertEqual(told(outcome).isDone, outcome == .noSay)
        }
    }

    // MARK: The wind

    func testWhatWasTakenBackIsFound() {
        let line = WindLine(heard: "The release is on monday, I mean, tuesday.", written: "The release is on Tuesday.")
        XCTAssertEqual(line.words.filter { $0.fate == .goes }.map(\.text), ["monday,", "I", "mean,"])
        XCTAssertEqual(line.after, "The release is on Tuesday.")
    }

    /// The page in Hebrew plays an English sentence, and an English page a Hebrew one.
    @MainActor
    func testTheWordsRunTheirOwnWay() throws {
        XCTAssertFalse(WindLine(heard: "This is my voice.", written: "This is my voice.").runsRightToLeft)
        XCTAssertTrue(WindLine(heard: "זה הקול שלי.", written: "זה הקול שלי.").runsRightToLeft)
        XCTAssertFalse(WindLine(heard: "two flat whites", written: "").runsRightToLeft, "all of it goes")
        XCTAssertTrue(WindLine(heard: "", written: "זה הקול שלי.").runsRightToLeft, "all of it comes")

        /// Where in the picture there is ink, column by column.
        func ink(_ line: WindLine, in direction: LayoutDirection) throws -> [Bool] {
            let words = WindWords(line: line, isBlown: false).frame(width: 300).background(.white)
                .environment(\.layoutDirection, direction).environment(\.colorScheme, .light)
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: words).cgImage))
            return (0..<image.pixelsWide).map { x in
                (0..<image.pixelsHigh).contains { (image.colorAt(x: x, y: $0)?.brightnessComponent ?? 1) < 0.5 }
            }
        }
        for words in ["Meet me by the river.", "זה הקול שלי ביום רגיל."] {
            let line = WindLine(heard: words, written: words), one = try ink(line, in: .leftToRight)
            XCTAssertTrue(one.contains(true), words)
            XCTAssertEqual(one, try ink(line, in: .rightToLeft), words)
        }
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
}

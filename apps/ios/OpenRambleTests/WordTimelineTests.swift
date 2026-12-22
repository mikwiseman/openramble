import DictationCore
import XCTest
@testable import OpenRamble

final class WordTimelineTests: XCTestCase {
    private func heard(_ text: String, every step: TimeInterval = 0.5) -> [TimedWord] {
        Reading.words(text).enumerated().map { index, word in
            TimedWord(text: word, start: Double(index) * step, end: Double(index) * step + 0.4)
        }
    }

    /// The names of the speakers are put into the words on the page. The raw
    /// words of the recognizer once took their place, and the person's
    /// corrections were gone.
    func testSpeakersAreNamedInThePersonsOwnWords() throws {
        let segments = [
            DiarizationSegment(start: 0, end: 1.9, speakerID: "Speaker 1"),
            DiarizationSegment(start: 1.9, end: 4, speakerID: "Speaker 2"),
        ]
        let words = heard("we deploy with century fine by me then")
        let page = "We deploy\n\nwith Sentry. Fine by me, then."
        let named = try XCTUnwrap(SpeakerText.labelled(page, heard: words, segments: segments) { $0 })
        XCTAssertEqual(named, "Speaker 1: We deploy\n\nwith Sentry.\n\nSpeaker 2: Fine by me, then.")
        XCTAssertEqual(SpeakerText.labelled(named, heard: words, segments: segments) { $0 }?.contains("Speaker 1: Speaker"), false,
                       "asked twice, a voice is named once")
        XCTAssertNil(SpeakerText.labelled("Something else entirely.", heard: words, segments: segments) { $0 },
                     "words that were not heard are left as they are")
    }

    func testWordsThatWereKeptTakeTheTimeTheyWereSpoken() throws {
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("Hello there, world."),
            heard: heard("hello there world")
        ))
        XCTAssertEqual(timeline.starts, [0, 0.5, 1])
    }

    func testRemovedHesitationsDoNotShiftTheWordsAfterThem() throws {
        // What the cleanup does to "um so this is uh the first take".
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("So this is the first take."),
            heard: heard("um so this is uh the first take")
        ))
        XCTAssertEqual(timeline.starts, [0.5, 1, 1.5, 2.5, 3, 3.5])
    }

    func testAWrittenAddressTakesItsTimeFromTheWordsAroundIt() throws {
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("Write to mik@example.com today."),
            heard: heard("write to mik at example dot com today")
        ))
        XCTAssertEqual(timeline.starts[0], 0)
        XCTAssertEqual(timeline.starts[1], 0.5)
        // Between "to" at 0.5 s and "today" at 3.5 s.
        XCTAssertEqual(timeline.starts[2], 2, accuracy: 0.001)
        XCTAssertEqual(timeline.starts[3], 3.5)
    }

    func testAWordThePersonCorrectedStaysInItsPlace() throws {
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("We deploy with Sentry on Monday."),
            heard: heard("we deploy with century on monday")
        ))
        XCTAssertEqual(timeline.starts[3], 1.5, accuracy: 0.001, "between \"with\" and \"on\"")
        XCTAssertEqual(timeline.starts, timeline.starts.sorted(), "time never runs backwards")
    }

    func testWordsBeforeTheFirstMatchAndAfterTheLastAreSpreadEvenly() throws {
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("Note: ship it on Friday, okay? Thanks."),
            heard: heard("ship it on friday okay", every: 1)
        ))
        XCTAssertEqual(timeline.starts[0], 0, accuracy: 0.001)
        XCTAssertEqual(timeline.starts[1], 0)
        XCTAssertEqual(timeline.starts[5], 4)
        // "Thanks." after the last heard word, before the recording ends at 4.4 s.
        XCTAssertGreaterThan(timeline.starts[6], 4)
        XCTAssertLessThan(timeline.starts[6], 4.4)
    }

    func testTextThatWasRewrittenHasNoTimeline() {
        XCTAssertNil(WordTimeline(
            shown: Reading.words("Something else entirely was typed here instead."),
            heard: heard("we deploy with sentry on monday")
        ))
        XCTAssertNil(WordTimeline(shown: [], heard: heard("hello")))
        XCTAssertNil(WordTimeline(shown: ["Hello"], heard: []))
    }

    func testTheNumberOfWordsSpokenByATime() throws {
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("one two three four"),
            heard: heard("one two three four", every: 1)
        ))
        XCTAssertEqual(timeline.spoken(by: -1), 0)
        XCTAssertEqual(timeline.spoken(by: 0), 1)
        XCTAssertEqual(timeline.spoken(by: 0.99), 1)
        XCTAssertEqual(timeline.spoken(by: 2), 3)
        XCTAssertEqual(timeline.spoken(by: 60), 4)
        XCTAssertEqual(timeline.start(of: 2), 2)
        XCTAssertEqual(timeline.start(of: 99), 3, "past the end is the last word")
    }

    func testRussianWordsMatchLikeEnglishOnes() throws {
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("Привет, это первый дубль."),
            heard: heard("ну привет это эээ первый дубль")
        ))
        XCTAssertEqual(timeline.starts, [0.5, 1, 2, 2.5])
    }

    func testLinesKeepTheirParagraphsAndCountWordsAcrossThem() {
        let lines = Reading.lines("First line here.\n\nSecond one.")
        XCTAssertEqual(lines.map(\.words), [["First", "line", "here."], [], ["Second", "one."]])
        XCTAssertEqual(lines.map(\.first), [0, 3, 3])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2])
    }

    func testSlicePadsAroundWordAndClampsToTakeDuration() throws {
        let timeline = try XCTUnwrap(WordTimeline(
            shown: Reading.words("hello rambel world"),
            heard: [
                TimedWord(text: "hello", start: 0.1, end: 0.4),
                TimedWord(text: "rambel", start: 1.0, end: 1.2),
                TimedWord(text: "world", start: 1.6, end: 1.9),
            ]
        ))
        let mid = timeline.slice(of: 1, duration: 2.0)
        XCTAssertEqual(mid.lowerBound, 0.7, accuracy: 0.001)
        XCTAssertEqual(mid.upperBound, 1.5, accuracy: 0.001)

        let head = timeline.slice(of: 0, duration: 2.0)
        XCTAssertEqual(head.lowerBound, 0.0, accuracy: 0.001)
        XCTAssertEqual(head.upperBound, 0.7, accuracy: 0.001)

        let tail = timeline.slice(of: 2, duration: 2.0)
        XCTAssertEqual(tail.lowerBound, 1.3, accuracy: 0.001)
        XCTAssertEqual(tail.upperBound, 2.0, accuracy: 0.001)
    }
}

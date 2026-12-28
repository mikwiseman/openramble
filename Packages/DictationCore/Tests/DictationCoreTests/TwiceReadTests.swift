@testable import DictationCore
import Foundation
import XCTest

/// When a dictation is read by the second recognizer for `TwoReaders`, and when it isn't.
final class TwiceReadTests: XCTestCase {
    private func take(_ text: String) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index), end: Double(index) + 0.4, confidence: 0.9)
        }
        return ASRResult(text: text, words: words, audioDuration: 4, processingDuration: 0.1)
    }

    private func source(hears text: String?, asked: Counter = Counter()) -> SecondEarSource {
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { !$0.contains("nicht") })
        source.limit = { _ in .seconds(10) }
        source.sureEnglish = { _ in
            asked.add()
            return text?.split(separator: " ").enumerated().map { index, word in
                TwoReaders.Word(text: String(word), certainty: 0.99, start: Double(index), end: Double(index) + 0.4)
            }
        }
        return source
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        var count: Int { lock.withLock { number } }
        func add() { lock.withLock { number += 1 } }
    }

    private func read(
        _ signs: [Double], _ first: ASRResult, _ source: SecondEarSource, expectsEnglish: Bool = true, samples: Int = 16_000
    ) async throws -> TwiceRead {
        try await DictationController.readTwice(
            XCTUnwrap(AimSigns(signs)), recognized: first, samples: [Float](repeating: 0.1, count: samples), by: source,
            expectsEnglish: expectsEnglish, scope: TakeScope(), begins: {}
        )
    }

    private let whisper = [1.0, 0, 0, 0, 0, -0.5], voice = [0.0, 0, 1, 0, 0, -0.5]

    func testAWhisperBesideOthersIsReadByBoth() async throws {
        let read = try await read(whisper, take("send the blue file"), source(hears: "send the new file"))
        guard case .text("send the new file", _) = read else { return XCTFail("\(read)") }
    }

    func testAVoiceGoesOnAsEver() async throws {
        let asked = Counter()
        let read = try await read(voice, take("send the blue file"), source(hears: "send the new file", asked: asked))
        XCTAssertEqual(read, .notAsked)
        XCTAssertEqual(asked.count, 0)
    }

    func testAnotherLanguageAndALongTakeGoOnAsEver() async throws {
        let german = try await read(whisper, take("das nicht"), source(hears: "that"))
        XCTAssertEqual(german, .notAsked)
        let long = try await read(
            whisper, take("send it"), source(hears: "send it now"), samples: SecondEarSource.longestTake + 1
        )
        XCTAssertEqual(long, .notAsked)
    }

    func testPunctuationDoesNotCountTowardsHalfTheSpokenWords() async throws {
        let first = take("please send the blue folder")
        let short = try await read(whisper, first, source(hears: "please ... ..."))
        XCTAssertEqual(short, .first)
        let enough = try await read(whisper, first, source(hears: "send ... blue folder"))
        guard case .text("send ... blue folder", _) = enough else { return XCTFail("\(enough)") }
    }

    func testWhatFailsChangesNothing() async throws {
        let silent = try await read(whisper, take("send the blue file"), source(hears: nil))
        XCTAssertEqual(silent, .notAsked, "the second one gave no answer")
        let lost = try await read(whisper, take("send the blue file"), source(hears: "send"))
        XCTAssertEqual(lost, .first, "it lost more than half")
    }

    func testMarksAloneAreNoWords() async throws {
        let dots = try await read([0, 1, 0, 0, 0, 0], take("bring the blue folder"), source(hears: "... ..."))
        XCTAssertEqual(dots, .first)
        let silence = try await read([0, 1, 0, 0, 0, 0], take(""), source(hears: "... ..."))
        XCTAssertEqual(silence, .notAsked)
        let blank = try await read(whisper, take("..."), source(hears: "so I told him"))
        XCTAssertEqual(blank, .blank, "the first one heard nobody")
    }

    func testWhoHadNoTimeIsNotAskedAgain() async throws {
        var slow = source(hears: "send the new file")
        slow.limit = { _ in .milliseconds(50) }
        slow.sureEnglish = { _ in
            try? await Task.sleep(for: .seconds(20))
            return nil
        }
        let late = try await read(whisper, take("send the blue file"), slow)
        XCTAssertEqual(late, .first)
    }

    func testNobodyIsNobodyAndABlankLockBesideOthersStaysBlank() async throws {
        let nobody = try await read([0, 0, 0.2, 0, 0.8, -20], take("so I told him"), source(hears: "so I told him"))
        XCTAssertEqual(nobody, .nobody)
        let asked = Counter()
        let beside = try await read(whisper, take(""), source(hears: "so I told him", asked: asked))
        XCTAssertEqual(beside, .blank)
        XCTAssertEqual(asked.count, 0, "its words could only be somebody else's")
        let otherLanguage = try await read(whisper, take(""), source(hears: "so I told him"), expectsEnglish: false)
        XCTAssertEqual(otherLanguage, .notAsked)
    }

    /// Where the network says that nobody spoke and still leaves the sound as it was, it is
    /// wrong, and the take goes on as if it had never been asked.
    func testAVoiceThatTheNetworkDidNotTakeAwayGoesOnAsEver() async throws {
        let asked = Counter()
        for (first, answer) in [
            ("please bring the blue folder back", TwiceRead.notAsked), ("send it", .notAsked), ("", .nobody), ("...", .nobody)
        ] {
            let read = try await read([0, 0, 0, 0.1, 0.9, -2], take(first), source(hears: "send it", asked: asked))
            XCTAssertEqual(read, answer, first)
        }
        XCTAssertEqual(asked.count, 0)
    }

    /// It can be a stranger who whispers at this Mac. Who it is, the second one can't tell.
    func testAWhisperAloneThatTheFirstOneMissedGoesOnAsWithoutTheRule() async throws {
        let asked = Counter()
        let missed = try await read([0, 1, 0, 0, 0, 0], take(""), source(hears: "call me back", asked: asked))
        XCTAssertEqual(missed, .notAsked, "the ways back from silence ask for the person's own whisper")
        XCTAssertEqual(asked.count, 0)
    }

    func testTwoSecondsCannotBeAPageEvenWhenWhisperingAlone() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0]
        let page = (1...80).map { "word\($0)" }.joined(separator: " ")
        let answer = try await read(alone, take("please keep these words"), source(hears: page), samples: 32_000)
        XCTAssertEqual(answer, .first)
        let empty = try await read(alone, take(""), source(hears: page), samples: 32_000)
        XCTAssertEqual(empty, .notAsked)
    }

    func testAimedWhisperKeepsTaughtWordsAndStillCorrectsOtherWords() async throws {
        var helper = SecondEarSource(
            taught: [DictionaryReplacement(spoken: "week end", written: "WeekEnd", inflects: false)],
            readers: [.english: { _, _ in nil }], isEnglish: { _ in true }
        )
        let first = take("open week end tomorrow")
        helper.sureEnglish = source(hears: "open weak and tomorrow").sureEnglish
        for signs in [whisper, [0, 1, 0, 0, 0, 0]] {
            let result = try await read(signs, first, helper)
            XCTAssertEqual(result, .first)
        }
        helper.sureEnglish = source(hears: "open week end today").sureEnglish
        let result = try await read(whisper, first, helper)
        guard case .text("open week end today", _) = result else { return XCTFail("\(result)") }
    }

    func testLoneAimedWhisperKeepsInternationalDiallingSignForTheSameNumber() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0]
        let reply = try await read(
            alone, take("please call +15550199 again tomorrow"),
            source(hears: "please call 15550199 again tomorrow"), samples: 80_000
        )
        guard case .text("please call +15550199 again tomorrow", _) = reply else { return XCTFail("\(reply)") }
    }
}

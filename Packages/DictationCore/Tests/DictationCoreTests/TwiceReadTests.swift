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
        guard case .text("send the new file", _, _) = read else { return XCTFail("\(read)") }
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
        let nobody = try await read([0, 0, 0.2, 0, 0.8, 0], take("so I told him"), source(hears: "so I told him"))
        XCTAssertEqual(nobody, .nobody)
        let asked = Counter()
        let beside = try await read(whisper, take(""), source(hears: "so I told him", asked: asked))
        XCTAssertEqual(beside, .blank)
        XCTAssertEqual(asked.count, 0, "its words could only be somebody else's")
        let otherLanguage = try await read(whisper, take(""), source(hears: "so I told him"), expectsEnglish: false)
        XCTAssertEqual(otherLanguage, .notAsked)
    }

    func testAWhisperAloneThatTheFirstOneMissedIsWrittenByTheSecond() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0]
        let found = try await read(alone, take(""), source(hears: "call me back"))
        guard case .text("call me back", _, _) = found else { return XCTFail("\(found)") }
        let quiet = try await read(alone, take(""), source(hears: ""))
        XCTAssertEqual(quiet, .notAsked, "the ways back from silence are still tried")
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
        guard case .text("open week end today", _, _) = result else { return XCTFail("\(result)") }
    }

    func testLoneAimedWhisperKeepsInternationalDiallingSignForTheSameNumber() async throws {
        let alone = [0.0, 1, 0, 0, 0, 0]
        let reply = try await read(
            alone, take("please call +15550199 again tomorrow"),
            source(hears: "please call 15550199 again tomorrow"), samples: 80_000
        )
        guard case .text("please call +15550199 again tomorrow", _, _) = reply else { return XCTFail("\(reply)") }
    }

    // MARK: - The lips (`LipTeam`)

    private func listeners(likeness: Float = 0.4) -> LipListeners {
        LipListeners(
            judge: { sentences, _ in
                sentences.map { .init(chances: $0.split(separator: " ").map { _ in -0.1 } + [-0.1], written: $0.capitalized + ".") }
            },
            likeness: { _ in [likeness, likeness, 0, 0.9] }
        )
    }

    /// The lips say a sentence and are sure of it, less so of the others.
    private func look(_ sentence: String?, isKnown: Bool = false, asked: Counter = Counter()) -> LipLook {
        let mouth = KnownMouth()
        if isKnown { _ = mouth.mayCount(lips: "see you tomorrow", locked: "see you tomorrow", english: "", likeness: 0.4) }
        return LipLook(mouth: mouth) {
            asked.add()
            return sentence.map { sentence in
                LipReading(sentence: sentence) { sentences in
                    sentences.map { text in Array(repeating: text == sentence ? -0.1 : -4, count: text.split(separator: " ").count + 1) }
                }
            }
        }
    }

    private func read(
        _ first: String, _ source: SecondEarSource, _ look: LipLook, signs: [Double]? = nil, expectsEnglish: Bool = true,
        samples: Int = 32_000
    ) async throws -> TwiceRead {
        try await DictationController.readTwice(
            XCTUnwrap(AimSigns(signs ?? whisper)), recognized: take(first), samples: [Float](repeating: 0.1, count: samples), by: source,
            expectsEnglish: expectsEnglish, scope: TakeScope(), look: look, begins: {}
        )
    }

    private func source(hears text: String?, likeness: Float) -> SecondEarSource {
        var source = source(hears: text)
        source.lipListeners = listeners(likeness: likeness)
        return source
    }

    func testAKnownMouthHasASentenceOfItsOwn() async throws {
        for first in ["mend a blue tile", "mend", ""] {
            let read = try await read(first, source(hears: "sun the few flies", likeness: 0.2), look("call him in march", isKnown: true))
            guard case .text("Call Him In March.", _, _) = read else { return XCTFail("written by the English model: \(read)") }
        }
    }

    /// Whoever else sits in front of the camera says something else.
    func testAnUnknownMouthThatNobodyBearsOutHasNoWord() async throws {
        let source = source(hears: "send the new file", likeness: 0.4)
        let without = try await read(whisper, take("send the blue file"), source)
        guard case .text("send the new file", _, _) = without else { return XCTFail("\(without)") }
        let read = try await read("send the blue file", source, look("call him in march"))
        guard case .text("send the new file", _, _) = read else { return XCTFail("\(read)") }
    }

    /// A mouth that says what the Lock let through may choose between two readings.
    func testAMouthVouchesForItself() async throws {
        let look = look("send the blue files")
        let read = try await read("send the blue file", source(hears: "send the new file", likeness: 0.4), look)
        guard case .text(let text, _, _) = read else { return XCTFail("\(read)") }
        XCTAssertTrue(text.lowercased().contains("blue"), text)
        XCTAssertTrue(look.mouth.isKnown())
    }

    func testWhereTheEarsAgreeTheLipsOnlyVouch() async throws {
        let source = source(hears: "Send the new file.", likeness: 0.4)
        let first = Counter(), later = Counter(), look = look("send a new file", asked: first)
        guard case .text("Send the new file.", _, _) = try await read("send the new file", source, look) else { return XCTFail() }
        XCTAssertTrue(look.mouth.isKnown())
        XCTAssertEqual(first.count, 1)
        let slow = LipLook(mouth: look.mouth) {
            later.add()
            try? await Task.sleep(for: .seconds(30))
            return nil
        }
        guard case .text("Send the new file.", _, _) = try await read("send the new file", source, slow) else { return XCTFail("waits") }
    }

    func testWithoutTheLipsEverythingGoesOnAsEver() async throws {
        let source = source(hears: "send the new file", likeness: 0.4)
        for seen in [nil, "", "um"] {
            let read = try await read("send the blue file", source, look(seen))
            guard case .text("send the new file", _, _) = read else { return XCTFail("\(read)") }
        }
        let asked = Counter()
        _ = try await read("send the blue file", self.source(hears: "send the new file"), look("send it", asked: asked))
        _ = try await read("send the blue file", source, look("send it", asked: asked), signs: voice)
        _ = try await read("so I told him", source, look("send it", asked: asked), signs: [0, 0, 0.2, 0, 0.8, 0])
        XCTAssertEqual(asked.count, 0, "switched off, a voice, nobody")
    }

    func testNobodySaysSoMuchInSoShortATime() async throws {
        let long = Array(repeating: "call him in march and in june", count: 4).joined(separator: " ")
        let read = try await read("mend a blue tile", source(hears: "mend the new tile", likeness: 0.2), look(long, isKnown: true), samples: 16_000)
        guard case .text(let text, _, _) = read else { return XCTAssertEqual(read, .first) }
        XCTAssertFalse(text.lowercased().contains("march"), text)
    }

    /// A word or two don't say which language they are in. The take before does.
    func testAFewWordsAreWeighedOnlyWhereEnglishIsExpected() async throws {
        let read = try await read(
            "mend", source(hears: "sun the few flies", likeness: 0.2), look("call him in march", isKnown: true), expectsEnglish: false
        )
        XCTAssertEqual(read, .notAsked)
    }
}

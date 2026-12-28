@testable import DictationCore
import Foundation
import XCTest

/// When a dictation is read by the second recognizer for `TwoReaders`, and when it isn't.
final class TwiceReadTests: XCTestCase {
    private func take(_ text: String, certainty: Double = 0.9, knowsLetters: Bool = true) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, word in
            var heard = ASRResult.Word(text: String(word), start: Double(index), end: Double(index) + 0.4, confidence: certainty)
            if knowsLetters { heard.letters = .init(certainty: certainty, first: Double(index), last: Double(index) + 0.4) }
            return heard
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

    func testWhatFailsChangesNothing() async throws {
        let silent = try await read(whisper, take("send the blue file"), source(hears: nil))
        XCTAssertEqual(silent, .notAsked, "the second one gave no answer")
        let blind = try await read(whisper, take("send the blue file", knowsLetters: false), source(hears: "send the new file"))
        XCTAssertEqual(blind, .notAsked, "nobody said how sure the first one was")
    }

    func testNobodyIsNobodyAndSilenceKeepsItsWaysBack() async throws {
        let nobody = try await read([0, 0, 0.2, 0, 0.8, 0], take("so I told him"), source(hears: "so I told him"))
        XCTAssertEqual(nobody, .nobody)
        let quiet = try await read(whisper, take(""), source(hears: ""))
        XCTAssertEqual(quiet, .notAsked, "the ways back from silence are still tried")
        let found = try await read(whisper, take(""), source(hears: "call me back"))
        guard case .text("call me back", _) = found else { return XCTFail("\(found)") }
        let unknown = try await read(whisper, take(""), source(hears: "call me back"), expectsEnglish: false)
        XCTAssertEqual(unknown, .notAsked)
    }

    // MARK: - Whole sentences

    /// Three listeners who like the English model's sentence best.
    private func listeners(
        opened: String? = "send the new files", likeness: Float = 0.4, sees: Bool = true, asked: Counter = Counter()
    ) -> SentenceListeners {
        let ear: SentenceListeners.Ear = { $0.map { $0.hasPrefix("mend") ? -12 : -3 } }
        return SentenceListeners(
            locked: { run in run == 7 && sees ? ear : nil },
            open: { _ in
                asked.add()
                return opened.map { ($0, ear) }
            },
            english: { _ in "send it now" },
            judge: { sentences, _ in sentences.map { $0.split(separator: " ").map { _ in -0.1 } + [-0.1] } },
            likeness: { _ in [likeness, likeness, 0, 0.9] }
        )
    }

    private func heard(_ text: String, run: UInt64? = 7) -> ASRResult {
        let words = take(text).words
        return ASRResult(text: text, words: words, audioDuration: 4, processingDuration: 0.1, engineRun: run)
    }

    func testAWhisperIsWeighedAsAWhole() async throws {
        // Word by word a sentence with so little in common would stay out.
        var source = source(hears: "sending the new files")
        source.sentenceTeam = listeners(opened: "sending the new files")
        let read = try await read(whisper, heard("mend a blue tile"), source)
        guard case .text("sending the new files", _) = read else { return XCTFail("\(read)") }
    }

    func testNobodyIsAskedForMoreWhereTwoAgree() async throws {
        let asked = Counter()
        var source = source(hears: "Send the new file.")
        source.sentenceTeam = listeners(asked: asked)
        let read = try await read(whisper, heard("send the new file"), source)
        guard case .text("Send the new file.", _) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(asked.count, 0)
    }

    func testOnlyThePersonIsWrittenWhereTheLockHeardNothing() async throws {
        var source = source(hears: "")
        source.sentenceTeam = listeners(likeness: 0.4)
        let person = try await read(whisper, heard(""), source)
        guard case .text("send it now", _) = person else { return XCTFail("\(person)") }
        source.sentenceTeam = listeners(likeness: 0.1)
        let stranger = try await read(whisper, heard(""), source)
        XCTAssertEqual(stranger, .notAsked, "the ways back from silence are still tried")
    }

    func testWhoeverIsMissingLeavesItToTheTwoReaders() async throws {
        for listeners in [listeners(opened: nil), listeners(sees: false)] {
            var source = source(hears: "send the new file")
            source.sentenceTeam = listeners
            let read = try await read(whisper, heard("send the blue file"), source)
            guard case .text("send the new file", _) = read else { return XCTFail("\(read)") }
        }
        var source = source(hears: "send the new file")
        source.sentenceTeam = listeners()
        let later = try await read(whisper, heard("send the blue file", run: nil), source)
        guard case .text("send the new file", _) = later else { return XCTFail("\(later)") }
    }

    func testTheTeamHasNoWordInAVoiceOrInSilence() async throws {
        var source = source(hears: "send the new files")
        source.sentenceTeam = listeners()
        let aloud = try await read(voice, heard("send the blue file"), source)
        XCTAssertEqual(aloud, .notAsked)
        let nobody = try await read([0, 0, 0.2, 0, 0.8, 0], heard("so I told him"), source)
        XCTAssertEqual(nobody, .nobody)
    }
}

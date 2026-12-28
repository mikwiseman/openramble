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

    /// Whoever speaks French and tries `WhisperTongue` doesn't get the English that nobody said.
    func testInventedEnglishDoesNotStayEnglish() async throws {
        func inFrance(knows french: String?) -> SecondEarSource {
            var source = self.source(hears: "send the new file")
            source.tongue = WhisperTongue(personal: ["fr"], judge: { text, _ in text.contains("bleu") ? "fr" : "en" }) { _, _, _, _ in
                french
            }
            let steps = (0..<20).map {
                WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.4, loudness: Float($0) / 10 - 1, isVoiced: true)
            }
            source.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }
            return source
        }
        let french = try await read(whisper, take("send the blue file"), inFrance(knows: "envoie le dossier bleu"))
        guard case .text("envoie le dossier bleu", _) = french else { return XCTFail("\(french)") }
        for heard in [nil, "send the blue file"] {
            let english = try await read(whisper, take("send the blue file"), inFrance(knows: heard))
            guard case .text("send the new file", _) = english else { return XCTFail("\(english)") }
        }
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
}

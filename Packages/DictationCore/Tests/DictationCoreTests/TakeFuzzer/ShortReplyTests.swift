import XCTest
@testable import DictationCore

/// The random campaign floors ordinary and stranger-only takes at 2.2 s.
/// Exercise shorter, scripted takes independently. These check routing after
/// recognition. Only real speech can show whether a recognizer hears the word.
@MainActor
final class ShortReplyTests: XCTestCase {
    private enum Route: CaseIterable {
        case owner, refused, conditioned
    }

    /// Probe just below and at each boundary without rounding durations to whole frames.
    /// Include the first input producing 19 speaker rows, as well as 19 * 80 ms.
    private let boundaries = [350, 450, 640, 1200, 1465, 1520, 1600, 2200]

    private func take(_ reply: String, russian: Bool, milliseconds: Int, route: Route) -> TakeSpec {
        let refused = route == .refused
        let native = route == .conditioned
        let duration = Double(milliseconds) / 1000
        let word = TruthWord(
            id: 0, text: reply, speaker: refused ? .stranger : .owner, isRussian: russian,
            kind: .shortAnswer, start: 0.03, end: 0.31, refusedByLock: refused
        )
        let truth = TakeTruth(
            language: refused ? .strangerOnly : (russian ? .russian : .english),
            acoustic: refused ? .strangerOnly : .ownerQuiet,
            lockMode: native ? .nativeConditioned : .postHocWordFilter, realism: .edge,
            durationSeconds: duration, words: [word], segments: [],
            refusedSampleRanges: refused ? [0..<(milliseconds * 16)] : [],
            isLongTake: false, isStreamed: false
        )
        // Even in the refused case both readers know the word. An empty
        // recognizer stub could otherwise conceal a missing refusal.
        let first = ASRReplyScript(
            text: reply, words: [ScriptWord(reply, word.start, word.end)],
            usedSpeakerConditioning: native
        )
        let script = ReaderScript(
            voice51Whole: first, voice51Segments: [], voice51Tail: nil,
            preliminaryFirstListen: nil, pauseRelisten: nil,
            voiceLockFilter: refused ? .suppressAll : .passThrough, voiceLockGate: .none,
            englishWriter: nil, englishPlain: russian ? nil : PlainReaderScript(text: reply),
            russianLeading: nil, russianPlain: russian ? PlainReaderScript(text: reply) : nil,
            cleaner: nil, whisper: nil, camera: nil, taughtDictionary: [],
            pipelineMode: .verbatim, allowPressReturn: false, otherVoiceWaits: false,
            streamsUnbroken: false, isEnglishPredicate: !russian,
            audioAmplitude: 0.25, secondEarLimitMs: 5000
        )
        return TakeSpec(
            seed: UInt64(milliseconds), truth: truth, script: script,
            allReadersRight: !refused, allHelpersSilent: false
        )
    }

    func testSingleWordAtDurationBoundaries() async {
        for (reply, russian) in [("yes", false), ("no", false), ("да", true), ("нет", true)] {
            for ms in boundaries.flatMap({ [$0 - 1, $0] }) {
                for route in Route.allCases {
                    let context = "\(reply), \(ms) ms, \(route)"
                    let spec = take(reply, russian: russian, milliseconds: ms, route: route)
                    XCTAssertEqual(spec.truth.totalSamples, ms * 16, context)
                    let result = await TakeRunner.run(spec)
                    XCTAssertFalse(result.timedOut, context)
                    if ms < 350 {
                        XCTAssertEqual(result.trace.voice51Calls, 0, context)
                        XCTAssertTrue(result.insertedTexts.isEmpty, context)
                        continue
                    }
                    XCTAssertGreaterThan(result.trace.voice51Calls, 0, context)
                    XCTAssertEqual(result.trace.voiceLockFilterCalls, route == .conditioned ? 0 : 1, context)
                    if route == .refused {
                        XCTAssertEqual(result.trace.voiceLockFilterRefusedText, reply, context)
                        XCTAssertTrue(result.insertedTexts.isEmpty, context)
                        XCTAssertTrue(result.historyText.isEmpty, context)
                    } else {
                        XCTAssertEqual(result.insertedTexts.count, 1, context)
                        XCTAssertEqual(words(result.pastedText), [reply], context)
                        XCTAssertEqual(words(result.historyText), [reply], context)
                    }
                }
            }
        }
    }

    private func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}

import Foundation
import XCTest
@testable import DictationCore

/// Dedicated post-recognition lips-and-voice hook on `DictationController`.
@MainActor
final class LipsVoiceDictationControllerTests: XCTestCase {
    private func waitUntil(
        _ condition: @escaping @MainActor () async -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting for dictation controller", file: file, line: line)
    }

    private func dictate(_ controller: DictationController) async {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        controller.stop()
        await waitUntil { controller.state == .idle }
    }

    func testNilFromLipsHookLeavesRecognizedTextUntouchedAndAllowsSecondEar() async {
        let capture = FakeCapture()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
        let inserter = FakeInserter()
        let words = [
            ASRResult.Word(text: "hello", start: 0.16, end: 0.64, confidence: 0.4),
            ASRResult.Word(text: "world", start: 0.64, end: 1.20, confidence: 0.4),
            ASRResult.Word(text: "again", start: 1.20, end: 1.52, confidence: 0.4),
            ASRResult.Word(text: "today", start: 1.52, end: 1.84, confidence: 0.4),
        ]
        let recognized = ASRResult(
            text: "Hello, world again today!",
            words: words,
            audioDuration: 2.0,
            processingDuration: 0.02,
            usedSpeakerConditioning: true
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in recognized },
            transcribeSamples: { _ in recognized },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        let secondEarAsked = MeasurementBox<Bool>()
        controller.secondEar = {
            SecondEarSource(
                taught: [],
                leavesYoOut: false,
                asksTheVoice: [],
                readers: [.english: { _ in
                    secondEarAsked.set(true)
                    return nil
                }],
                isEnglish: { _ in true }
            )
        }
        let hookCalled = MeasurementBox<Bool>()
        controller.filterLipsVoiceWords = { _, _, _ in
            hookCalled.set(true)
            return nil
        }

        await dictate(controller)

        XCTAssertEqual(hookCalled.get(), true)
        XCTAssertEqual(secondEarAsked.get(), true, "returning nil must not block Second Ear")
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Hello, world again today!"])
    }

    func testSubsetFromLipsHookDropsCutWordsAndBlocksSecondEarFromRestoringThem() async {
        let capture = FakeCapture()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
        let inserter = FakeInserter()
        let words = [
            ASRResult.Word(text: "Stranger", start: 0.08, end: 0.48, confidence: 0.4),
            ASRResult.Word(text: "Ship", start: 0.56, end: 0.96, confidence: 0.4),
            ASRResult.Word(text: "it", start: 0.96, end: 1.36, confidence: 0.4),
            ASRResult.Word(text: "today", start: 1.36, end: 1.60, confidence: 0.4),
            ASRResult.Word(text: "please.", start: 1.60, end: 1.84, confidence: 0.4),
        ]
        let recognized = ASRResult(
            text: "Stranger Ship it today please.",
            words: words,
            audioDuration: 2.0,
            processingDuration: 0.02,
            usedSpeakerConditioning: true
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in recognized },
            transcribeSamples: { _ in recognized },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        let secondEarAsked = MeasurementBox<Bool>()
        controller.secondEar = {
            SecondEarSource(
                taught: [],
                leavesYoOut: false,
                asksTheVoice: [],
                readers: [.english: { _ in
                    secondEarAsked.set(true)
                    return "Stranger Ship it today please."
                }],
                isEnglish: { _ in true }
            )
        }
        controller.filterLipsVoiceWords = { _, _, _ in [1, 2, 3, 4] }

        await dictate(controller)

        XCTAssertNil(secondEarAsked.get(), "Second Ear must never run after lips cut words")
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ship it today please."])
    }

    func testAllWordsCutRoutesToEndWordlessTakeWithLeftOutByLockAndHadWords() async {
        let capture = FakeCapture()
        // Quiet signal that SilentTakePolicy would discard if hadWords were false.
        await capture.setBufferedSamples([Float](repeating: 0.0, count: 32_000))
        let inserter = FakeInserter()
        let words = [
            ASRResult.Word(text: "bystander", start: 0.16, end: 0.64),
            ASRResult.Word(text: "chatter", start: 0.64, end: 1.20),
        ]
        let recognized = ASRResult(
            text: "bystander chatter",
            words: words,
            audioDuration: 2.0,
            processingDuration: 0.02,
            usedSpeakerConditioning: true
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in recognized },
            transcribeSamples: { _ in recognized },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.filterLipsVoiceWords = { _, _, _ in [] }

        var finished: [(text: String, leftOut: Bool)] = []
        controller.onTakeFinished = { text, _, _, leftOut, _ in
            finished.append((text, leftOut))
            return true
        }

        await dictate(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [], "all-cut take must insert nothing")
        XCTAssertEqual(finished.count, 1, "hadWords: true must keep the take in History rather than discarding as silence")
        XCTAssertEqual(finished.first?.text, "")
        XCTAssertEqual(finished.first?.leftOut, true)
    }

    func testLipsHookIsSkippedWhenWordTimingsAreMissingOrSpeakerConditioningDidNotRun() async {
        for (conditioned, words) in [(true, [ASRResult.Word]()), (false, [ASRResult.Word(text: "hi", start: 0.1, end: 0.4)])] {
            let capture = FakeCapture()
            await capture.setBufferedSamples([Float](repeating: 0.25, count: 32_000))
            let inserter = FakeInserter()
            let recognized = ASRResult(
                text: "Hi",
                words: words,
                audioDuration: 2.0,
                processingDuration: 0.02,
                usedSpeakerConditioning: conditioned
            )
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in recognized },
                transcribeSamples: { _ in recognized },
                inserter: inserter,
                overlay: FakeOverlay(),
                sounds: FakeSounds()
            )
            let hookCalled = MeasurementBox<Bool>()
            controller.filterLipsVoiceWords = { _, _, _ in
                hookCalled.set(true)
                return []
            }

            await dictate(controller)

            XCTAssertNil(hookCalled.get(), "conditioned=\(conditioned), words=\(words.count)")
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["Hi"])
        }
    }
}

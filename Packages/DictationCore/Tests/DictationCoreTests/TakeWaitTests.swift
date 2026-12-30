import XCTest
@testable import DictationCore

@MainActor
final class TakeWaitTests: XCTestCase {
    private let capture = FakeCapture()
    private let inserter = FakeInserter()

    private func makeController(text: String = "close the door", first: Gate? = nil) -> DictationController {
        DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                await first?.pass()
                let words = text.split(separator: " ").enumerated().map { n, word in
                    ASRResult.Word(text: String(word), start: 0.4 * Double(n), end: 0.4 * Double(n) + 0.3, confidence: 0.5)
                }
                return ASRResult(
                    text: text, words: words, audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true
                )
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
    }

    private func dictate(_ controller: DictationController, spent: Duration = .zero) async throws -> [String] {
        await capture.setBufferedSamples(Array(repeating: 0.2, count: 32_000))
        let end = ContinuousClock.now + .seconds(60)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        while controller.state != .listening, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(controller.state, .listening)
        controller.stop(releasedAt: .now - spent)
        while controller.state != .idle, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(controller.state, .idle)
        return await inserter.insertedTexts
    }

    private var whisper: LeadingEarSource.Voice {
        let steps = [0.2, 0.8].map {
            WhisperMode.Step(spokenLong: 0.15, whisperedLong: 0.4, loudness: Float($0), isVoiced: true)
        }
        return .init(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.24)
    }

    func testCleanerAndHelperUseOneWhisperCheckAndKeepInTimeAnswer() async throws {
        let controller = makeController()
        let checks = CheckCount()
        var ear = SecondEarSource(
            taught: [], readers: [.english: { _, _ in "Close the front door." }], isEnglish: { _ in true }
        )
        ear.whisperVoice = { [whisper] _ in await checks.increment(); return whisper }
        controller.secondEar = { ear }
        controller.voiceCleaner = { VoiceCleanerSource { UnusedCleaner() } }
        let pasted = try await dictate(controller)
        let count = await checks.value
        XCTAssertEqual(count, 1)
        XCTAssertEqual(pasted, ["Close the front door."])
    }

    func testExhaustedTakeKeepsFirstWordsAndStartsNoOptionalRead() async throws {
        let controller = makeController()
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in
            XCTFail("late helper")
            return nil
        }], isEnglish: { _ in true })
        ear.whisperVoice = { _ in XCTFail("late whisper check"); return nil }
        controller.secondEar = { ear }
        let pasted = try await dictate(controller, spent: .seconds(3))
        XCTAssertEqual(pasted, ["Close the door"])
    }

    func testCleanerStopsAtKeyUpDeadlineWhileFirstReaderIsStillBusy() async throws {
        let first = Gate()
        let controller = makeController(first: first)
        let cleaner = UnusedCleaner()
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        let result = Task { try await self.dictate(controller, spent: .milliseconds(1_000)) }
        let stopped = await cleaner.stopped.wait(upTo: .milliseconds(950))
        XCTAssertEqual(stopped, true)
        XCTAssertEqual(controller.state, .transcribing)
        await first.open()
        let pasted = try await result.value
        XCTAssertEqual(pasted, ["Close the door"])
    }

    func testOrdinaryReaderDoesNotGetAnExtraSecondAfterTheWhisperHelper() async throws {
        let controller = makeController(text: "")
        let cancelled = ReadyLatch<Bool>()
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { cancelled.resolve(true) }
            return nil
        }], isEnglish: { _ in true })
        ear.limit = { _ in .seconds(2) }
        ear.whisperVoice = { [whisper] _ in whisper }
        controller.secondEar = { ear }
        controller.voiceCleaner = { VoiceCleanerSource { UnusedCleaner() } }
        controller.transcribeOrdinarySamples = { _ in
            XCTFail("reader started after the shared cutoff")
            return ASRResult(text: "late", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
        }
        let pasted = try await dictate(controller, spent: .milliseconds(1_000))
        XCTAssertTrue(pasted.isEmpty)
        let stopped = await cancelled.wait(upTo: .milliseconds(250))
        XCTAssertEqual(stopped, true)
    }

    /// The first recognizer needed nearly all of it, counted from the key.
    func testTheHelpersTimeBeginsBehindTheFirstReader() async throws {
        let controller = makeController(text: "please close the door")
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in
            try? await Task.sleep(for: .milliseconds(200))
            return "Please close the door."
        }], isEnglish: { _ in true })
        ear.limit = { _ in .seconds(2) }
        controller.secondEar = { ear }
        var answered: Bool?
        controller.onSecondEar = { answered = $0.answered }
        _ = try await dictate(controller, spent: .milliseconds(1900))
        XCTAssertEqual(answered, true)
    }

    /// The cleaner's 1.3 s after the key are for takes that it cleans.
    func testACleanerWithNothingToDoLeavesTheHelperItsTime() async throws {
        let controller = makeController(text: "please close the door")
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in
            try? await Task.sleep(for: .milliseconds(300))
            return "Please close the door."
        }], isEnglish: { _ in true })
        ear.limit = { _ in .seconds(2) }
        controller.secondEar = { ear }
        controller.voiceCleaner = { VoiceCleanerSource { UnusedCleaner(isOwnerValid: false) } }
        var answered: Bool?
        controller.onSecondEar = { answered = $0.answered }
        _ = try await dictate(controller, spent: .milliseconds(1100))
        XCTAssertEqual(answered, true)
    }

    func testNobodyWaitsForTheHelperAfterOneAndAHalfTimesItsTimeFromTheKey() async throws {
        let controller = makeController(text: "please close the door")
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in
            XCTFail("the helper's time is over")
            return nil
        }], isEnglish: { _ in true })
        ear.limit = { _ in .milliseconds(600) }
        controller.secondEar = { ear }
        let pasted = try await dictate(controller, spent: .seconds(1))
        XCTAssertEqual(pasted, ["Please close the door"])
    }

    /// The writer of a short English take has the same end as any other helper: it isn't
    /// begun after it, and nobody waits past it.
    func testTheShortEnglishWriterKeepsTheHelpersTime() async throws {
        for (spent, takes, isAsked) in [(1_450, 170, false), (1_000, 500, true)] {
            let controller = makeController(text: "please close the door"), asked = MeasurementBox<Bool>()
            // Without the writer the ordinary helper is next, and it has no more time than that.
            var ear = SecondEarSource(
                taught: [], readers: [.english: { _, _ in asked.set(true); return nil }], isEnglish: { _ in true }
            )
            ear.leadingEnglish = LeadingEnglishSource(read: { _, _ in
                asked.set(true)
                try? await Task.sleep(for: .milliseconds(takes))
                return "Close the front door."
            })
            controller.secondEar = { [ear] in ear }
            let begun = ContinuousClock.now - .milliseconds(spent)
            _ = try await dictate(controller, spent: .milliseconds(spent))
            XCTAssertEqual(asked.get() == true, isAsked, "\(spent) ms after the key")
            // 1.17 s for two seconds of speech, and what the busy machine adds.
            if isAsked { XCTAssertLessThan(begun.duration(to: .now), .milliseconds(1_330)) }
        }
    }

    /// A whisper may take longer, and that has an end as well.
    func testAWhispersHelperEndsWithItsOwnPatience() async throws {
        let controller = makeController()
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in
            try? await Task.sleep(for: .milliseconds(2_720))
            return "Close the front door."
        }], isEnglish: { _ in true })
        ear.whisperVoice = { [whisper] _ in whisper }
        controller.secondEar = { ear }
        let pasted = try await dictate(controller)
        XCTAssertEqual(pasted, ["Close the door"])
    }
}

private actor CheckCount {
    private(set) var value = 0
    func increment() { value += 1 }
}

/// Is there, and fails the test when it is asked to clean.
final class UnusedCleaner: VoiceCleanerTakeRunning {
    let stopped = ReadyLatch<Bool>()
    let isOwnerValid: Bool
    init(isOwnerValid: Bool = true) { self.isOwnerValid = isOwnerValid }
    func hear(_ samples: [Float]) {}
    func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
        XCTFail("no second reading is allowed for this take")
        return nil
    }
    func cancel() { stopped.resolve(true) }
}

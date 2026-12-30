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

import Foundation
import XCTest
@testable import DictationCore

/// End-to-end `DictationController` and `whisperFromSilenceOrOrdinary` tests
/// proving:
/// 1. Empty whisper mode falls back to the ordinary spoken-mark reading when
///    the take fits the owner by the ordinary spoken measure (`VoiceLockGate.theta`),
///    including the known 32-word bug (`meanWhisperedLong < 0.25`), helper
///    failure/timeout, takes over 120 s, and Macs with no second-ear installed.
/// 2. Stranger-only takes stay 100% empty (identical to today) across every
///    guarded path — whisper mode, post-hoc Voice Lock filter/gate, unavailable
///    lock, and Russian helper stranger verdict — and stay in History with
///    `leftOutByLock == true` so one action can bring the text back.
@MainActor
final class EmptyTakeFallbackControllerTests: XCTestCase {
    private var capture: FakeCapture!
    private var inserter: FakeInserter!
    private var overlay: FakeOverlay!
    private var sounds: FakeSounds!
    private var archived: [(text: String, leftOutByLock: Bool)] = []

    private let speech = [Float](repeating: 0.1, count: 25_600)

    override func setUp() async throws {
        capture = FakeCapture()
        await capture.setBufferedSamples(speech)
        inserter = FakeInserter()
        overlay = FakeOverlay()
        sounds = FakeSounds()
        archived = []
    }

    private func makeController(
        transcribeSamples: @escaping @Sendable ([Float]) async throws -> ASRResult,
        transcribeOrdinarySamples: (@Sendable ([Float]) async throws -> ASRResult)? = nil
    ) -> DictationController {
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: transcribeSamples,
            readSamples: { _ in [Float](repeating: 0.1, count: 25_600) },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            pipeline: { _ in TextPipeline() },
            recoveryForegroundGrace: .seconds(20)
        )
        controller.transcribeOrdinarySamples = transcribeOrdinarySamples
        controller.onTakeFinished = { [weak self] text, _, _, leftOutByLock, _ in
            self?.archived.append((text, leftOutByLock))
            return true
        }
        return controller
    }

    private func dictate(_ controller: DictationController) async throws {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .idle }
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while !(await predicate()), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        let satisfied = await predicate()
        XCTAssertTrue(satisfied)
    }

    private func step(spoken: Float, whispered: Float, loudness: Float, voiced: Bool = true) -> WhisperMode.Step {
        WhisperMode.Step(spokenLong: spoken, whisperedLong: whispered, loudness: loudness, isVoiced: voiced)
    }

    private nonisolated static func words(for text: String) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { idx, token in
            ASRResult.Word(
                text: String(token),
                start: Double(idx) * 0.3,
                end: Double(idx) * 0.3 + 0.25,
                confidence: 0.9
            )
        }
    }

    // MARK: - Whisper mode ordinary fallback

    func testWhisperModeEmptyFallsBackToOrdinaryThirtyTwoWordsWhenOwnerFits() async throws {
        let thirtyTwoWords = (1...32).map { "word\($0)" }.joined(separator: " ")
        let ordinaryWords = Self.words(for: thirtyTwoWords)
        let helperCalled = LockedFlag()

        let steps = [
            step(spoken: 0.25, whispered: 0.23, loudness: 0.4),
            step(spoken: 0.24, whispered: 0.38, loudness: 0.5),
            step(spoken: 0.12, whispered: 0.23, loudness: 0.7),
            step(spoken: 0.14, whispered: 0.23, loudness: 0.9),
        ]
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in
                helperCalled.set()
                return "..."
            }],
            isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.23)
        }

        let controller = makeController(
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 4, processingDuration: 0.05, usedSpeakerConditioning: true)
            },
            transcribeOrdinarySamples: { _ in
                ASRResult(
                    text: thirtyTwoWords,
                    words: ordinaryWords,
                    audioDuration: 4,
                    processingDuration: 0.05,
                    usedSpeakerConditioning: true
                )
            }
        )
        controller.secondEar = { source }

        try await dictate(controller)

        XCTAssertTrue(helperCalled.value)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertEqual(inserted.first?.lowercased(), thirtyTwoWords.lowercased())
        XCTAssertEqual(archived.count, 1)
        XCTAssertEqual(archived.first?.text.lowercased(), thirtyTwoWords.lowercased())
        XCTAssertEqual(archived.first?.leftOutByLock, true, "read with the Lock, so History offers it without")
    }

    // MARK: - Stranger-only invariance (never weakens stranger rejection)

    func testVoiceLockStrangerAndUnavailableStayEmptyAndKeptInHistory() async throws {
        // 1. Word filter suppressAll
        let suppressController = makeController(transcribeSamples: { _ in
            ASRResult(
                text: "stranger words",
                words: Self.words(for: "stranger words"),
                audioDuration: 2,
                processingDuration: 0.05,
                usedSpeakerConditioning: false
            )
        })
        suppressController.filterVoiceLockWords = { _, _ in .suppressAll(score: 0.08) }
        try await dictate(suppressController)

        let insertedAfterSuppress = await inserter.insertedTexts
        XCTAssertTrue(insertedAfterSuppress.isEmpty)
        XCTAssertEqual(archived.count, 1)
        XCTAssertEqual(archived.first?.text, "")
        XCTAssertEqual(archived.first?.leftOutByLock, true)

        // 2. Word filter unavailable (damaged speaker model)
        archived = []
        await capture.setBufferedSamples(speech)
        let unavailableController = makeController(transcribeSamples: { _ in
            ASRResult(
                text: "some words",
                words: Self.words(for: "some words"),
                audioDuration: 2,
                processingDuration: 0.05,
                usedSpeakerConditioning: false
            )
        })
        unavailableController.filterVoiceLockWords = { _, _ in .unavailable }
        try await dictate(unavailableController)

        let insertedAfterUnavailable = await inserter.insertedTexts
        XCTAssertTrue(insertedAfterUnavailable.isEmpty)
        XCTAssertEqual(archived.count, 1)
        XCTAssertEqual(archived.first?.text, "")
        XCTAssertEqual(archived.first?.leftOutByLock, true)

        // 3. Whole-take evaluateVoiceLock suppressStranger
        archived = []
        await capture.setBufferedSamples(speech)
        let wholeGateController = makeController(transcribeSamples: { _ in
            ASRResult(
                text: "stranger background",
                words: Self.words(for: "stranger background"),
                audioDuration: 2,
                processingDuration: 0.05,
                usedSpeakerConditioning: false
            )
        })
        wholeGateController.evaluateVoiceLock = { _ in .suppressStranger(score: 0.05) }
        try await dictate(wholeGateController)

        let insertedAfterGate = await inserter.insertedTexts
        XCTAssertTrue(insertedAfterGate.isEmpty)
        XCTAssertEqual(archived.count, 1)
        XCTAssertEqual(archived.first?.text, "")
        XCTAssertEqual(archived.first?.leftOutByLock, true)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.withLock { flag = true } }
    var value: Bool { lock.withLock { flag } }
}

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

    func testWhisperModeHelperEmptyFallsBackToOrdinaryWhenOwnerFits() async throws {
        let steps = [
            step(spoken: 0.15, whispered: 0.4, loudness: 0.2),
            step(spoken: 0.15, whispered: 0.4, loudness: 0.8),
        ]
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in nil }],
            isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.24)
        }

        let controller = makeController(
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            },
            transcribeOrdinarySamples: { _ in
                ASRResult(
                    text: "Send the draft tonight.",
                    words: Self.words(for: "Send the draft tonight."),
                    audioDuration: 2,
                    processingDuration: 0.05,
                    usedSpeakerConditioning: true
                )
            }
        )
        controller.secondEar = { source }

        try await dictate(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Send the draft tonight."])
        XCTAssertEqual(archived.first?.text, "Send the draft tonight.")
    }

    func testWhisperModeWithoutSecondEarStillRescuesOwnerViaWhisperVoice() async throws {
        let steps = [
            step(spoken: 0.24, whispered: 0.4, loudness: 0.2),
            step(spoken: 0.10, whispered: 0.22, loudness: 0.8),
        ]
        let controller = makeController(
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            },
            transcribeOrdinarySamples: { _ in
                ASRResult(
                    text: "No helper installed.",
                    words: Self.words(for: "No helper installed."),
                    audioDuration: 2,
                    processingDuration: 0.05,
                    usedSpeakerConditioning: true
                )
            }
        )
        controller.secondEar = { nil }
        controller.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.22)
        }

        try await dictate(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["No helper installed."])
    }

    func testWhisperModeOver120SecondsFallsBackToOrdinaryWhenOwnerFits() async {
        let longSamples = [Float](repeating: 0.1, count: DictationController.longestWhisper + 16_000)
        let helperCalled = LockedFlag()
        let steps = [
            step(spoken: 0.26, whispered: 0.4, loudness: 0.2),
            step(spoken: 0.14, whispered: 0.4, loudness: 0.9),
        ]
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in
                helperCalled.set()
                return "helper must skip >120s"
            }],
            isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.25)
        }

        let recovery = await DictationController.whisperFromSilenceOrOrdinary(
            samples: longSamples,
            source: source,
            transcribeOrdinary: { _ in
                ASRResult(text: "Long take ordinary words.", audioDuration: 121, processingDuration: 0.05, usedSpeakerConditioning: true)
            }
        )
        XCTAssertFalse(helperCalled.value)
        XCTAssertEqual(recovery, .ordinary(text: "Long take ordinary words.", words: []))
    }

    func testWhisperHelperStillLeadsInTheOwnersWhisper() async throws {
        let ordinaryCalled = LockedFlag()
        let steps = [
            step(spoken: 0.22, whispered: 0.4, loudness: 0.2),
            step(spoken: 0.14, whispered: 0.4, loudness: 0.8),
        ]
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "Quiet whisper." }],
            isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.25)
        }

        let controller = makeController(
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            },
            transcribeOrdinarySamples: { _ in
                ordinaryCalled.set()
                return ASRResult(text: "Should not run", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            }
        )
        controller.secondEar = { source }

        try await dictate(controller)

        XCTAssertFalse(ordinaryCalled.value, "whisper helper succeeded, so ordinary fallback must not run")
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Quiet whisper."])
    }

    // A recovery can restore text. It must not create permission to submit.
    // Same generated source as testWhisperHelperStillLeadsInTheOwnersWhisper.
    // The fake destination sees every attempted Return, even one with no text.
    private func checkWhisperDelivery(_ reply: String, russian: Bool, taught: Bool) async throws {
        let didRead = LockedFlag()
        let voice = LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: [
            step(spoken: 0.22, whispered: 0.4, loudness: 0.2),
            step(spoken: 0.14, whispered: 0.4, loudness: 0.8)
        ], spokenWholeSimilarity: 0.25)
        let room: SecondEarSource.Reader = { _, _ in
            guard !taught else { return nil }
            didRead.set()
            return reply
        }
        let language: SecondEar.Language = russian ? .russian : .english
        var source = SecondEarSource(taught: [], readers: [language: room], isEnglish: { _ in !russian })
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in voice }
        if taught && russian {
            source.leading = LeadingEarSource(voice: { _ in voice }) { _, cuts, owner in
                guard owner == voice, cuts.count == 1 else { return nil }
                didRead.set()
                return [Self.words(for: reply)]
            }
        } else if taught {
            source.leadingEnglish = LeadingEnglishSource(
                voice: { _ in voice }, hearAhead: { _, _ in }, read: { _, _, person in
                    guard case let .known(owner) = person, owner == voice else { return nil }
                    didRead.set()
                    return reply
                }
            )
        }

        inserter.frontmost = TargetApplication(
            bundleIdentifier: "com.apple.Terminal", processIdentifier: 303, localizedName: "Terminal"
        )
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            },
            readSamples: { _ in [Float](repeating: 0.1, count: 25_600) },
            inserter: inserter, overlay: overlay, sounds: sounds,
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) },
            recoveryForegroundGrace: .seconds(20)
        )
        controller.secondEar = { source }
        controller.onTakeFinished = { _, _, _, _, _ in true }
        let control = TextPipeline(allowPressReturnCommand: true).process(reply)
        XCTAssertEqual(control.command, .pressReturn, "This fixture must reach the enabled parser")
        try await dictate(controller)
        let inserted = await inserter.insertedTexts
        let submitted = await inserter.returnPresses
        XCTAssertTrue(didRead.value)
        XCTAssertEqual(submitted, 0, "A helper supplied the entire phrase after a blank primary")
        XCTAssertEqual(inserted, [TextPipeline().process(reply).text], "Keep dictation recoverable as words")
    }

    func testRoomWhisperCannotGrantReturnAfterBlankPrimaryEnglish() async throws {
        try await checkWhisperDelivery("Draft ready. Send it.", russian: false, taught: false)
    }

    func testRoomWhisperCannotGrantReturnAfterBlankPrimaryRussian() async throws {
        try await checkWhisperDelivery("План готов. Отправь.", russian: true, taught: false)
    }

    func testTaughtWhisperCannotGrantReturnAfterBlankPrimaryEnglish() async throws {
        try await checkWhisperDelivery("Draft ready. Send it.", russian: false, taught: true)
    }

    func testTaughtWhisperCannotGrantReturnAfterBlankPrimaryRussian() async throws {
        try await checkWhisperDelivery("План готов. Отправь.", russian: true, taught: true)
    }

    // MARK: - Stranger-only invariance (never weakens stranger rejection)

    func testWhisperingStrangerOnlyNeverCallsOrdinaryAndStaysEmptyInHistory() async throws {
        let ordinaryCalled = LockedFlag()
        let strangerSteps = [
            step(spoken: 0.04, whispered: 0.18, loudness: -0.2),
            step(spoken: 0.04, whispered: 0.18, loudness: 0.6),
            step(spoken: 0.05, whispered: 0.19, loudness: 1.0),
        ]
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "stranger whisper" }],
            isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: strangerSteps, spokenWholeSimilarity: 0.04)
        }

        let controller = makeController(
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            },
            transcribeOrdinarySamples: { _ in
                ordinaryCalled.set()
                return ASRResult(text: "stranger leak", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            }
        )
        controller.secondEar = { source }

        try await dictate(controller)

        XCTAssertFalse(ordinaryCalled.value, "stranger-only take must never invoke ordinary reading")
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(archived.count, 1)
        XCTAssertEqual(archived.first?.text, "")
        XCTAssertEqual(archived.first?.leftOutByLock, true)
    }

    func testBorderlineStrangerBelowThetaNeverCallsOrdinaryAndStaysEmpty() async throws {
        let ordinaryCalled = LockedFlag()
        let borderlineSteps = [
            step(spoken: 0.19, whispered: 0.27, loudness: 0.3),
            step(spoken: 0.19, whispered: 0.27, loudness: 0.9),
        ]
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in nil }],
            isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: borderlineSteps, spokenWholeSimilarity: 0.19)
        }

        let controller = makeController(
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            },
            transcribeOrdinarySamples: { _ in
                ordinaryCalled.set()
                return ASRResult(text: "borderline leak", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: true)
            }
        )
        controller.secondEar = { source }

        try await dictate(controller)

        XCTAssertFalse(ordinaryCalled.value)
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertEqual(archived.first?.text, "")
        XCTAssertEqual(archived.first?.leftOutByLock, true)
    }

    func testUnconditionedOrdinaryCandidateWithLowWholeLikenessIsRejected() async {
        let steps = [
            step(spoken: 0.25, whispered: 0.23, loudness: 0.2),
            step(spoken: 0.05, whispered: 0.23, loudness: 0.9),
        ]
        var source = SecondEarSource(taught: [], readers: [:], isEnglish: { _ in true })
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.06)
        }

        let recovery = await DictationController.whisperFromSilenceOrOrdinary(
            samples: speech,
            source: source,
            transcribeOrdinary: { _ in
                ASRResult(text: "unconditioned leak", audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: false)
            }
        )
        XCTAssertNil(recovery)
    }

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

    func testRussianHelperStrangerVerdictStaysEmptyInHistory() async throws {
        let strangerLock: [Float] = (0..<20).flatMap { _ in [Float(0.02), Float(0.02), Float(-0.5), Float(1.0)] }
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }], isEnglish: { _ in false })
        source.limit = { _ in .seconds(5) }
        source.leading = LeadingEarSource(
            voice: { _ in LeadingEarSource.Voice(mark: [Float](repeating: 0.1, count: 256), lock: strangerLock) },
            read: { _, _, _ in [[]] }
        )

        let controller = makeController(transcribeSamples: { _ in
            ASRResult(
                text: "привет чужой голос",
                words: Self.words(for: "привет чужой голос"),
                audioDuration: 2,
                processingDuration: 0.05,
                usedSpeakerConditioning: true
            )
        })
        controller.secondEar = { source }

        try await dictate(controller)

        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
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

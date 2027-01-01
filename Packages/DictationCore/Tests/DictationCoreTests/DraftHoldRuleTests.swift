import XCTest
@testable import DictationCore

/// Verifies the unified calibrated `DraftHoldRule` (pure boundaries + end-to-end
/// `DictationController` integration) across normal speech, short replies,
/// silent-owner bystanders, whispers, changed microphones, and very quiet takes.
@MainActor
final class DraftHoldRuleTests: XCTestCase {
    private nonisolated static let normalWords = "see you all at the station on friday"
    private nonisolated static let normalTone: [Float] = {
        let count = 3 * 16_000
        return (0..<count).map { i in 0.2 * sinf(2 * .pi * 200 * Float(i) / 16_000) }
    }()
    private nonisolated static let veryQuietTone: [Float] = {
        let count = 3 * 16_000
        // Peak 0.004 -> ~-51 dBFS (< -45 dBFS absolute quiet ceiling).
        return (0..<count).map { i in 0.004 * sinf(2 * .pi * 200 * Float(i) / 16_000) }
    }()

    // MARK: - Pure rule boundary tests

    /// Whoever reads the card knows nothing of likeness and thresholds: it says that Ramble
    /// doubts, and that nothing was pasted.
    func testWhateverRambleDoubtsItSaysOnePlainSentence() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            // A guess of the lips doubts what was said, and not who said it.
            let other: Set<DraftHoldReason> = [.bystanderSuspect, .onlyLips]
            let doubts = DraftHoldReason.allCases.filter { !other.contains($0) }.map(DraftHoldRule.noticeMessage)
            XCTAssertEqual(Set(doubts).count, 1, language.rawValue)
            XCTAssertTrue(doubts[0].hasSuffix(L10n.tr("Not pasted.")), "\(language): \(doubts[0])")
            for reason in other { XCTAssertNotEqual(doubts[0], DraftHoldRule.noticeMessage(for: reason), language.rawValue) }
            XCTAssertTrue(DraftHoldRule.noticeMessage(for: .onlyLips).hasSuffix(L10n.tr("Not pasted.")), language.rawValue)
        }
        L10n.shared.language = .english
        XCTAssertEqual(DraftHoldRule.noticeMessage(for: .unverifiedWhisper), "Ramble isn’t sure that was you. Not pasted.")
    }

    func testEmptyAndConfirmedSilenceReturnSilent() {
        XCTAssertEqual(DraftHoldRule.decide(DraftHoldInput(spokenText: "")), .silent)
        XCTAssertEqual(DraftHoldRule.decide(DraftHoldInput(spokenText: "   ... — ! ")), .silent)
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: Self.normalWords, isConfirmedSilence: true, recordedLikeness: 0.9)),
            .silent
        )
    }

    func testVoiceLockOffAndAcceptedCameraAlwaysPaste() {
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isVoiceLockActive: false,
                isWhisperModeActive: true,
                recordedLikeness: 0.05,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false
            )),
            .paste
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isVoiceLockActive: true,
                acceptedFromCamera: true,
                isWhisperModeActive: true,
                recordedLikeness: 0.05
            )),
            .paste
        )
    }

    func testNormalLengthCalibratedThresholds() {
        // Below 0.28 -> bystanderSuspect (never erased!)
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: Self.normalWords, recordedLikeness: 0.2799, voicedSeconds: 3.0)),
            .holdForReview(.bystanderSuspect)
        )
        // [0.28, 0.38) -> borderlineSimilarity
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: Self.normalWords, recordedLikeness: 0.28, voicedSeconds: 3.0)),
            .holdForReview(.borderlineSimilarity)
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: Self.normalWords, recordedLikeness: 0.3799, voicedSeconds: 3.0)),
            .holdForReview(.borderlineSimilarity)
        )
        // >= 0.38 -> paste (works for Russian and any Unicode language too!)
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: Self.normalWords, recordedLikeness: 0.38, voicedSeconds: 3.0)),
            .paste
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: "увидимся все вместе на вокзале завтра", recordedLikeness: 0.38, voicedSeconds: 3.0)),
            .paste
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: "увидимся все вместе на вокзале завтра", recordedLikeness: 0.35, voicedSeconds: 3.0)),
            .holdForReview(.borderlineSimilarity)
        )
        // Cleaned likeness rescues a noisy owner take.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: Self.normalWords, recordedLikeness: 0.20, cleanedLikeness: 0.42, voicedSeconds: 3.0)),
            .paste
        )
    }

    func testShortRepliesRequireElevatedConfirmation() {
        // 1-4 words use 0.50 floor regardless of duration.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: "Yes", recordedLikeness: 0.4999, voicedSeconds: 2.0)),
            .holdForReview(.shortUtteranceUncertain)
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: "Yes", recordedLikeness: 0.50, voicedSeconds: 2.0)),
            .paste
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: "Да, конечно", recordedLikeness: 0.20, voicedSeconds: 0.9)),
            .holdForReview(.bystanderSuspect)
        )
        // Short voiced duration (< 1.5 s) also triggers short confirmation even with 5 words.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: "one two three four five", recordedLikeness: 0.45, voicedSeconds: 1.49)),
            .holdForReview(.shortUtteranceUncertain)
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(spokenText: "one two three four five", recordedLikeness: 0.45, voicedSeconds: 1.50)),
            .paste
        )
    }

    func testWhispersNeverAutoPasteWithoutSpokenAnchorOrCameraConfirmation() {
        // High whispered-mark likeness alone (0.85) MUST STILL HOLD when spokenLikeness is absent or weak!
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isWhisperModeActive: true,
                recordedLikeness: 0.85,
                spokenLikeness: nil
            )),
            .holdForReview(.unverifiedWhisper)
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isWhisperModeActive: true,
                recordedLikeness: 0.85,
                spokenLikeness: 0.4999
            )),
            .holdForReview(.unverifiedWhisper)
        )
        // Strong spoken-anchor match (>= 0.50) on a proven mic confirms owner whisper.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isWhisperModeActive: true,
                recordedLikeness: 0.85,
                spokenLikeness: 0.50
            )),
            .paste
        )
        // Unproven changed mic overrides even spokenLikeness >= 0.50 for whispers.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isWhisperModeActive: true,
                spokenLikeness: 0.65,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false
            )),
            .holdForReview(.unverifiedWhisper)
        )
        // Acoustic whisper detection without whispered mark also holds unless spokenLikeness >= 0.50.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isWhisperAudio: true,
                recordedLikeness: 0.45,
                spokenLikeness: 0.45
            )),
            .holdForReview(.unverifiedWhisper)
        )
    }

    func testChangedMicrophoneLowersTrustAndNeverFailsOpen() {
        // Unproven new mic: nil score MUST hold (never fail open!).
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: nil,
                voicedSeconds: 3.0,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false
            )),
            .holdForReview(.microphoneChanged)
        )
        // Borderline 0.45 holds on unproven changed mic.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: 0.4999,
                voicedSeconds: 3.0,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false
            )),
            .holdForReview(.microphoneChanged)
        )
        // Clear owner >= 0.50 pastes on unproven changed mic.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: 0.50,
                voicedSeconds: 3.0,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false
            )),
            .paste
        )
        // Once UsualVoice proves the new mic, normal 0.38 bar applies.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: 0.42,
                voicedSeconds: 3.0,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: true
            )),
            .paste
        )
    }

    func testVeryQuietTakesHoldWhenAmbiguousOrUnscoredAndNeverErase() {
        // Relative drop >= 12 dB below ownLoudnessDBFS.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: nil,
                voicedSeconds: 3.0,
                ownLoudnessDBFS: -22.0,
                takeLoudnessDBFS: -34.0
            )),
            .holdForReview(.veryQuietAmbiguous)
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: 0.4499,
                voicedSeconds: 3.0,
                ownLoudnessDBFS: -22.0,
                takeLoudnessDBFS: -34.0
            )),
            .holdForReview(.veryQuietAmbiguous)
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: 0.45,
                voicedSeconds: 3.0,
                ownLoudnessDBFS: -22.0,
                takeLoudnessDBFS: -34.0
            )),
            .paste
        )
        // Absolute floor (< -45 dBFS) when ownLoudnessDBFS is unknown.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: 0.40,
                voicedSeconds: 3.0,
                ownLoudnessDBFS: nil,
                takeLoudnessDBFS: -46.0
            )),
            .holdForReview(.veryQuietAmbiguous)
        )
        // Short + very quiet requires max(0.45, 0.50) = 0.50.
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: "Okay",
                recordedLikeness: 0.47,
                voicedSeconds: 1.0,
                ownLoudnessDBFS: -22.0,
                takeLoudnessDBFS: -36.0
            )),
            .holdForReview(.veryQuietAmbiguous)
        )
    }

    func testNonFiniteValuesAreHandledSafely() {
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: .nan,
                cleanedLikeness: .infinity,
                voicedSeconds: 3.0
            )),
            .paste
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                isWhisperModeActive: true,
                spokenLikeness: .nan
            )),
            .holdForReview(.unverifiedWhisper)
        )
        XCTAssertEqual(
            DraftHoldRule.decide(DraftHoldInput(
                spokenText: Self.normalWords,
                recordedLikeness: .nan,
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false
            )),
            .holdForReview(.microphoneChanged)
        )
    }

    // MARK: - End-to-end DictationController integration

    private struct ControllerOutcome {
        var typed: [String] = []
        var finished: [FinishedTake] = []
        var notices: [DictationNotice] = []
        var waiting: String?
    }

    private func runController(
        text: String,
        words: [ASRResult.Word] = [],
        samples: [Float] = normalTone,
        isLocked: Bool = true,
        strangerAlone: Bool = false,
        wordFilter: VoiceLockWordFilterResult? = nil,
        source: DraftHoldSource,
        secondEar: SecondEarSource? = nil,
        ownLoudness: Double? = nil,
        inputLevel: Double? = nil
    ) async throws -> ControllerOutcome {
        let capture = FakeCapture()
        await capture.setBufferedSamples(samples)
        let inserter = FakeInserter()
        let disposer = RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 })
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 3, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: text,
                    words: words,
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0,
                    usedSpeakerConditioning: isLocked, strangerAlone: strangerAlone
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            disposer: disposer,
            pipeline: { _ in TextPipeline() }
        )
        controller.draftHoldSource = { _, _ in source }
        if let wordFilter {
            controller.filterVoiceLockWords = { _, _ in wordFilter }
        }
        if let secondEar {
            controller.secondEar = { secondEar }
        }
        controller.takeMicrophone = { "desk" }
        controller.voiceSampleDate = { _ in Date(timeIntervalSince1970: 1_000) }
        if let inputLevel {
            controller.inputLevel = { inputLevel }
        }
        if let ownLoudness {
            controller.ownLoudness = { _, _ in ownLoudness }
        }
        var out = ControllerOutcome()
        controller.onFinishedTake = { take in
            out.finished.append(take)
            return true
        }
        controller.onNotice = { out.notices.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .idle)
        out.typed = await inserter.insertedTexts
        out.waiting = controller.pendingRecovery?.text
        return out
    }

    func testControllerHoldsShortRussianReplyAndNeverErases() async throws {
        let held = try await runController(
            text: "Да, отлично",
            source: DraftHoldSource(recordedLikeness: { _ in 0.42 })
        )
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.finished.count, 1)
        XCTAssertEqual(held.finished.first?.text, "Да, отлично")
        XCTAssertEqual(held.finished.first?.isOtherVoice, true)
        XCTAssertEqual(held.finished.first?.holdReason, .shortUtteranceUncertain)
        XCTAssertNil(held.waiting, "nobody is asked")
        XCTAssertEqual(held.notices.first?.holdReason, .shortUtteranceUncertain)

        let pasted = try await runController(
            text: "Да, отлично",
            source: DraftHoldSource(recordedLikeness: { _ in 0.62 })
        )
        XCTAssertEqual(pasted.typed, ["Да, отлично"])
        XCTAssertNil(pasted.finished.first?.holdReason)

        // The same where Voice Lock listens to the words instead of inside the recognizer.
        let heldAfterwards = try await runController(
            text: "Да, отлично", isLocked: false, wordFilter: .passThrough(.speakerMatched),
            source: DraftHoldSource(recordedLikeness: { _ in 0.42 })
        )
        XCTAssertEqual(heldAfterwards.typed, [])
        XCTAssertEqual(heldAfterwards.finished.first?.holdReason, .shortUtteranceUncertain)
        let notCompared = try await runController(
            text: "Да, отлично", isLocked: false, wordFilter: .passThrough(.profileNotReady),
            source: DraftHoldSource(recordedLikeness: { _ in 0.42 })
        )
        XCTAssertEqual(notCompared.typed, ["Да, отлично"])
        XCTAssertTrue(pasted.notices.isEmpty)
    }

    func testAStrangerAloneLeavesNoDraftEvenWhenReviewIsOn() async throws {
        let held = try await runController(
            text: Self.normalWords, strangerAlone: true,
            source: DraftHoldSource(recordedLikeness: { _ in 0.1 })
        )
        XCTAssertTrue(held.typed.isEmpty)
        XCTAssertEqual(held.finished.map(\.text), [""])
        XCTAssertEqual(held.finished.first?.voiceWasRefused, true)
        XCTAssertNil(held.finished.first?.holdReason)
        XCTAssertNil(held.waiting)
    }

    func testControllerHoldsUnverifiedWhisperEvenWhenWhisperedMarkMatched() async throws {
        // WhisperMode active (whisperedLong = 0.80, spokenLong = 0.20), spoken anchor weak (0.22).
        let steps = Array(repeating: WhisperMode.Step(
            spokenLong: 0.20, whisperedLong: 0.80, loudness: 0, isVoiced: true
        ), count: 35)
        let rows: [Float] = (0..<35).flatMap { _ in [0.65, 0.65, 0, 1] }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: rows, whisperSteps: steps) }

        let held = try await runController(
            text: Self.normalWords, strangerAlone: true,
            source: DraftHoldSource(
                recordedLikeness: { _ in 0.80 },
                spokenLikeness: { _ in 0.22 }
            ),
            secondEar: ear
        )
        XCTAssertEqual(held.typed, [], "unverified whisper must never auto-paste")
        XCTAssertEqual(held.finished.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(held.finished.first?.text, "See you all at the station on friday")
        XCTAssertNil(held.waiting, "nobody is asked")
    }

    func testControllerHoldsUnprovenChangedMicWithoutFailingOpen() async throws {
        let heldNoScore = try await runController(
            text: Self.normalWords,
            isLocked: false,
            source: DraftHoldSource(
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false,
                recordedLikeness: { _ in nil }
            )
        )
        XCTAssertEqual(heldNoScore.typed, [])
        XCTAssertEqual(heldNoScore.finished.first?.holdReason, .microphoneChanged)
        XCTAssertNil(heldNoScore.waiting, "nobody is asked")

        let heldBorderline = try await runController(
            text: Self.normalWords,
            source: DraftHoldSource(
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false,
                recordedLikeness: { _ in 0.44 }
            )
        )
        XCTAssertEqual(heldBorderline.typed, [])
        XCTAssertEqual(heldBorderline.finished.first?.holdReason, .microphoneChanged)

        let pastedStrong = try await runController(
            text: Self.normalWords,
            source: DraftHoldSource(
                microphoneChanged: true,
                usualVoiceProvenOnActiveMic: false,
                recordedLikeness: { _ in 0.60 }
            )
        )
        XCTAssertEqual(pastedStrong.typed, ["See you all at the station on friday"])
    }

    func testControllerHoldsVeryQuietAmbiguousTakeInsteadOfErasingOrAutoPasting() async throws {
        let held = try await runController(
            text: Self.normalWords,
            samples: Self.veryQuietTone,
            source: DraftHoldSource(
                recordedLikeness: { _ in 0.40 }
            )
        )
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.finished.first?.holdReason, .veryQuietAmbiguous)
        XCTAssertEqual(held.finished.first?.text, "See you all at the station on friday")
        XCTAssertNil(held.waiting, "nobody is asked")
    }

    func testControllerRoutesOthersOnlyToHoldInsteadOfErasingWhenDraftHoldActive() async throws {
        let quietSamples = [Float](repeating: 0.01, count: 80 * 1_280) // 6.4s at -40 dBFS
        let steps = Array(repeating: WhisperMode.Step(
            spokenLong: 0.18, whisperedLong: 0.10, loudness: 0, isVoiced: true
        ), count: 80)
        let rows: [Float] = (0..<80).flatMap { _ in [0.15, 0.18, 0, 1] }
        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        ear.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: rows, whisperSteps: steps) }

        let held = try await runController(
            text: "the numbers for next week",
            samples: quietSamples,
            source: DraftHoldSource(
                ownLoudnessDBFS: -20.0,
                recordedLikeness: { _ in 0.18 }
            ),
            secondEar: ear,
            ownLoudness: -20.0,
            inputLevel: -6.0
        )
        XCTAssertEqual(held.typed, [], "bystander must not be auto-pasted")
        XCTAssertEqual(held.finished.first?.text, "The numbers for next week", "words must NEVER be erased")
        XCTAssertEqual(held.finished.first?.isOtherVoice, true)
        XCTAssertEqual(held.finished.first?.holdReason, .bystanderSuspect)
        XCTAssertNil(held.waiting, "nobody is asked")
    }

    func testControllerDraftHoldExcludesWordFilterRejectedAudio() async throws {
        // 0.0-2.0 s: rejected bystander speech; 2.0-3.0 s: accepted short owner reply.
        let bystanderSamples = (0..<32_000).map { i in 0.02 * sinf(2 * .pi * 150 * Float(i) / 16_000) }
        let ownerSamples = (0..<16_000).map { i in 0.25 * sinf(2 * .pi * 220 * Float(i) / 16_000) }
        let mixed = bystanderSamples + ownerSamples
        let words: [ASRResult.Word] = [
            .init(text: "somebody", start: 0.0, end: 1.0),
            .init(text: "else", start: 1.0, end: 2.0),
            .init(text: "Да,", start: 2.0, end: 2.5),
            .init(text: "отлично", start: 2.5, end: 3.0),
        ]
        let scoredLength = MeasurementBox<Int>()
        let analyzedLength = MeasurementBox<Int>()
        let whisperLength = MeasurementBox<Int>()

        var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in false })
        ear.whisperVoice = { samples in
            whisperLength.set(samples.count)
            // Only the full mixed buffer mimics a whisper; the kept owner slice is normal speech.
            let isMixed = samples.count > 20_000
            let step = WhisperMode.Step(
                spokenLong: isMixed ? 0.20 : 0.70,
                whisperedLong: isMixed ? 0.80 : 0.20,
                loudness: 0,
                isVoiced: true
            )
            return LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: Array(repeating: step, count: 20))
        }

        let outcome = try await runController(
            text: "somebody else Да, отлично",
            words: words,
            samples: mixed,
            isLocked: false,
            wordFilter: .keepSubset(keptIndices: [2, 3]),
            source: DraftHoldSource(
                analyzeAudio: { samples in
                    analyzedLength.set(samples.count)
                    return DraftHoldAudioSummary(rmsDBFS: -18, voicedSeconds: 1.0, isWhisperAudio: false)
                },
                recordedLikeness: { samples in
                    scoredLength.set(samples.count)
                    return samples.count == ownerSamples.count ? 0.65 : 0.42
                }
            ),
            secondEar: ear
        )

        XCTAssertEqual(scoredLength.get(), ownerSamples.count)
        XCTAssertEqual(analyzedLength.get(), ownerSamples.count)
        XCTAssertEqual(whisperLength.get(), ownerSamples.count)
        XCTAssertEqual(outcome.typed, ["Да, отлично"])
        XCTAssertNil(outcome.finished.first?.holdReason)
        XCTAssertNil(outcome.waiting)
    }
}

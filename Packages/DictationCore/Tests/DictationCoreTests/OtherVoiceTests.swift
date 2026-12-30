import XCTest
@testable import DictationCore

/// The words of a take that doesn't sound like the person wait for a click. They
/// are never lost, and without a clear answer they are typed as ever.
@MainActor
final class OtherVoiceTests: XCTestCase {
    private nonisolated static let words = "see you all at the station on friday"
    private nonisolated static let sound = [Float](repeating: 0.1, count: 48_000)

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var isSet = false
        var value: Bool { lock.withLock { isSet } }
        func set() { lock.withLock { isSet = true } }
    }

    private final class Cleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let answer: @Sendable () async -> Float?
        let cleanedReading: @Sendable () async -> CleanedTakeReading?
        let mixVoiceAnswer: @Sendable () async -> LeadingEarSource.Voice?
        let asked = Flag()
        init(
            cleaned: @escaping @Sendable () async -> CleanedTakeReading? = { nil },
            mixVoice: @escaping @Sendable () async -> LeadingEarSource.Voice? = { nil },
            _ answer: @escaping @Sendable () async -> Float?
        ) {
            self.cleanedReading = cleaned
            self.mixVoiceAnswer = mixVoice
            self.answer = answer
        }
        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? {
            await cleanedReading()
        }
        func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? {
            await mixVoiceAnswer()
        }
        func likeness(of _: [Float]) async -> Float? {
            asked.set()
            return await answer()
        }
        func cancel() {}
    }

    private final class NullCamera: LipCameraCapturing, @unchecked Sendable {
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
        func cancelAll() {}
    }

    private final class NonZeroHintsProvider: TakeEncoderHintsProviding, @unchecked Sendable {
        let sessionID: DictationSessionID
        init(sessionID: DictationSessionID) { self.sessionID = sessionID }
        func keyUp(at monotonicSeconds: Double) {}
        func hints(for stretch: TakeHintsStretch) async -> EncoderHints? {
            EncoderHints(
                takeID: sessionID,
                dimension: 4,
                values: [Float](repeating: 0.5, count: 16),
                hasNonZeroValues: true
            )
        }
        func learningCapture() async -> EyesLearningCapture? { nil }
        func end() {}
    }

    private struct Take {
        var typed: [String] = []
        var returnPresses = 0
        var kept: [String] = []
        var notices: [DictationNotice] = []
        var waiting: String?
        var asked = false
        var hasRetryFile = false
    }

    private func take(
        _ text: String = words, isOn: Bool = true, isLocked: Bool = true, isEnglish: Bool = true,
        readers: [SecondEar.Language: SecondEarSource.Reader]? = [.english: { _, _ in nil }, .russian: { _, _ in nil }],
        provideIsEnglish: Bool = false,
        historyOff: Bool = false, acceptsText: Bool = true, allowPressReturn: Bool = false,
        snippets: [VoiceSnippet] = [],
        likeness: @escaping @Sendable () async -> Float?
    ) async throws -> Take {
        let capture = FakeCapture()
        await capture.setBufferedSamples(Self.sound)
        let inserter = FakeInserter(), cleaner = Cleaner(likeness)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 3, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: text, audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: isLocked)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(snippets: snippets, allowPressReturnCommand: allowPressReturn) }
        )
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        if provideIsEnglish {
            controller.isEnglish = { _ in isEnglish }
        }
        if let readers {
            controller.secondEar = {
                SecondEarSource(
                    taught: [], readers: readers, isEnglish: { _ in isEnglish }
                )
            }
        }
        controller.otherVoiceWaits = { isOn }
        var take = Take()
        if historyOff { controller.historyEndsWithApp = { true } }
        controller.onTakeFinished = { text, _, _, _, _ in
            guard !historyOff, acceptsText else { return false }
            take.kept.append(text)
            return true
        }
        controller.onNotice = { take.notices.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .idle)
        take.typed = await inserter.insertedTexts
        take.returnPresses = await inserter.returnPresses
        take.waiting = controller.pendingRecovery?.text
        take.hasRetryFile = controller.pendingRecoveryFile != nil
        take.asked = cleaner.asked.value
        return take
    }

    func testThePersonsOwnWordsAreTyped() async throws {
        let take = try await take { 0.6 }
        XCTAssertEqual(take.typed.count, 1)
        XCTAssertEqual(take.kept.count, 1)
        XCTAssertTrue(take.notices.isEmpty)
        XCTAssertNil(take.waiting)
    }

    func testDeleteAllCannotTurnAHoldIntoAPasteOrBringTheWordsBack() async throws {
        try await interrupt(whileFiling: false)
        try await interrupt(whileFiling: true)
    }

    private func interrupt(whileFiling: Bool, cancel: Bool = false, owner: Bool = false) async throws {
        let recognition = Gate(), file = Gate()
        let capture = MilestoneCapture(samples: Self.sound, readable: file, durable: file)
        let inserter = FakeInserter(), cleaner = Cleaner { owner ? 0.6 : 0.1 }
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                await recognition.pass()
                return ASRResult(text: Self.words, audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        controller.otherVoiceWaits = { true }
        controller.secondEar = {
            SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        }
        var filing = false, handedOver = false, notified = false
        controller.historyEndsWithApp = { filing = cleaner.asked.value; return false }
        controller.onFinishedTake = { _ in handedOver = true; return true }
        controller.onNotice = { _ in notified = true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        if whileFiling {
            await recognition.open()
            for _ in 0..<12_000 where !filing { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(filing)
        }
        XCTAssertEqual(controller.state, .transcribing)
        if cancel { controller.cancel() } else { controller.deleteTakesLeftForRecovery() }
        await recognition.open()
        await file.open()
        for _ in 0..<12_000 where controller.hasUnfinishedTakes { try await Task.sleep(for: .milliseconds(5)) }
        let typed = await inserter.insertedTexts
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(typed, owner ? ["See you all at the station on friday"] : [])
        if !owner { XCTAssertFalse(handedOver) }
        XCTAssertFalse(notified)
        XCTAssertNil(controller.pendingRecovery)
        XCTAssertNil(controller.pendingRecoveryFile)
    }

    func testACommandOfAnotherVoicePressesNoReturn() async throws {
        let held = try await take(
            "Violet lanterns arrive at Copper Harbor. Send it.",
            allowPressReturn: true
        ) { 0.10 }
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.returnPresses, 0)
        XCTAssertEqual(held.kept, ["Violet lanterns arrive at Copper Harbor."])
        XCTAssertNil(held.waiting)
        XCTAssertEqual(held.notices.count, 1)
        XCTAssertEqual(held.notices.first?.isOtherVoice, true)
        XCTAssertNil(held.notices.first?.recoverableText)

        // The owner's own command still inserts and presses Return.
        let own = try await take(
            "Violet lanterns arrive at Copper Harbor. Send it.",
            allowPressReturn: true
        ) { 0.60 }
        XCTAssertEqual(own.typed, ["Violet lanterns arrive at Copper Harbor."])
        XCTAssertEqual(own.returnPresses, 1)
        XCTAssertTrue(own.notices.isEmpty)

        // With the switch off, the command still inserts and presses Return untouched.
        let off = try await take(
            "Violet lanterns arrive at Copper Harbor. Send it.",
            isOn: false,
            allowPressReturn: true
        ) { 0.10 }
        XCTAssertFalse(off.asked)
        XCTAssertEqual(off.typed, ["Violet lanterns arrive at Copper Harbor."])
        XCTAssertEqual(off.returnPresses, 1)
        XCTAssertTrue(off.notices.isEmpty)
    }

    func testASnippetOfAnotherVoiceStaysOutExpanded() async throws {
        let snippet = VoiceSnippet(trigger: "Please add my violet address", expansion: "violet@example.invalid")
        let held = try await take(
            "Please add my violet address",
            readers: nil,
            provideIsEnglish: true,
            snippets: [snippet]
        ) { 0.10 }
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.kept, ["violet@example.invalid"])
        XCTAssertNil(held.waiting)
        XCTAssertEqual(held.notices.count, 1)
        XCTAssertEqual(held.notices.first?.isOtherVoice, true)
        XCTAssertNil(held.notices.first?.recoverableText)

        // With the switch off, the snippet still expands and inserts untouched.
        let off = try await take(
            "Please add my violet address",
            isOn: false,
            readers: nil,
            provideIsEnglish: true,
            snippets: [snippet]
        ) { 0.10 }
        XCTAssertFalse(off.asked)
        XCTAssertEqual(off.typed, ["violet@example.invalid"])
        XCTAssertTrue(off.notices.isEmpty)
    }

    func testCameraFallbackToAudioStillHoldsOtherVoice() async throws {
        enum RevokeWhen { case never, onInserting, onConfirmedLanguage }

        func runCameraTake(
            isOn: Bool = true,
            cleanedText: String?,
            revoke: RevokeWhen
        ) async throws -> Take {
            let capture = FakeCapture()
            await capture.setBufferedSamples(Self.sound)
            let inserter = FakeInserter()
            let cleaner = Cleaner(
                cleaned: {
                    guard let cleanedText else { return nil }
                    return CleanedTakeReading(
                        result: ASRResult(
                            text: cleanedText, audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true
                        ),
                        cleanedSamples: Self.sound,
                        lips: .init(door: 0.5)
                    )
                },
                { 0.10 }
            )
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 3, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(
                        text: "We should meet near the apricot tree.",
                        audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true
                    )
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.secondEar = {
                SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            }
            controller.isEnglish = { _ in true }
            controller.otherVoiceWaits = { isOn }
            controller.encoderHints = {
                let config = EyesHintsPolicy.Configuration(
                    isSwitchOn: true,
                    isPlatformSupported: true,
                    modelHasEncoderHints: true,
                    modelHintDimension: 4,
                    eyesModelPath: "/tmp/other-voice.eyes",
                    isEyesModelFilePresent: true,
                    keyUpWaitLimit: .milliseconds(500)
                )
                return EyesTakeSource(
                    config: config,
                    camera: NullCamera(),
                    makeLiveEngine: { nil },
                    customTake: { sid in NonZeroHintsProvider(sessionID: sid) },
                    isEnglish: { _ in true }
                )
            }
            if revoke == .onInserting {
                controller.onStateChange = { state in
                    if state == .inserting { controller.cancelLipReadingCamera() }
                }
            } else if revoke == .onConfirmedLanguage {
                controller.onConfirmedLanguage = { _ in
                    controller.cancelLipReadingCamera()
                }
            }
            var take = Take()
            controller.onTakeFinished = { text, _, _, _, _ in
                take.kept.append(text)
                return true
            }
            controller.onNotice = { take.notices.append($0) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            controller.stop()
            for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
            take.typed = await inserter.insertedTexts
            take.waiting = controller.pendingRecovery?.text
            take.asked = cleaner.asked.value
            return take
        }

        // 1. Nonempty hints arrive, but the hinted cleaner reading returns nil -> audio wins -> must wait.
        let noHintedReading = try await runCameraTake(cleanedText: nil, revoke: .never)
        XCTAssertEqual(noHintedReading.typed, [])
        XCTAssertEqual(noHintedReading.kept, ["We should meet near the apricot tree."])
        XCTAssertNil(noHintedReading.waiting)
        XCTAssertEqual(noHintedReading.notices.first?.isOtherVoice, true)

        // 2. Hinted reading succeeds, then camera turns off on entry to insertion -> audio fallback must wait.
        let revokedOnInsert = try await runCameraTake(
            cleanedText: "We should meet near the birch tree.", revoke: .onInserting
        )
        XCTAssertEqual(revokedOnInsert.typed, [])
        XCTAssertEqual(revokedOnInsert.kept, ["We should meet near the apricot tree."])
        XCTAssertNil(revokedOnInsert.waiting)
        XCTAssertEqual(revokedOnInsert.notices.first?.isOtherVoice, true)

        // 3. Hinted reading succeeds, then camera turns off in onConfirmedLanguage -> audio fallback must wait.
        let revokedOnLanguage = try await runCameraTake(
            cleanedText: "We should meet near the birch tree.", revoke: .onConfirmedLanguage
        )
        XCTAssertEqual(revokedOnLanguage.typed, [])
        XCTAssertEqual(revokedOnLanguage.kept, ["We should meet near the apricot tree."])
        XCTAssertNil(revokedOnLanguage.waiting)
        XCTAssertEqual(revokedOnLanguage.notices.first?.isOtherVoice, true)

        // 4. Control: accepted camera reading stays authorized -> inserts camera words directly.
        let acceptedCamera = try await runCameraTake(
            cleanedText: "We should meet near the birch tree.", revoke: .never
        )
        XCTAssertEqual(acceptedCamera.typed, ["We should meet near the birch tree."])
        XCTAssertTrue(acceptedCamera.notices.isEmpty)

        // 5. Switch off: hints fallback never queries likeness and types audio words directly.
        let switchOff = try await runCameraTake(isOn: false, cleanedText: nil, revoke: .never)
        XCTAssertFalse(switchOff.asked)
        XCTAssertEqual(switchOff.typed, ["We should meet near the apricot tree."])
        XCTAssertTrue(switchOff.notices.isEmpty)
    }

    func testFinishedTakeCarriesOtherVoiceFlagAndListenOutcomeCorrelatesByRequestID() async throws {
        func runFinished(isOn: Bool, likeness: Float) async throws -> FinishedTake? {
            let capture = FakeCapture()
            await capture.setBufferedSamples(Self.sound)
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 3, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(
                        text: "Violet lanterns arrive at Copper Harbor",
                        audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true
                    )
                },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
            )
            controller.voiceCleaner = { VoiceCleanerSource { Cleaner { likeness } } }
            controller.isEnglish = { _ in true }
            controller.otherVoiceWaits = { isOn }
            var finished: FinishedTake?
            controller.onFinishedTake = { take in
                finished = take
                return true
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            controller.stop()
            for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
            return finished
        }

        let heldResult = try await runFinished(isOn: true, likeness: 0.10)
        let held = try XCTUnwrap(heldResult)
        XCTAssertTrue(held.isOtherVoice)
        let ownResult = try await runFinished(isOn: true, likeness: 0.60)
        let own = try XCTUnwrap(ownResult)
        XCTAssertFalse(own.isOtherVoice)
        let offResult = try await runFinished(isOn: false, likeness: 0.10)
        let off = try XCTUnwrap(offResult)
        XCTAssertFalse(off.isOtherVoice)

        let entryID = UUID()
        let reqA = "req-A"
        let reqB = "req-B"
        for outcome in [
            LocalNotice.ListenOutcome.completed(entryID: entryID),
            .held(entryID: entryID),
            .held(entryID: nil),
            .refused,
            .endedWithoutEntry,
        ] {
            let encoded = LocalNotice.encodeListenOutcome(outcome, for: reqA)
            XCTAssertEqual(LocalNotice.decodeListenOutcome(encoded, for: reqA), outcome)
            XCTAssertNil(LocalNotice.decodeListenOutcome(encoded, for: reqB), "must ignore other request IDs")
        }
        XCTAssertNil(LocalNotice.decodeListenOutcome("req-A:completed:not-a-uuid", for: reqA))
    }

    private actor UnreadableAudioCapture: AudioCapturing {
        private let file = FileManager.default.temporaryDirectory
            .appending(path: "other-voice-unreadable-\(UUID().uuidString).wav")
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 3) }
        func takeBufferedSamples() async -> [Float]? { OtherVoiceTests.sound }
        func freezeRecording() async throws -> CapturedRecording {
            let failure = Task<URL, Error> { throw CocoaError(.fileWriteOutOfSpace) }
            return CapturedRecording(
                url: file,
                duration: 3,
                samples: OtherVoiceTests.sound,
                readableTask: failure,
                durableTask: failure,
                materializeRecovery: { throw CocoaError(.fileWriteOutOfSpace) }
            )
        }
        func abortRecording() async {}
    }

    func testSavingOnlyTextLeavesTheWordsInHistory() async throws {
        func run(isOn: Bool) async throws -> (
            typed: [String], kept: [FinishedTake], notices: [DictationNotice], waiting: String?, asked: Bool
        ) {
            let capture = UnreadableAudioCapture()
            let inserter = FakeInserter(), cleaner = Cleaner { 0.10 }
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 3, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(
                        text: "Violet lanterns arrive at Copper Harbor",
                        audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true
                    )
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.isEnglish = { _ in true }
            controller.otherVoiceWaits = { isOn }
            var kept: [FinishedTake] = []
            var notices: [DictationNotice] = []
            controller.onFinishedTake = { take in
                kept.append(take)
                return true
            }
            controller.onNotice = { notices.append($0) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            controller.stop()
            for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
            return (await inserter.insertedTexts, kept, notices, controller.pendingRecovery?.text, cleaner.asked.value)
        }

        let held = try await run(isOn: true)
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.kept.count, 1)
        XCTAssertEqual(held.kept.first?.hasWholeAudio, false)
        XCTAssertEqual(held.kept.first?.isOtherVoice, true)
        XCTAssertNil(held.waiting)
        XCTAssertEqual(held.notices.count, 1)
        XCTAssertEqual(held.notices.first?.isOtherVoice, true)
        XCTAssertEqual(held.notices.first?.topic, .notYou)
        XCTAssertNil(held.notices.first?.recoverableText)
        XCTAssertEqual(held.notices.first?.wordsDidNotLand, false)
        XCTAssertEqual(held.notices.first?.reason, .storage, "for the journal: the words are in History, the sound isn't")

        let off = try await run(isOn: false)
        XCTAssertFalse(off.asked)
        XCTAssertEqual(off.typed, ["Violet lanterns arrive at Copper Harbor"])
        XCTAssertEqual(off.notices, [])
    }
}

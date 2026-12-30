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

    func testTheBordersAreThoseThatWereCounted() {
        XCTAssertTrue(OtherVoice.waits("one two three four five", likeness: 0.2799))
        XCTAssertFalse(OtherVoice.waits("one two three four five", likeness: 0.28))
        XCTAssertFalse(OtherVoice.waits("one two three four", likeness: 0.1), "so few words say too little")
        XCTAssertFalse(OtherVoice.waits("one, two – three four …", likeness: 0.1), "a sign is no word")
        XCTAssertTrue(OtherVoice.waits("at 7 we meet there", likeness: -0.1))
        XCTAssertFalse(OtherVoice.waits(Self.words, likeness: nil))
        XCTAssertFalse(OtherVoice.waits(Self.words, likeness: .nan))
        XCTAssertEqual(
            OtherVoice.decide(spoken: "Please add my violet address", likeness: 0.1, isEnglish: { _ in true }),
            .hold
        )
        XCTAssertEqual(
            OtherVoice.decide(
                spoken: "Please add my violet address", likeness: 0.1, acceptedFromCamera: true, isEnglish: { _ in true }
            ),
            .allow
        )
    }

    func testWordsOfAnotherVoiceWaitAndAreInHistory() async throws {
        let take = try await take { 0.12 }
        let words = "See you all at the station on friday"
        XCTAssertTrue(take.typed.isEmpty)
        XCTAssertEqual(take.kept, [words], "in History at once")
        XCTAssertEqual(take.waiting, words, "one click types them")
        XCTAssertEqual(take.notices.count, 1)
        XCTAssertEqual(take.notices.first?.isOtherVoice, true)
        XCTAssertEqual(take.notices.first?.recoverableText, words)
        XCTAssertEqual(take.notices.first?.wordsDidNotLand, true)
        XCTAssertEqual(take.notices.first?.message, "Your voice wasn’t heard. Not pasted.")
    }

    func testAnUnsavedHoldReportsItsOwnArchiveResult() async throws {
        for off in [true, false] {
            let result = try await take(historyOff: off, acceptsText: false) { 0.12 }
            XCTAssertEqual(result.typed, [])
            XCTAssertEqual(result.kept, [])
            XCTAssertEqual(result.notices.first?.isOtherVoice, true)
            XCTAssertEqual(result.notices.first?.reason, .storage)
            XCTAssertNotNil(result.waiting)
            XCTAssertEqual(result.hasRetryFile, !off)
        }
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

    func testCancelWhileFilingDoesNotPublishHeldWords() async throws {
        try await interrupt(whileFiling: true, cancel: true)
    }

    func testDeleteAllDuringRecognitionStillTypesTheOwnersWords() async throws {
        try await interrupt(whileFiling: false, owner: true)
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

    func testTurnedOffNobodyAsks() async throws {
        let take = try await take(isOn: false) { 0.1 }
        XCTAssertFalse(take.asked)
        XCTAssertEqual(take.typed.count, 1)
    }

    func testWithoutTheLockNobodyAsks() async throws {
        let take = try await take(isLocked: false) { 0.1 }
        XCTAssertFalse(take.asked)
        XCTAssertEqual(take.typed.count, 1)
    }

    func testRussianAndOtherLanguagesAreTyped() async throws {
        let russian = try await take("увидимся все вместе на вокзале в пятницу") { 0.1 }
        XCTAssertEqual(russian.typed.count, 1)
        let german = try await take("wir sehen uns alle am Freitag am Bahnhof", isEnglish: false) { 0.1 }
        XCTAssertEqual(german.typed.count, 1)
    }

    func testWithoutAnAnswerInTimeTheWordsAreTyped() async throws {
        let unknown = try await take { nil }
        XCTAssertEqual(unknown.typed.count, 1)
        let started = ContinuousClock.now
        let late = try await take {
            try? await Task.sleep(for: .seconds(20))
            return 0.1
        }
        XCTAssertEqual(late.typed.count, 1)
        XCTAssertTrue(late.notices.isEmpty)
        XCTAssertLessThan(started.duration(to: .now), .seconds(10))
    }

    func testHeldCommandWaitsWithoutPressingReturn() async throws {
        let held = try await take(
            "Violet lanterns arrive at Copper Harbor. Send it.",
            allowPressReturn: true
        ) { 0.10 }
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.returnPresses, 0)
        XCTAssertEqual(held.kept, ["Violet lanterns arrive at Copper Harbor."])
        XCTAssertEqual(held.waiting, "Violet lanterns arrive at Copper Harbor.")
        XCTAssertEqual(held.notices.count, 1)
        XCTAssertEqual(held.notices.first?.isOtherVoice, true)
        XCTAssertEqual(held.notices.first?.recoverableText, "Violet lanterns arrive at Copper Harbor.")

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

    func testHoldWorksWithoutAnEnglishSpellingHelper() async throws {
        // No spelling helpers at all (checksWordsTwice off), only the language predicate.
        let noHelpers = try await take(
            "Violet lanterns arrive at Copper Harbor",
            readers: nil,
            provideIsEnglish: true
        ) { 0.10 }
        XCTAssertEqual(noHelpers.typed, [])
        XCTAssertEqual(noHelpers.kept, ["Violet lanterns arrive at Copper Harbor"])
        XCTAssertEqual(noHelpers.notices.first?.isOtherVoice, true)

        // Only the Russian helper installed: no English reader is present.
        let russianOnly = try await take(
            "Violet lanterns arrive at Copper Harbor",
            readers: [.russian: { _, _ in nil }]
        ) { 0.10 }
        XCTAssertEqual(russianOnly.typed, [])
        XCTAssertEqual(russianOnly.kept, ["Violet lanterns arrive at Copper Harbor"])
        XCTAssertEqual(russianOnly.notices.first?.isOtherVoice, true)

        // Non-English languages stay untouched when only the predicate is supplied.
        let russian = try await take(
            "увидимся все вместе на вокзале в пятницу",
            readers: nil,
            provideIsEnglish: true
        ) { 0.10 }
        XCTAssertEqual(russian.typed.count, 1)
        let german = try await take(
            "wir sehen uns alle am Freitag am Bahnhof",
            isEnglish: false,
            readers: nil,
            provideIsEnglish: true
        ) { 0.10 }
        XCTAssertEqual(german.typed.count, 1)

        // With the switch off, the predicate does not trigger a likeness check.
        let off = try await take(
            "Violet lanterns arrive at Copper Harbor",
            isOn: false,
            readers: nil,
            provideIsEnglish: true
        ) { 0.10 }
        XCTAssertFalse(off.asked)
        XCTAssertEqual(off.typed, ["Violet lanterns arrive at Copper Harbor"])
    }

    func testSpokenSnippetTriggerHoldsFinishedExpansionBehindClick() async throws {
        let snippet = VoiceSnippet(trigger: "Please add my violet address", expansion: "violet@example.invalid")
        let held = try await take(
            "Please add my violet address",
            readers: nil,
            provideIsEnglish: true,
            snippets: [snippet]
        ) { 0.10 }
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.kept, ["violet@example.invalid"])
        XCTAssertEqual(held.waiting, "violet@example.invalid")
        XCTAssertEqual(held.notices.count, 1)
        XCTAssertEqual(held.notices.first?.isOtherVoice, true)
        XCTAssertEqual(held.notices.first?.recoverableText, "violet@example.invalid")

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

    func testLowMatchSpokenEditInstructionDoesNotRewriteSelection() async throws {
        func runEdit(isOn: Bool, likeness: Float) async throws -> (
            rewriteCalls: Int, typed: [String], kept: [String], notices: [DictationNotice],
            pendingEdit: String?, pendingRecovery: String?, asked: Bool
        ) {
            let capture = FakeCapture()
            await capture.setBufferedSamples(Self.sound)
            let inserter = FakeInserter(), cleaner = Cleaner { likeness }
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 3, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(
                        text: "Replace the whole selection with blue",
                        audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true
                    )
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.isEnglish = { _ in true }
            controller.otherVoiceWaits = { isOn }
            var rewriteCalls = 0
            controller.transformBeforeInsert = { _, _ in
                rewriteCalls += 1
                return "Blue."
            }
            var kept: [String] = []
            var notices: [DictationNotice] = []
            controller.onTakeFinished = { text, _, _, _, _ in
                kept.append(text)
                return true
            }
            controller.onNotice = { notices.append($0) }
            controller.begin(handsFree: true, isEnabled: true, isModelReady: true)
            for _ in 0..<1600 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            controller.stopHandsFree()
            for _ in 0..<1600 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
            return (
                rewriteCalls,
                await inserter.insertedTexts,
                kept,
                notices,
                controller.pendingEditInstruction,
                controller.pendingRecovery?.text,
                cleaner.asked.value
            )
        }

        let held = try await runEdit(isOn: true, likeness: 0.10)
        XCTAssertEqual(held.rewriteCalls, 0)
        XCTAssertEqual(held.typed, [])
        XCTAssertEqual(held.kept, ["Replace the whole selection with blue"])
        XCTAssertEqual(held.pendingEdit, "Replace the whole selection with blue")
        XCTAssertNil(held.pendingRecovery, "raw edit instruction must stay out of ordinary paste")
        XCTAssertEqual(held.notices.count, 1)
        XCTAssertEqual(held.notices.first?.isOtherVoice, true)
        XCTAssertNil(held.notices.first?.recoverableText)
        XCTAssertEqual(held.notices.first?.wordsDidNotLand, true)

        let own = try await runEdit(isOn: true, likeness: 0.60)
        XCTAssertEqual(own.rewriteCalls, 1)
        XCTAssertEqual(own.typed, ["Blue."])
        XCTAssertNil(own.pendingEdit)
        XCTAssertTrue(own.notices.isEmpty)

        let off = try await runEdit(isOn: false, likeness: 0.10)
        XCTAssertFalse(off.asked)
        XCTAssertEqual(off.rewriteCalls, 1)
        XCTAssertEqual(off.typed, ["Blue."])
        XCTAssertNil(off.pendingEdit)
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
        XCTAssertEqual(noHintedReading.waiting, "We should meet near the apricot tree.")
        XCTAssertEqual(noHintedReading.notices.first?.isOtherVoice, true)

        // 2. Hinted reading succeeds, then camera turns off on entry to insertion -> audio fallback must wait.
        let revokedOnInsert = try await runCameraTake(
            cleanedText: "We should meet near the birch tree.", revoke: .onInserting
        )
        XCTAssertEqual(revokedOnInsert.typed, [])
        XCTAssertEqual(revokedOnInsert.kept, ["We should meet near the apricot tree."])
        XCTAssertEqual(revokedOnInsert.waiting, "We should meet near the apricot tree.")
        XCTAssertEqual(revokedOnInsert.notices.first?.isOtherVoice, true)

        // 3. Hinted reading succeeds, then camera turns off in onConfirmedLanguage -> audio fallback must wait.
        let revokedOnLanguage = try await runCameraTake(
            cleanedText: "We should meet near the birch tree.", revoke: .onConfirmedLanguage
        )
        XCTAssertEqual(revokedOnLanguage.typed, [])
        XCTAssertEqual(revokedOnLanguage.kept, ["We should meet near the apricot tree."])
        XCTAssertEqual(revokedOnLanguage.waiting, "We should meet near the apricot tree.")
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

    func testSavingOnlyTextStillShowsHoldCardAndAudioWarning() async throws {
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
        XCTAssertEqual(held.waiting, "Violet lanterns arrive at Copper Harbor")
        XCTAssertEqual(held.notices.count, 1)
        XCTAssertEqual(held.notices.first?.isOtherVoice, true)
        XCTAssertEqual(held.notices.first?.kind, .warning)
        XCTAssertEqual(held.notices.first?.recoverableText, "Violet lanterns arrive at Copper Harbor")
        XCTAssertEqual(held.notices.first?.wordsDidNotLand, true)
        XCTAssertTrue(held.notices.first?.message.contains("save the audio") == true)

        let off = try await run(isOn: false)
        XCTAssertFalse(off.asked)
        XCTAssertEqual(off.typed, ["Violet lanterns arrive at Copper Harbor"])
        XCTAssertEqual(off.notices.count, 1)
        XCTAssertEqual(off.notices.first?.isOtherVoice, false)
        XCTAssertTrue(off.notices.first?.message.contains("save the audio") == true)
    }

    func testLoudEmptyCardStaysIntactWithOtherVoiceOnAndOff() async throws {
        let likelyMix = LeadingEarSource.Voice(
            mark: [1],
            lock: (0..<25).flatMap { _ in [Float(0.20), Float(0.25), Float(1), Float(1)] }
        )

        func runWordless(isOn: Bool) async throws -> (notices: [DictationNotice], asked: Bool) {
            let capture = FakeCapture()
            await capture.setBufferedSamples(Self.sound)
            let cleaner = Cleaner(mixVoice: { likelyMix }) { 0.10 }
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 3, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(text: "", audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true)
                },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.isEnglish = { _ in true }
            controller.otherVoiceWaits = { isOn }
            var notices: [DictationNotice] = []
            controller.onFinishedTake = { _ in true }
            controller.onNotice = { notices.append($0) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<1600 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            controller.stop()
            for _ in 0..<1600 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
            return (notices, cleaner.asked.value)
        }

        for isOn in [false, true] {
            let result = try await runWordless(isOn: isOn)
            XCTAssertFalse(result.asked, "wordless take must not ask other-voice likeness (isOn=\(isOn))")
            XCTAssertEqual(result.notices.count, 1)
            XCTAssertEqual(result.notices.first?.isOtherVoice, false)
            XCTAssertEqual(result.notices.first?.wordsDidNotLand, false)
            XCTAssertNotNil(result.notices.first?.readAgainSession)
        }
    }
}

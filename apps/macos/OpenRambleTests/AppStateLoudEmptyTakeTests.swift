import AppKit
import DictationCore
import LocalASR
import XCTest

/// Loud wordless-take card, cleaned-mix voice lookup, and unlocked helper
/// fallback on "Transcribe anyway" (`AppState.retranscribeHistoryEntry`).
@MainActor
final class AppStateLoudEmptyTakeTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        try harness.installModelMarker()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("timed out waiting", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - Overlay card behavior

    func testLoudEmptyCardContentAndAutoHideAndAction() async throws {
        let session = DictationSessionID()
        let notice = DictationNotice(
            kind: .info,
            message: L10n.tr("Too noisy to be sure what you said. The recording is in Ramble."),
            wordsDidNotLand: false,
            readAgainSession: session
        )
        let content = OverlayContent.make(state: .idle, notice: notice, elapsed: 0)
        XCTAssertEqual(content.title, "Too noisy to be sure what you said. The recording is in Ramble.")
        XCTAssertEqual(content.noticeActionTitle, "Transcribe again")
        XCTAssertEqual(content.tone, .info)
        XCTAssertNil(content.glyph)
        XCTAssertEqual(content.panelWidth, 320)
        XCTAssertTrue(content.usesPanel)
        XCTAssertEqual(
            content.voice,
            .speech("Too noisy to be sure what you said. The recording is in Ramble.", urgent: false)
        )

        // Clicking "Read it again" fires the action once and closes the card.
        let model = OverlayModel(announcer: FakeAnnouncer(), noticeDuration: .seconds(5))
        var clicked: [DictationSessionID] = []
        model.onNoticeAction = { clicked.append($0) }
        model.showNotice(notice)
        XCTAssertTrue(model.isVisible)
        model.triggerNoticeAction()
        XCTAssertEqual(clicked, [session])
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isVisible)

        // Unclicked, it disappears after the same duration other cards take.
        let timed = OverlayModel(announcer: FakeAnnouncer(), noticeDuration: .milliseconds(80))
        timed.showNotice(notice)
        XCTAssertTrue(timed.isVisible)
        try await waitUntil { !timed.isVisible }
        XCTAssertNil(timed.notice)
    }

    func testLoudEmptyCardPanelTakesNoFocusAndAcceptsClicksOnlyWhileShown() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), noticeDuration: .milliseconds(120))
        let notice = DictationNotice(
            kind: .info,
            message: L10n.tr("Too noisy to be sure what you said. The recording is in Ramble."),
            wordsDidNotLand: false,
            readAgainSession: DictationSessionID()
        )
        await overlay.presentNotice(notice)

        let panel = try XCTUnwrap(overlay.activePanel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel), "must not take keyboard focus")
        XCTAssertFalse(panel.ignoresMouseEvents, "Read it again button must accept clicks")
        XCTAssertEqual(panel.sharingType, .readOnly, "card shows no dictated words")

        try await waitUntil { panel.ignoresMouseEvents }
    }

    // MARK: - VoiceCleanerSession.mixVoice

    private final class StubCleanerTake: VoiceCleanerTakeBacking, @unchecked Sendable {
        func hear(_: [Float]) {}
        func finish(tail: [Float]) async -> [Float]? { tail }
        func cleanedSoFar() async -> [Float] { [] }
        func cancel() {}
    }

    private final class StubCleanerBacking: VoiceCleanerBacking, @unchecked Sendable {
        let file = URL(fileURLWithPath: "/tmp/stub-cleaner.bin")
        func owner(from _: [Float]) async -> [Float]? { nil }
        func startStreamingTake(
            owner _: [Float], pieceSeconds _: Float, afterSeconds _: Float, threads _: Int
        ) -> (any VoiceCleanerTakeBacking)? { StubCleanerTake() }
        func rest() {}
    }

    func testCleanerSessionMixVoiceReturnsCleanedMixMarksWithoutReadingASR() async throws {
        let samples = [Float](repeating: 0.1, count: max(OreVoiceCleaner.minimumTakeSamples, 32_000))
        let ownerEmbedding = [Float](repeating: 1 / 16, count: OreSpeakerEngine.embeddingDimension)
        // Plain rows: another voice heard (> 20% voiced steps with sim_short < 0.25).
        let plainRows = (0..<25).flatMap { _ in [Float(0.05), Float(0.05), Float(1), Float(1)] }
        let mixRows = (0..<25).flatMap { _ in [Float(0.14), Float(0.18), Float(1), Float(1)] }
        let plainCond = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: ownerEmbedding, fddt: plainRows))
        let mixCond = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: ownerEmbedding, fddt: mixRows))
        let asrCalls = Counter()

        let session = VoiceCleanerSession(
            lookUp: { (cleaner: StubCleanerBacking(), owner: [Float](repeating: 0.1, count: VoiceCleanerOwner.dimension)) },
            isOwnerStillValid: { true },
            hearTake: { _, _ in plainCond },
            hearVoice: { _ in plainCond },
            hearHalfCleaned: { _ in mixCond },
            looksAhead: false,
            scanLikeness: { _, _ in nil },
            readCleaned: { _, _, _ in
                asrCalls.increment()
                return ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
            },
            levelSamples: { $0 }
        )
        defer { session.cancel() }
        session.takeIsOver(samples, isReadWhole: true)
        let voice = await session.mixVoice(of: samples)
        XCTAssertEqual(voice?.lock, mixRows)
        XCTAssertTrue(voice.map(LoudEmptyTake.ownerLikelySpoke(in:)) == true)
        XCTAssertEqual(asrCalls.value, 0, "mixVoice never invokes the speech recognizer")
    }

    // MARK: - Unlocked helper fallback on retranscribeHistoryEntry

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
        func next() -> Int {
            lock.withLock {
                count += 1
                return count
            }
        }
    }

    private actor StallGate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func pass() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            isOpen = true
            let list = waiters
            waiters.removeAll()
            for waiter in list { waiter.resume() }
        }
    }

    private final class HelperSpy: SecondEarReading, @unchecked Sendable {
        let file: URL
        private let lock = NSLock()
        private let cleanAnswer: String?
        private let rawAnswer: String?
        private let onClean: (@Sendable ([Float]) async -> String?)?
        private let onRaw: (@Sendable ([Float]) async -> String?)?
        private var cleanCalls = 0
        private var rawCalls = 0
        private var sawLock = false

        init(
            file: URL,
            clean: String? = nil,
            raw: String? = nil,
            onClean: (@Sendable ([Float]) async -> String?)? = nil,
            onRaw: (@Sendable ([Float]) async -> String?)? = nil
        ) {
            self.file = file
            self.cleanAnswer = clean
            self.rawAnswer = raw
            self.onClean = onClean
            self.onRaw = onRaw
        }

        var totalCalls: Int { lock.withLock { cleanCalls + rawCalls } }
        var cleanCallCount: Int { lock.withLock { cleanCalls } }
        var rawCallCount: Int { lock.withLock { rawCalls } }
        var receivedVoiceLock: Bool { lock.withLock { sawLock } }

        func prepare(isWhole: (@Sendable (Bool) -> Void)?) { isWhole?(true) }

        func read(_ samples: [Float], knowing first: String) async -> String? {
            let fallback: String? = lock.withLock {
                rawCalls += 1
                return rawAnswer
            }
            if let onRaw { return await onRaw(samples) }
            return fallback
        }

        func readClean(_ samples: [Float], knowing first: String, person: SpeakerConditioning?) async -> String? {
            let fallback: String? = lock.withLock {
                cleanCalls += 1
                if person != nil { sawLock = true }
                return cleanAnswer
            }
            if let onClean { return await onClean(samples) }
            return fallback
        }

        func rest() {}
    }

    private func placeHelperFile(for language: SecondEar.Language) throws -> URL {
        let models = try AppPaths(root: harness.root).models()
        // Both helpers lie in the same folder.
        let folder = OreSecondEar.folder(inModels: models)
        let file = switch language {
        case .english: CohereSecondEar.published[0]
        case .russian: OreSecondEar.published[0]
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: file.path)
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(file.byteCount))
        try handle.close()
        return url
    }

    private func seedLockedWordlessTake(language: String? = "en", seconds: Double = 2) throws -> AppState {
        let audio = harness.root.appending(path: "cafe-take.wav")
        let wav = MadeUpVoice.wav([MadeUpVoice.samples(seconds: seconds, seed: 11)])
        try wav.write(to: audio)
        let history = try AppPaths(root: harness.root).support()
            .appending(path: "History", directoryHint: .isDirectory)
        _ = try DictationHistoryStore(directory: history).record(
            text: "", audio: audio, limit: 5, language: language, voiceLockDeviceKey: "mic"
        )
        return harness.makeState()
    }

    func testUnlockedRetryUsesEnglishHelperWhenVoice51HasNoWord() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let englishURL = try placeHelperFile(for: .english)
        let englishSpy = HelperSpy(file: englishURL, clean: "Send the draft tonight.")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en")
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in englishSpy }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady && state.secondEars.state(of: .english).isReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }

        let updated = try XCTUnwrap(state.history.first)
        XCTAssertEqual(updated.id, entry.id)
        XCTAssertEqual(updated.text, "Send the draft tonight.")
        XCTAssertNil(updated.voiceLockDeviceKey, "marked as read again without the Lock")
        XCTAssertEqual(englishSpy.cleanCallCount, 1)
        XCTAssertFalse(englishSpy.receivedVoiceLock, "must run without Voice Lock")
        let pasted = await harness.inserter.insertedTexts
        XCTAssertTrue(pasted.isEmpty, "must never paste by itself")
        #endif
    }

    func testUnlockedRetryUsesRussianHelperWhenVoice51HasNoWord() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let russianURL = try placeHelperFile(for: .russian)
        let russianSpy = HelperSpy(file: russianURL, raw: "отправь письмо сегодня вечером")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "ru")
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in russianSpy }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady && state.secondEars.state(of: .russian).isReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }

        let updated = try XCTUnwrap(state.history.first)
        XCTAssertEqual(updated.text, "Отправь письмо сегодня вечером")
        XCTAssertNil(updated.voiceLockDeviceKey)
        XCTAssertEqual(russianSpy.rawCallCount, 1)
        let pasted = await harness.inserter.insertedTexts
        XCTAssertTrue(pasted.isEmpty)
        #endif
    }

    func testUnlockedRetrySaysSoPlainlyWhenNobodyHasAWord() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let englishURL = try placeHelperFile(for: .english)
        let englishSpy = HelperSpy(file: englishURL, clean: "")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en")
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in englishSpy }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady && state.secondEars.state(of: .english).isReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.lastNotice != nil }

        XCTAssertEqual(state.lastNotice?.message, "Still nothing recognized.")
        XCTAssertEqual(state.history, [entry])
        XCTAssertEqual(englishSpy.cleanCallCount, 1)
        XCTAssertEqual(englishSpy.rawCallCount, 0, "empty clean answer does not run English helper twice")
        #endif
    }

    func testLockedRetryNeverAsksUnlockedHelper() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let englishURL = try placeHelperFile(for: .english)
        let englishSpy = HelperSpy(file: englishURL, clean: "Stranger words")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en")
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in englishSpy }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady && state.secondEars.state(of: .english).isReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: false)
        try await waitUntil { !state.isRetranscribing && state.lastNotice != nil }

        XCTAssertEqual(englishSpy.totalCalls, 0)
        XCTAssertEqual(state.history, [entry])
        #endif
    }

    func testUnlockedRetryPrefersVoice51WhenItHasWords() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let englishURL = try placeHelperFile(for: .english)
        let englishSpy = HelperSpy(file: englishURL, clean: "Helper words")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "voice five words", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en")
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in englishSpy }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady && state.secondEars.state(of: .english).isReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }

        XCTAssertEqual(state.history.first?.text, "Voice five words")
        XCTAssertEqual(englishSpy.totalCalls, 0)
        #endif
    }

    func testBothHelpersFallThroughFromRussianLatinToEnglish() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let englishURL = try placeHelperFile(for: .english)
        let russianURL = try placeHelperFile(for: .russian)
        let englishSpy = HelperSpy(file: englishURL, clean: "Call the printer tomorrow.")
        let russianSpy = HelperSpy(file: russianURL, raw: "call the printer")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "ru")
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { language, _ in
            language == .english ? englishSpy : russianSpy
        }
        await state.refreshModelState()
        try await waitUntil {
            state.isEngineReady
                && state.secondEars.state(of: .english).isReady
                && state.secondEars.state(of: .russian).isReady
        }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }

        XCTAssertEqual(state.history.first?.text, "Call the printer tomorrow.")
        XCTAssertEqual(russianSpy.rawCallCount, 1, "Russian tried first for ru keyboard")
        XCTAssertEqual(englishSpy.cleanCallCount, 1, "Latin output from Russian helper fell through to English")
        #endif
    }

    func testLongUnlockedRetrySkipsIncompleteHelperAndUsesNextInstalledHelper() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let englishURL = try placeHelperFile(for: .english)
        let russianURL = try placeHelperFile(for: .russian)
        let englishSpy = HelperSpy(file: englishURL, onClean: { slice in
            slice.count == SecondEarSource.longestTake ? "Approve the order" : nil
        })
        let russianSpy = HelperSpy(file: russianURL, onRaw: { slice in
            slice.count == SecondEarSource.longestTake ? "подтверди заказ" : "только после проверки"
        })
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 33, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en", seconds: 33)
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { language, _ in
            language == .english ? englishSpy : russianSpy
        }
        await state.refreshModelState()
        try await waitUntil {
            state.isEngineReady
                && state.secondEars.state(of: .english).isReady
                && state.secondEars.state(of: .russian).isReady
        }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }

        let updated = try XCTUnwrap(state.history.first)
        XCTAssertEqual(updated.text, "Подтверди заказ только после проверки")
        XCTAssertNil(updated.voiceLockDeviceKey)
        XCTAssertEqual(englishSpy.cleanCallCount, 2, "English helper failed on the second piece")
        XCTAssertEqual(russianSpy.rawCallCount, 2, "Next installed helper read both pieces")
        #endif
    }

    func testLongUnlockedRetryKeepsRecordingAndLockWhenNoHelperFinishes() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let englishURL = try placeHelperFile(for: .english)
        let englishSpy = HelperSpy(file: englishURL, onClean: { slice in
            slice.count == SecondEarSource.longestTake ? "Approve the order" : nil
        })
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 33, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en", seconds: 33)
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in englishSpy }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady && state.secondEars.state(of: .english).isReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.lastNotice != nil }

        XCTAssertEqual(state.lastNotice?.message, "Still nothing recognized.")
        XCTAssertEqual(state.history, [entry])
        XCTAssertEqual(state.history.first?.voiceLockDeviceKey, "mic")
        XCTAssertNotNil(state.historyAudioURL(for: entry))
        #endif
    }

    func testStalledFirstHelperTimesOutAndAsksNextHelper() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let stall = StallGate()
        defer { Task { await stall.release() } }
        let englishURL = try placeHelperFile(for: .english)
        let russianURL = try placeHelperFile(for: .russian)
        let russianSpy = HelperSpy(file: russianURL, onRaw: { _ in
            await stall.pass()
            return "Позвони Вере завтра."
        })
        let englishSpy = HelperSpy(file: englishURL, clean: "Call Vera tomorrow.")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "ru")
        state.helperRetryDeadline = .milliseconds(80)
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { language, _ in
            language == .english ? englishSpy : russianSpy
        }
        await state.refreshModelState()
        try await waitUntil {
            state.isEngineReady
                && state.secondEars.state(of: .english).isReady
                && state.secondEars.state(of: .russian).isReady
        }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }

        let updated = try XCTUnwrap(state.history.first)
        XCTAssertEqual(updated.text, "Call Vera tomorrow.")
        XCTAssertNil(updated.voiceLockDeviceKey)
        XCTAssertEqual(russianSpy.rawCallCount, 1)
        XCTAssertEqual(englishSpy.cleanCallCount, 1)
        #endif
    }

    func testStalledHelperTimesOutReleasesBusyFlagAndAllowsNextRetry() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let stall = StallGate()
        defer { Task { await stall.release() } }
        let attempts = Counter()
        let englishURL = try placeHelperFile(for: .english)
        let englishSpy = HelperSpy(file: englishURL, onClean: { _ in
            if attempts.next() == 1 {
                await stall.pass()
                return nil
            }
            return "Call Vera tomorrow."
        })
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en")
        state.helperRetryDeadline = .milliseconds(80)
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in englishSpy }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady && state.secondEars.state(of: .english).isReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.lastNotice != nil }

        XCTAssertEqual(state.lastNotice?.message, "Still nothing recognized.")
        XCTAssertEqual(state.history, [entry])
        XCTAssertEqual(state.history.first?.voiceLockDeviceKey, "mic")

        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }

        XCTAssertEqual(state.history.first?.text, "Call Vera tomorrow.")
        XCTAssertNil(state.history.first?.voiceLockDeviceKey)
        #endif
    }

    func testLockedEmptyHistoryEntryUsesUnlockedRetryLabel() {
        let previous = L10n.shared.language
        L10n.shared.language = .english
        defer { L10n.shared.language = previous }

        let lockedEmpty = HistoryEntry(date: Date(), text: "", audioFileName: "a.wav", voiceLockDeviceKey: "mic")
        let unlockedEmpty = HistoryEntry(date: Date(), text: "", audioFileName: "b.wav", voiceLockDeviceKey: nil)
        let lockedSpoken = HistoryEntry(date: Date(), text: "Call Vera", audioFileName: "c.wav", voiceLockDeviceKey: "mic")
        let unlockedSpoken = HistoryEntry(date: Date(), text: "Call Vera", audioFileName: "d.wav", voiceLockDeviceKey: nil)

        XCTAssertTrue(DictationPage.retranscribesWithoutLock(lockedEmpty))
        XCTAssertEqual(DictationPage.retryActionTitle(for: lockedEmpty), "Transcribe anyway")
        XCTAssertFalse(DictationPage.retranscribesWithoutLock(unlockedEmpty))
        XCTAssertEqual(DictationPage.retryActionTitle(for: unlockedEmpty), "Transcribe again")
        XCTAssertFalse(DictationPage.retranscribesWithoutLock(lockedSpoken))
        XCTAssertEqual(DictationPage.retryActionTitle(for: lockedSpoken), "Transcribe again")
        XCTAssertFalse(DictationPage.retranscribesWithoutLock(unlockedSpoken))
        XCTAssertEqual(DictationPage.retryActionTitle(for: unlockedSpoken), "Transcribe again")
    }

    func testStalledFirstReaderTimesOutReleasesBusyFlagAndIgnoresLateAnswer() async throws {
        let stall = StallGate()
        defer { Task { await stall.release() } }
        let calls = Counter()
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileHandler { _ in
            if calls.next() == 1 {
                await stall.pass()
                return ASRResult(text: "late first answer", audioDuration: 2, processingDuration: 0)
            }
            return ASRResult(text: "new blue crate", audioDuration: 2, processingDuration: 0)
        }
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en")
        state.firstReaderRetryDeadline = .milliseconds(80)
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.lastNotice != nil }

        XCTAssertEqual(state.history, [entry])
        XCTAssertEqual(state.history.first?.voiceLockDeviceKey, "mic")
        XCTAssertNotNil(state.historyAudioURL(for: entry))

        // Release the stalled first call; its late answer must be ignored.
        await stall.release()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(state.history, [entry])

        // A follow-up retry succeeds normally because the busy flag was released.
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { !state.isRetranscribing && state.history.first?.text.isEmpty == false }
        XCTAssertEqual(state.history.first?.text, "New blue crate")
        XCTAssertNil(state.history.first?.voiceLockDeviceKey)
    }

    func testNoticeCardStaysOpenWhenRetryCannotBeginYet() {
        let session = DictationSessionID()
        let notice = DictationNotice(
            kind: .info,
            message: L10n.tr("Too noisy to be sure what you said. The recording is in Ramble."),
            wordsDidNotLand: false,
            readAgainSession: session
        )
        var allowed = false
        var clicked: [DictationSessionID] = []
        let model = OverlayModel(announcer: FakeAnnouncer(), noticeDuration: .seconds(5))
        model.canTriggerNoticeAction = { _ in allowed }
        model.onNoticeAction = { clicked.append($0) }
        model.showNotice(notice)

        model.triggerNoticeAction()
        XCTAssertTrue(model.isVisible, "card must stay open when the retry cannot begin")
        XCTAssertNotNil(model.notice)
        XCTAssertTrue(clicked.isEmpty)

        allowed = true
        model.triggerNoticeAction()
        XCTAssertEqual(clicked, [session])
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isVisible)
    }

    func testDeleteAllCancelsActiveRetryFreesBusyFlagAndSkipsNextHelper() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        let stall = StallGate()
        defer { Task { await stall.release() } }
        let englishURL = try placeHelperFile(for: .english)
        let russianURL = try placeHelperFile(for: .russian)
        let englishSpy = HelperSpy(file: englishURL, onClean: { _ in
            await stall.pass()
            return nil
        })
        let russianSpy = HelperSpy(file: russianURL, raw: "Красный ящик")
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "...", audioDuration: 2, processingDuration: 0))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let state = try seedLockedWordlessTake(language: "en")
        state.helperRetryDeadline = .seconds(5)
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { language, _ in
            language == .english ? englishSpy : russianSpy
        }
        await state.refreshModelState()
        try await waitUntil {
            state.isEngineReady
                && state.secondEars.state(of: .english).isReady
                && state.secondEars.state(of: .russian).isReady
        }

        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: true)
        try await waitUntil { englishSpy.cleanCallCount == 1 }
        XCTAssertTrue(state.isRetranscribing)

        state.clearHistory()
        XCTAssertFalse(state.isRetranscribing, "Delete all must release the busy flag at once")

        await stall.release()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(russianSpy.rawCallCount, 0, "erased recording must not ask the next helper")
        #endif
    }

    func testDeletingRetriedRowFreesBusyFlagAndOldAttemptCannotUnlockNewerRetry() async throws {
        let firstGate = StallGate()
        let secondGate = StallGate()
        defer {
            Task {
                await firstGate.release()
                await secondGate.release()
            }
        }
        let calls = Counter()
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileHandler { _ in
            let attempt = calls.next()
            if attempt == 1 {
                await firstGate.pass()
                return ASRResult(text: "stale first", audioDuration: 2, processingDuration: 0)
            }
            await secondGate.pass()
            return ASRResult(text: "fresh second", audioDuration: 2, processingDuration: 0)
        }
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)

        let audioA = harness.root.appending(path: "a.wav")
        let audioB = harness.root.appending(path: "b.wav")
        let wav = MadeUpVoice.wav([MadeUpVoice.samples(seconds: 2, seed: 11)])
        try wav.write(to: audioA)
        try wav.write(to: audioB)
        let historyDir = try AppPaths(root: harness.root).support()
            .appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        _ = try store.record(text: "First", audio: audioA, limit: 5)
        _ = try store.record(text: "Second", audio: audioB, limit: 5)

        let state = harness.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }

        let entryB = try XCTUnwrap(state.history.first { $0.text == "Second" })
        let entryA = try XCTUnwrap(state.history.first { $0.text == "First" })

        state.retranscribeHistoryEntry(entryA)
        try await waitUntil { calls.value == 1 }
        XCTAssertTrue(state.isRetranscribing)

        state.deleteHistoryEntry(entryA)
        XCTAssertFalse(state.isRetranscribing, "deleting the active row must free the busy flag immediately")

        state.retranscribeHistoryEntry(entryB)
        try await waitUntil { calls.value == 2 }
        XCTAssertTrue(state.isRetranscribing)

        // Completing the cancelled attempt #1 must not clear attempt #2's busy flag.
        await firstGate.release()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(state.isRetranscribing, "an older attempt must not unlock a newer retry")

        await secondGate.release()
        try await waitUntil { !state.isRetranscribing && state.history.first?.text == "Fresh second" }
        XCTAssertEqual(state.history.first?.text, "Fresh second")
    }
}

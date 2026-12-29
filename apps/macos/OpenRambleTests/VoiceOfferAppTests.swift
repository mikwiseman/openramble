import AppKit
import Combine
import DictationCore
import LocalASR
import XCTest

/// Post-dictation voice / whisper offer card, VoiceOver once-only announcement,
/// settings persistence, navigation to `.teachVoice`, and suppression over
/// full-screen talks or active recordings.
@MainActor
final class VoiceOfferAppTests: XCTestCase {
    func testWhisperLessonRetryCannotDropItsVoiceLockAfterChoosingEveryone() async throws {
        try await assertWhisperActionRefusesUnsafeReplay(.everyone)
    }

    func testWhisperLessonRetryCannotDropItsVoiceLockWhenTheMarkIsGone() async throws {
        try await assertWhisperActionRefusesUnsafeReplay(.revoked)
    }

    func testWhisperLessonDiscardsAReplyAfterSwitchingModesDuringTheRead() async throws {
        try await assertWhisperActionRefusesUnsafeReplay(.during)
    }

    private enum Change { case everyone, revoked, during }

    private func assertWhisperActionRefusesUnsafeReplay(_ change: Change) async throws {
        let h = try makeHarness()
        h.activeInputDeviceUIDOverride = { _ in "built-in-mic" }
        try h.installModelMarker()
        try h.installDiarizationModelMarker()
        let recognizer = ReadinessControlledRecognizer(hasSpeakerConditioning: true)
        await recognizer.setFileResult(ASRResult(text: "Words of a colleague.", audioDuration: 2.4, processingDuration: 0))
        h.recognizer = recognizer
        let state = h.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        let (key, profile) = teachVoice(state)
        let source = h.root.appending(path: "made-up-empty.wav")
        try MadeUpVoice.wav([whisper]).write(to: source)
        let history = try AppPaths(root: h.root).support().appending(path: "History", directoryHint: .isDirectory)
        _ = try DictationHistoryStore(directory: history).record(
            text: "", audio: source, limit: 10, language: "en", voiceLockDeviceKey: key
        )
        state.reloadHistoryForTests()
        let entry = try XCTUnwrap(state.history.first)
        let session = DictationSessionID()
        state.wordlessEntriesBySession[session] = entry.id
        state.pendingWhisperReadAgainSession = session
        let marked = profile.withMark(
            VoiceLockPrototype(
                slot: .whispered, embedding: profile.embedding, voicedSeconds: 12,
                rmsDBFS: -38, immutable: false, updatedAt: baseTime
            ), now: baseTime
        )
        state.voiceLockProfiles[key] = marked
        state.voiceLockProfile = marked
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertTrue(state.hasWhisperedVoiceMark)
        XCTAssertTrue(state.canReadAgainAfterWhisperLesson)
        if change == .during {
            let heard = person(0.34)
            state.personInSound = { _ in heard }
            await recognizer.setFileHandler { [weak state] _ in
                if let state {
                    // Even a fast switch back must invalidate what was in flight.
                    await MainActor.run {
                        _ = state.writeOnlyMe(false)
                        _ = state.writeOnlyMe(true)
                    }
                }
                return ASRResult(text: "Old reply.", audioDuration: 2.4, processingDuration: 0)
            }
            state.readAgainAfterWhisperLesson()
            XCTAssertTrue(state.isRetranscribing)
            try await waitUntil { !state.isRetranscribing }
            let requests = await recognizer.personsAskedFor
            XCTAssertEqual(requests.count, 1)
            XCTAssertNotNil(requests.compactMap { $0 }.first)
            XCTAssertTrue(state.isVoiceLockActive)
            XCTAssertEqual(state.history.first?.text, "")
            return
        }
        if change == .everyone {
            XCTAssertFalse(state.writeOnlyMe(false))
            XCTAssertFalse(state.isVoiceLockActive)
        } else {
            state.voiceLockProfiles[key] = profile
            state.voiceLockProfile = profile
            XCTAssertFalse(state.hasWhisperedVoiceMark)
        }
        XCTAssertFalse(state.canReadAgainAfterWhisperLesson)
        state.readAgainAfterWhisperLesson()
        XCTAssertFalse(state.isRetranscribing, "Changing the voice choice must never turn a whisper request into an unlocked replay.")
        XCTAssertEqual(state.pendingWhisperReadAgainSession, session)
        XCTAssertEqual(state.wordlessEntriesBySession[session], entry.id)
        try await waitUntil { !state.isRetranscribing }
        XCTAssertEqual(state.history.first?.text, "")
        let asked = await recognizer.personsAskedFor
        XCTAssertTrue(asked.isEmpty, "an unlocked decode can retain somebody else’s words")
    }

    private let baseTime = Date(timeIntervalSince1970: 1_798_272_000)
    private var harness: AppHarness?

    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated { _ = NSApplication.shared }
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private func makeHarness() throws -> AppHarness {
        let h = try AppHarness()
        h.permissions.microphoneGranted = true
        h.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        harness = h
        return h
    }

    /// Main-actor box so test closures never capture mutable local variables
    /// across `await` boundaries under Swift 6 strict concurrency.
    @MainActor
    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: Duration = .seconds(3),
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("timed out waiting", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - Copy and OverlayContent

    func testVoiceOfferCopyAndExisting26LanguageButtons() {
        let enVoice = VoiceOffer(kind: .voice, language: .english)
        XCTAssertEqual(
            enVoice.message,
            "Someone else was talking. Add your voice, and Ramble leaves out most of what others say."
        )
        XCTAssertEqual(enVoice.actionTitle, "Add my voice…")
        XCTAssertEqual(enVoice.dismissTitle, "Not now")

        let ruVoice = VoiceOffer(kind: .voice, language: .russian)
        XCTAssertEqual(
            ruVoice.message,
            "Рядом говорил кто-то ещё. Добавьте свой голос, и Ramble не будет записывать большую часть чужих слов."
        )
        XCTAssertEqual(ruVoice.actionTitle, L10n.mac("Add my voice…", language: .russian))
        XCTAssertEqual(ruVoice.dismissTitle, L10n.tr("Not now", language: .russian))

        let enWhisper = VoiceOffer(kind: .whisper, language: .english)
        XCTAssertEqual(
            enWhisper.message,
            "Nothing was written: Ramble doesn’t know your whisper yet. The recording is in Ramble."
        )
        XCTAssertEqual(enWhisper.actionTitle, "Add my whisper…")
        XCTAssertEqual(enWhisper.dismissTitle, "Not now")

        let ruWhisper = VoiceOffer(kind: .whisper, language: .russian)
        XCTAssertEqual(
            ruWhisper.message,
            L10n.tr("Nothing was written: Ramble doesn’t know your whisper yet. The recording is in Ramble.", language: .russian)
        )
        XCTAssertEqual(ruWhisper.actionTitle, L10n.mac("Add my whisper…", language: .russian))

        // The lesson begins with what Ramble doesn't know yet.
        XCTAssertEqual(VoiceOffer(kind: .firstWhisper, language: .english).actionTitle, "Add my voice…")
        XCTAssertEqual(
            VoiceOffer(kind: .firstWhisper, knowsVoice: true, language: .english).actionTitle, "Add my whisper…"
        )

        // A download says how much it is before anybody presses.
        let english = VoiceOffer(kind: .betterEnglish, megabytes: 994, language: .english)
        XCTAssertEqual(english.message, "Whispering in English? A better speech model makes fewer mistakes. One download, 994 MB.")
        XCTAssertTrue(VoiceOffer.size(995, language: .russian).hasSuffix("МБ."), VoiceOffer.size(995, language: .russian))
        XCTAssertEqual(english.actionTitle, "Get it")
        XCTAssertEqual(english.dismissTitle, "Not now")
        let russian = VoiceOffer(kind: .betterRussian, megabytes: 270, language: .english)
        XCTAssertEqual(russian.message, "Whispering in Russian? A better speech model makes fewer mistakes. One download, 270 MB.")
        XCTAssertEqual(russian.actionTitle, "Get it")
        for language in AppLanguage.allCases where language != .english {
            for model in [english, russian] {
                let offer = VoiceOffer(kind: model.kind, megabytes: 994, language: language)
                XCTAssertTrue(offer.message.contains("994"), "\(language)")
                XCTAssertNotEqual(offer.actionTitle, model.actionTitle, "\(language)")
            }
        }

        let heWhisper = VoiceOffer(kind: .whisper, language: .hebrew)
        // A Hebrew letter or the mark before "Ramble": either way the line begins at the right.
        let first = heWhisper.message.unicodeScalars.first?.value ?? 0
        XCTAssertTrue(first == 0x200F || (0x05D0...0x05EA).contains(first), heWhisper.message)
    }

    func testOverlayContentStandaloneAndAttachedToCopiedWaitingCard() {
        let offer = VoiceOffer(kind: .voice, language: .english)

        // Standalone offer appears even if the listening window size is tiny.
        for size in DictationOverlaySize.allCases {
            let content = OverlayContent.make(
                state: .idle,
                notice: nil,
                elapsed: 0,
                size: size,
                voiceOffer: offer
            )
            XCTAssertEqual(content.voiceOffer, offer)
            XCTAssertEqual(content.panelWidth, 356)
            XCTAssertTrue(content.usesPanel)
            XCTAssertNil(content.glyph, "quiet offer wears no warning sign")
            XCTAssertFalse(content.showsDictatedWords)
            XCTAssertEqual(content.voice, .speech(offer.message, urgent: false))
        }

        // Attached cleanly to a calm Copied card, never to an uncopied error card.
        let copied = WaitingWords(words: "Check the draft.", cause: .noTextField, isCopied: true)
        let withCopied = OverlayContent.make(
            state: .idle,
            notice: nil,
            elapsed: 0,
            waiting: copied,
            voiceOffer: offer
        )
        XCTAssertEqual(withCopied.voiceOffer, offer)

        let uncopied = WaitingWords(words: "Check the draft.", cause: .notPasted, isCopied: false)
        let withUncopied = OverlayContent.make(
            state: .idle,
            notice: nil,
            elapsed: 0,
            waiting: uncopied,
            voiceOffer: offer
        )
        XCTAssertNil(withUncopied.voiceOffer)
    }

    // MARK: - OverlayModel & VoiceOver once-only

    func testVoiceOverReadsOfferOnceEvenAcrossLateDismissAndHover() {
        let announcer = FakeAnnouncer()
        let model = OverlayModel(
            announcer: announcer,
            noticeDuration: .milliseconds(120),
            offerDuration: .seconds(5)
        )
        let offer = VoiceOffer(kind: .voice, language: .english)

        // Show right after a take whose async `.dismiss` is still in flight.
        model.show(.transcribing, elapsed: 2)
        XCTAssertTrue(model.showVoiceOffer(offer))
        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(announcer.messages, [offer.message])
        XCTAssertEqual(announcer.announcements.first?.urgent, false)

        // Late `.dismiss` from overlayQueue must neither hide the offer nor re-announce it.
        model.hide()
        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(model.voiceOffer, offer)
        XCTAssertEqual(announcer.messages, [offer.message])

        // Re-showing the same offer ID or hovering never repeats VoiceOver.
        model.setVoiceOfferHovered(true)
        model.setVoiceOfferHovered(false)
        XCTAssertTrue(model.showVoiceOffer(offer))
        XCTAssertEqual(announcer.messages, [offer.message])
    }

    func testVoiceOverReadsOfferOnceWhenAttachedToCopiedWaitingCard() {
        let announcer = FakeAnnouncer()
        let model = OverlayModel(announcer: announcer, offerDuration: .seconds(5))
        let copied = WaitingWords(words: "Send the draft.", cause: .noTextField, isCopied: true)
        let offer = VoiceOffer(kind: .voice, language: .english)

        model.setWaiting(copied)
        let afterWaitingCount = announcer.messages.count
        XCTAssertEqual(afterWaitingCount, 1)

        XCTAssertTrue(model.showVoiceOffer(offer))
        XCTAssertEqual(announcer.messages.count, 2)
        XCTAssertEqual(announcer.messages.last, offer.message)
        XCTAssertEqual(announcer.announcements.last?.urgent, false)

        // When the Copied card leaves first, the offer stays visible without re-announcing.
        model.setWaiting(nil)
        XCTAssertTrue(model.isVisible)
        XCTAssertEqual(model.voiceOffer, offer)
        XCTAssertEqual(announcer.messages.count, 2)
    }

    func testOfferButtonsAutoHideAndPanelFocusBehavior() async throws {
        let overlay = DictationOverlay(
            announcer: FakeAnnouncer(),
            noticeDuration: .milliseconds(120),
            offerDuration: .milliseconds(120)
        )
        let offer = VoiceOffer(kind: .voice, language: .english)

        let actions = Box<[VoiceOfferKind]>([])
        let dismissed = Box<[VoiceOfferKind]>([])
        overlay.onVoiceOfferAction = { actions.value.append($0) }
        overlay.onVoiceOfferNotNow = { dismissed.value.append($0) }

        XCTAssertTrue(overlay.showVoiceOffer(offer))
        let panel = try XCTUnwrap(overlay.activePanel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel), "offer must never steal keyboard focus")
        XCTAssertFalse(panel.ignoresMouseEvents, "offer buttons must accept clicks")
        XCTAssertEqual(panel.sharingType, .readOnly, "offer shows no dictated words")

        // Unclicked auto-hide leaves without counting as "Not now" and restores mouse pass-through.
        try await waitUntil { overlay.shownTake.voiceOffer == nil && panel.ignoresMouseEvents }
        XCTAssertEqual(actions.value, [])
        XCTAssertEqual(dismissed.value, [])

        // Clicking action button fires callback once and closes.
        let second = VoiceOffer(kind: .whisper, language: .english)
        XCTAssertTrue(overlay.showVoiceOffer(second))
        overlay.shownTake.triggerVoiceOfferAction()
        XCTAssertEqual(actions.value, [.whisper])
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertTrue(panel.ignoresMouseEvents)

        // Clicking "Not now" fires dismiss callback once and closes.
        let third = VoiceOffer(kind: .voice, language: .english)
        XCTAssertTrue(overlay.showVoiceOffer(third))
        overlay.shownTake.dismissVoiceOfferAsNotNow()
        XCTAssertEqual(dismissed.value, [.voice])
        XCTAssertNil(overlay.shownTake.voiceOffer)
    }

    func testNewDictationClearsVisibleOfferWithoutRecordingNotNow() {
        let model = OverlayModel(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        let dismissed = Box<[VoiceOfferKind]>([])
        model.onVoiceOfferNotNow = { dismissed.value.append($0) }

        XCTAssertTrue(model.showVoiceOffer(VoiceOffer(kind: .voice, language: .english)))
        model.show(.preparing, elapsed: 0)
        XCTAssertNil(model.voiceOffer)
        XCTAssertEqual(dismissed.value, [])
    }

    // MARK: - AppState integration, persistence, navigation, and suppression

    func testAppStateOffersVoicePersistsStateAndNavigatesToTeachVoice() async throws {
        let h = try makeHarness()
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        h.overlayOverride = overlay
        let state = h.makeState()

        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 35, mixed: 0) }

        let requests = Box<[WindowRequest]>([])
        let watching = state.windowRequests().sink { requests.value.append($0) }
        defer { watching.cancel() }

        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await waitUntil { overlay.shownTake.voiceOffer?.kind == .voice }

        XCTAssertEqual(state.voiceOfferState.voice.shownCount, 1)
        XCTAssertEqual(state.voiceOfferState.voice.lastShownAt, baseTime)

        // Clicking "Add my voice…" opens `.teachVoice` for the spoken lesson.
        overlay.shownTake.triggerVoiceOfferAction()
        XCTAssertNil(state.pendingVoiceLockExtraMark)
        XCTAssertEqual(requests.value.last, .page(.teachVoice))

        let window = WindowModel()
        window.carryOut(.page(.teachVoice))
        XCTAssertEqual(window.page, .teachVoice)

        // Same day: suppressed without running a second offer.
        now.value = baseTime.addingTimeInterval(3_600)
        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertEqual(state.voiceOfferState.voice.shownCount, 1)

        // Persisted in settings across a fresh AppState using the same defaults.
        let reloaded = h.makeState()
        XCTAssertEqual(reloaded.voiceOfferState, state.voiceOfferState)
    }

    func testAppStateStopsAfterThreeOffersInAll() async throws {
        let h = try makeHarness()
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        h.overlayOverride = overlay
        let state = h.makeState()

        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 35, mixed: 0) }

        for day in 0..<3 {
            now.value = baseTime.addingTimeInterval(Double(day) * 86_400)
            state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
            try await waitUntil { overlay.shownTake.voiceOffer?.kind == .voice }
            overlay.dismissVoiceOffer()
        }
        XCTAssertEqual(state.voiceOfferState.voice.shownCount, 3)

        // Day 4: lifetime cap reached.
        now.value = baseTime.addingTimeInterval(3 * 86_400)
        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertEqual(state.voiceOfferState.voice.shownCount, 3)
    }

    func testAppStateNeverOffersAgainAfterNotNowTwice() async throws {
        let h = try makeHarness()
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        h.overlayOverride = overlay
        let state = h.makeState()

        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 50, one: 50, mixed: 25) }

        // Day 1 -> Not now #1
        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await waitUntil { overlay.shownTake.voiceOffer?.kind == .voice }
        overlay.shownTake.dismissVoiceOfferAsNotNow()
        XCTAssertEqual(state.voiceOfferState.voice.notNowCount, 1)

        // Day 2 -> Not now #2
        now.value = baseTime.addingTimeInterval(86_400)
        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await waitUntil { overlay.shownTake.voiceOffer?.kind == .voice }
        overlay.shownTake.dismissVoiceOfferAsNotNow()
        XCTAssertEqual(state.voiceOfferState.voice.notNowCount, 2)

        // Day 3 -> permanently silenced
        now.value = baseTime.addingTimeInterval(2 * 86_400)
        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertEqual(state.voiceOfferState.voice.shownCount, 2)
    }

    // MARK: - An empty take that was a whisper

    /// 2.4 s as soft as a whisper, 14 dB under the lesson.
    private var whisper: [Float] { makeSteppedAudio(stepDBFS: Array(repeating: -38, count: 30)) }

    /// What Voice Lock finds where the person is so much like themselves.
    private func person(_ likeness: Float) -> SpeakerConditioning? {
        SpeakerConditioning(
            ownerEmbedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            fddt: makeFDDT(longLikeness: Array(repeating: likeness, count: 30))
        )
    }

    /// Voice Lock is on and knows the voice of a lesson at -24 dBFS, and no whisper.
    private func teachVoice(_ state: AppState) -> (key: String, profile: VoiceLockProfile) {
        let unit = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        let key = VoiceLockProfileStore.deviceKey(for: state.activeVoiceLockDeviceUID)
        let profile = VoiceLockProfile(
            embedding: unit, enrolledSeconds: 12, sampleCount: 3,
            enrolledDeviceUID: state.activeVoiceLockDeviceUID, updatedAt: baseTime,
            prototypes: [VoiceLockPrototype(
                slot: .anchorClean, embedding: unit, voicedSeconds: 12, rmsDBFS: -24, immutable: true,
                updatedAt: baseTime
            )]
        )
        state.voiceLockProfiles = [key: profile]
        state.voiceLockProfile = profile
        state.voiceLockEnabled = true
        return (key, profile)
    }

    func testAnEmptyWhisperOffersTheLessonAndIsReadAgainWithTheLockAfterIt() async throws {
        let h = try makeHarness()
        h.activeInputDeviceUIDOverride = { _ in "built-in-mic" }
        try h.installModelMarker()
        try h.installDiarizationModelMarker()
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        h.overlayOverride = overlay
        let recognizer = ReadinessControlledRecognizer(hasSpeakerConditioning: true)
        await recognizer.setFileResult(ASRResult(text: "Check the draft tonight.", audioDuration: 2.4, processingDuration: 0))
        h.recognizer = recognizer
        let state = h.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        let (deviceKey, profile) = teachVoice(state)
        let whisper = whisper, heard = person(0.34), ordinary = person(0.56)
        state.personInSound = { _ in heard }

        // Seed the kept empty take in History just as DictationController.keepWordlessTake does.
        let wavURL = h.root.appending(path: "whisper-empty.wav")
        try MadeUpVoice.wav([whisper]).write(to: wavURL)
        let historyDir = try AppPaths(root: h.root).support().appending(path: "History", directoryHint: .isDirectory)
        _ = try DictationHistoryStore(directory: historyDir).record(
            text: "", audio: wavURL, limit: 10, language: "en", voiceLockDeviceKey: deviceKey
        )
        state.reloadHistoryForTests()
        let savedEntry = try XCTUnwrap(state.history.first)
        let session = DictationSessionID()
        state.wordlessEntriesBySession[session] = savedEntry.id

        state.voiceLockEnabled = false
        let unlocked = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertFalse(unlocked)
        XCTAssertFalse(state.offerWhisperLesson(for: session))
        state.voiceLockEnabled = true
        let silence = await state.isUntaughtWhisper([Float](repeating: 0, count: whisper.count), on: deviceKey, level: nil)
        XCTAssertFalse(silence)
        state.personInSound = { _ in ordinary }
        let softVoice = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertFalse(softVoice)
        // Nobody can say anything of the voice: the notice of today stands.
        state.personInSound = { _ in nil }
        let unknown = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertFalse(unknown)

        state.personInSound = { _ in heard }
        let isWhisper = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertTrue(isWhisper)
        let requests = Box<[WindowRequest]>([])
        let watching = state.windowRequests().sink { requests.value.append($0) }
        defer { watching.cancel() }
        XCTAssertTrue(state.offerWhisperLesson(for: session))
        XCTAssertEqual(overlay.shownTake.voiceOffer?.kind, .whisper)
        XCTAssertEqual(state.voiceOfferState.whisper.shownCount, 1)

        // Once a day.
        now.value = baseTime.addingTimeInterval(3_600)
        let sameDay = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertFalse(sameDay)

        overlay.shownTake.triggerVoiceOfferAction()
        XCTAssertEqual(state.pendingVoiceLockExtraMark, .whispered)
        XCTAssertEqual(requests.value.last, .page(.teachVoice))
        XCTAssertFalse(state.canReadAgainAfterWhisperLesson)

        // The whisper is taught, and the kept recording is read once more, with the Lock.
        state.voiceLockProfiles[deviceKey] = profile.withMark(
            VoiceLockPrototype(
                slot: .whispered, embedding: profile.embedding, voicedSeconds: 12, rmsDBFS: -38, immutable: false,
                updatedAt: now.value
            ), now: now.value
        )
        state.voiceLockProfile = state.voiceLockProfiles[deviceKey]
        XCTAssertTrue(state.hasWhisperedVoiceMark)
        XCTAssertTrue(state.canReadAgainAfterWhisperLesson)
        state.readAgainAfterWhisperLesson()
        try await waitUntil { !state.isRetranscribing && state.history.first?.text == "Check the draft tonight." }
        XCTAssertEqual(requests.value.last, .page(.said([savedEntry.id])))
        let asked = await recognizer.personsAskedFor
        XCTAssertEqual(asked, [heard], "read without the Lock, the words of whoever talks beside would be written")
        XCTAssertEqual(state.history.first?.voiceLockDeviceKey, deviceKey)

        now.value = baseTime.addingTimeInterval(2 * 86_400)
        let afterTaught = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertFalse(afterTaught)
    }

    /// Voice Lock can't say who talks in the kept recording: then nothing is written.
    func testAWhisperIsNeverReadAgainWithoutTheLock() async throws {
        let h = try makeHarness()
        h.activeInputDeviceUIDOverride = { _ in "built-in-mic" }
        try h.installModelMarker()
        let recognizer = ReadinessControlledRecognizer(hasSpeakerConditioning: true)
        await recognizer.setFileResult(ASRResult(text: "Words of a colleague.", audioDuration: 2.4, processingDuration: 0))
        h.recognizer = recognizer
        let state = h.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        let (deviceKey, _) = teachVoice(state)
        let wavURL = h.root.appending(path: "whisper-empty.wav")
        try MadeUpVoice.wav([whisper]).write(to: wavURL)
        let historyDir = try AppPaths(root: h.root).support().appending(path: "History", directoryHint: .isDirectory)
        _ = try DictationHistoryStore(directory: historyDir).record(
            text: "", audio: wavURL, limit: 10, language: "en", voiceLockDeviceKey: deviceKey
        )
        state.reloadHistoryForTests()
        state.personInSound = { _ in nil }
        state.retranscribeHistoryEntry(try XCTUnwrap(state.history.first), asTaughtWhisper: true)
        XCTAssertTrue(state.isRetranscribing)
        try await waitUntil { !state.isRetranscribing }
        XCTAssertEqual(state.history.first?.text, "")
        let asked = await recognizer.personsAskedFor
        XCTAssertTrue(asked.isEmpty)
    }

    /// Where the input is as far up as in the lesson, what is a little like the person
    /// counts, too, and where it was turned up since, only what is clearly a whisper.
    func testTheInputLevelOfTheLessonSaysHowSoftATakeIs() async throws {
        let h = try makeHarness()
        h.activeInputDeviceUIDOverride = { _ in "built-in-mic" }
        let state = h.makeState()
        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        var (deviceKey, profile) = teachVoice(state)
        profile.keepInputLevel(-6)
        state.voiceLockProfiles = [deviceKey: profile]
        state.voiceLockProfile = profile
        let whisper = whisper, heard = person(0.22)
        state.personInSound = { _ in heard }
        for level in [nil, 6.0] {
            for _ in 0..<2 {
                let unsure = await state.isUntaughtWhisper(whisper, on: deviceKey, level: level)
                XCTAssertFalse(unsure)
            }
        }
        let first = await state.isUntaughtWhisper(whisper, on: deviceKey, level: -4)
        XCTAssertFalse(first)
        let second = await state.isUntaughtWhisper(whisper, on: deviceKey, level: -4)
        XCTAssertTrue(second)
    }

    /// What only may have been a whisper counts when it happens again within the hour.
    func testADoubtfulWhisperIsOfferedTheSecondTimeOnly() async throws {
        let h = try makeHarness()
        h.activeInputDeviceUIDOverride = { _ in "built-in-mic" }
        let state = h.makeState()
        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        _ = teachVoice(state)
        let whisper = whisper, heard = person(0.34)
        state.personInSound = { _ in heard }
        // Another microphone than the lesson's: nobody knows how loud the person is on it.
        let first = await state.isUntaughtWhisper(whisper, on: "another-mic", level: nil)
        XCTAssertFalse(first)
        now.value = baseTime.addingTimeInterval(2 * 3_600)
        let muchLater = await state.isUntaughtWhisper(whisper, on: "another-mic", level: nil)
        XCTAssertFalse(muchLater)
        now.value += 60
        let again = await state.isUntaughtWhisper(whisper, on: "another-mic", level: nil)
        XCTAssertTrue(again)
    }

    func testWhisperOfferNeverReturnsAfterNotNowTwice() async throws {
        let h = try makeHarness()
        h.activeInputDeviceUIDOverride = { _ in "built-in-mic" }
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        h.overlayOverride = overlay
        let state = h.makeState()
        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        let (deviceKey, _) = teachVoice(state)
        let whisper = whisper, heard = person(0.34)
        state.personInSound = { _ in heard }

        for day in 0..<2 {
            now.value = baseTime.addingTimeInterval(Double(day) * 86_400)
            let isWhisper = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
            XCTAssertTrue(isWhisper)
            XCTAssertTrue(state.offerWhisperLesson(for: DictationSessionID()))
            overlay.shownTake.dismissVoiceOfferAsNotNow()
            XCTAssertEqual(state.voiceOfferState.whisper.notNowCount, day + 1)
        }
        now.value = baseTime.addingTimeInterval(2 * 86_400)
        let third = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertFalse(third)
        XCTAssertFalse(state.offerWhisperLesson(for: DictationSessionID()))
    }

    func testFailedWhisperNeverHarmsSpokenVoiceAndLessonCooldownSuppressesSameDayOffer() async throws {
        let h = try makeHarness()
        h.activeInputDeviceUIDOverride = { _ in "built-in-mic" }
        let state = h.makeState()
        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        let (deviceKey, profile) = teachVoice(state)
        let whisper = whisper, heard = person(0.34)
        state.personInSound = { _ in heard }

        // Completing the spoken voice lesson starts a 24 h cooldown on whisper offers.
        state.voiceLockTeachingState = .completed
        let sameDay = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertFalse(sameDay, "finished voice lesson suppresses same-day whisper offer")

        // A failed whisper attempt (e.g. denied microphone) leaves the spoken voice untouched.
        state.resetVoiceLockTeachingUI()
        state.voiceLockTeachingState = .microphoneDenied
        XCTAssertTrue(state.knowsVoice)
        XCTAssertTrue(state.voiceLockEnabled)
        XCTAssertEqual(state.activeVoiceLockProfile, profile)
        XCTAssertFalse(state.hasWhisperedVoiceMark)

        now.value = baseTime.addingTimeInterval(86_401)
        let nextDay = await state.isUntaughtWhisper(whisper, on: deviceKey, level: nil)
        XCTAssertTrue(nextDay)
    }

    private func makeSteppedAudio(stepDBFS: [Double]) -> [Float] {
        var samples = [Float]()
        samples.reserveCapacity(stepDBFS.count * UntaughtWhisperTake.stepSamples)
        for db in stepDBFS {
            let amp = db <= -120 ? Float(0) : Float(pow(10.0, db / 20.0))
            for idx in 0..<UntaughtWhisperTake.stepSamples {
                samples.append(idx.isMultiple(of: 2) ? amp : -amp)
            }
        }
        return samples
    }

    private func makeFDDT(longLikeness: [Float], voiced: Float = 1.0) -> [Float] {
        longLikeness.flatMap { [$0, $0, 0.0, voiced] }
    }

    func testAppStateSuppressesOverFullScreenTalkAndDismissesWhenRecordingStarts() async throws {
        let h = try makeHarness()
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        h.overlayOverride = overlay
        let state = h.makeState()

        let now = Box(baseTime)
        state.voiceOfferClock = { now.value }
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 35, mixed: 0) }
        state.isOverFullScreenTalk = { true }

        // Suppressed over a full-screen talk without burning a count.
        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertEqual(state.voiceOfferState.voice.shownCount, 0)

        // Leaving full-screen allows the offer; starting a recording dismisses it at once.
        state.isOverFullScreenTalk = { false }
        state.evaluateVoiceOfferAfterTake(samples: makeVoicedSpeech(seconds: 2.0), notice: nil)
        try await waitUntil { overlay.shownTake.voiceOffer?.kind == .voice }

        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        XCTAssertNil(overlay.shownTake.voiceOffer)

        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    // MARK: - Synthetic audio fixtures

    private func makeVoicedSpeech(seconds: Double) -> [Float] {
        let count = Int(seconds * 16_000)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / 16_000.0
            let cycle = t.truncatingRemainder(dividingBy: 0.40)
            if cycle < 0.25 {
                let env = Float(sin(Double.pi * cycle / 0.25))
                out[i] = 0.22 * env * Float(
                    0.50 * sin(2 * .pi * 150 * t)
                        + 0.30 * sin(2 * .pi * 300 * t)
                        + 0.20 * sin(2 * .pi * 450 * t)
                )
            }
        }
        return out
    }
}

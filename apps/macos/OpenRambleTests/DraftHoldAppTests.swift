import DictationCore
import Foundation
import LocalASR
import XCTest

/// End-to-end Mac app tests proving the unified `DraftHoldRule` wires through
/// `AppState` -> `DictationController` -> `WaitingWords` + `DictationHistoryStore`
/// (including without Voice Cleaner, on changed microphones, very quiet takes,
/// short replies, and unverified whispers) so held drafts are reviewable and
/// NEVER erased.
@MainActor
final class DraftHoldAppTests: XCTestCase {
    private var harness: AppHarness!

    private nonisolated static let ownerVoiceprint: [Float] = {
        var v = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        v[0] = 1.0
        return v
    }()

    override func setUp() async throws {
        harness = try AppHarness()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        harness.defaults.set(false, forKey: AppState.cleansOtherVoicesKey)
        harness.activeInputDeviceUIDOverride = { _ in "BuiltInMic" }
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func enrolledState(
        enrolledDevice: String = "BuiltInMic",
        activeDevice: String = "BuiltInMic"
    ) async throws -> AppState {
        harness.activeInputDeviceUIDOverride = { _ in activeDevice }
        harness.defaults.set(true, forKey: "voiceLockEnabled")
        let supportDir = try AppPaths(root: harness.root).support()
        let store = VoiceLockProfileStore(fileURL: supportDir.appending(path: "voice-lock-profile.json"))
        let profile = VoiceLockProfile(
            embedding: Self.ownerVoiceprint,
            enrolledSeconds: 15.0,
            sampleCount: 4,
            enrolledDeviceUID: enrolledDevice,
            prototypes: [
                VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: Self.ownerVoiceprint,
                    voicedSeconds: 15.0,
                    rmsDBFS: -22.0,
                    inputDecibels: -6.0,
                    snrDB: 25.0,
                    immutable: true
                ),
            ]
        )
        try store.replaceAll(with: profile)
        harness.transcription.text = "plain text"
        harness.transcription.usedSpeakerConditioning = true
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertTrue(state.isVoiceLockActive || enrolledDevice != activeDevice)
        return state
    }

    private func dictate(
        _ state: AppState,
        text: String,
        samples: [Float],
        usedSpeakerConditioning: Bool = true
    ) async throws {
        harness.transcription.text = text
        harness.transcription.usedSpeakerConditioning = usedSpeakerConditioning
        await harness.capture.setBufferedSamples(samples)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
    }

    private static func sineTone(seconds: Double, amplitude: Float) -> [Float] {
        let count = Int(seconds * 16_000)
        return (0..<count).map { i in amplitude * sinf(2 * .pi * 200 * Float(i) / 16_000) }
    }

    private static func whisperNoise(seconds: Double, amplitude: Float = 0.02) -> [Float] {
        // Deterministic high-frequency breathy noise (low voicing, high spectral flatness).
        let count = Int(seconds * 16_000)
        var seed: UInt64 = 0x5EED_CAFE_1234_5678
        var prev: Float = 0
        return (0..<count).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let u = Float(Int64(bitPattern: seed) >> 33) / Float(Int32.max)
            let hp = u - 0.85 * prev
            prev = u
            return amplitude * hp
        }
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testChangedMicrophoneHoldsForOneClickReviewEvenWithoutVoiceCleaner() async throws {
        let state = try await enrolledState(enrolledDevice: "BuiltInMic", activeDevice: "USBHeadset")
        state.cleanerLikenessOfSound = { _, _ in 0.44 }
        let phrase = "Meet me at the station on Friday"

        try await dictate(state, text: phrase, samples: Self.sineTone(seconds: 3.0, amplitude: 0.2))

        var typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty, "changed-mic borderline take must not auto-paste")
        let waiting = try XCTUnwrap(state.waitingWords)
        XCTAssertEqual(waiting.cause, .otherVoice)
        XCTAssertEqual(waiting.holdReason, .microphoneChanged)
        XCTAssertEqual(waiting.words, phrase)
        XCTAssertEqual(waiting.reason(key: "Right ⌘"), DraftHoldRule.noticeMessage(for: .microphoneChanged))

        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.text, phrase, "held draft must never be erased")
        XCTAssertTrue(entry.isHeldForReview)
        XCTAssertEqual(entry.holdReason, .microphoneChanged)

        // One click on the review card pastes the held draft cleanly.
        state.performWaitingAction()
        try await waitUntil { state.waitingWords == nil && state.dictationState == .idle }
        for _ in 0..<400 where await harness.inserter.insertedTexts.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, [phrase])
    }

    func testVeryQuietAmbiguousTakeHoldsReviewablyAndPersistsReasonInHistory() async throws {
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.40 }
        let phrase = "Please send the updated budget tonight"

        // Peak 0.004 -> ~-51 dBFS (< -45 dBFS absolute ceiling).
        try await dictate(state, text: phrase, samples: Self.sineTone(seconds: 3.0, amplitude: 0.004))

        let typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)
        XCTAssertEqual(state.waitingWords?.holdReason, .veryQuietAmbiguous)
        XCTAssertEqual(state.waitingWords?.words, phrase)

        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.text, phrase)
        XCTAssertEqual(entry.holdReason, .veryQuietAmbiguous)
        XCTAssertTrue(entry.isHeldForReview)

        // Reloading from disk preserves holdReason and accessibility says that it wasn’t pasted.
        let reloaded = harness.makeState()
        XCTAssertEqual(reloaded.history.first?.holdReason, .veryQuietAmbiguous)
        let row = RowWords(entry, isCovered: false)
        XCTAssertTrue(row.spokenValue.contains("Not pasted."))
    }

    func testShortReplyUsesElevatedConfirmationBar() async throws {
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.44 }
        try await dictate(state, text: "Да, хорошо", samples: Self.sineTone(seconds: 1.2, amplitude: 0.2))

        var typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty, "short ambiguous reply must hold")
        XCTAssertEqual(state.waitingWords?.holdReason, .shortUtteranceUncertain)
        XCTAssertEqual(state.history.first?.holdReason, .shortUtteranceUncertain)

        // Same short phrase with strong owner likeness pastes directly.
        state.cleanerLikenessOfSound = { _, _ in 0.62 }
        try await dictate(state, text: "Да, хорошо", samples: Self.sineTone(seconds: 1.2, amplitude: 0.2))
        typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, ["Да, хорошо"])
    }

    func testUnverifiedAcousticWhisperHoldsForReview() async throws {
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.30 }
        let phrase = "Meet me near the library at five"

        try await dictate(state, text: phrase, samples: Self.whisperNoise(seconds: 3.0))

        let typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty, "unverified whisper must never auto-paste")
        XCTAssertEqual(state.waitingWords?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(state.history.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(state.history.first?.text, phrase)
    }

    /// Whoever puts a waiting whisper in has said that it is theirs. Once Ramble knows it, hardly
    /// any whisper has to wait. It is offered at most once a day, and never before the click.
    func testAWhisperPutInByAClickOffersItsLesson() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        harness.overlayOverride = overlay
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.30 }
        let phrase = "Meet me near the library at five"

        for offered in [VoiceOfferKind.firstWhisper, nil] {
            try await dictate(state, text: phrase, samples: Self.whisperNoise(seconds: 3.0))
            XCTAssertEqual(state.waitingWords?.holdReason, .unverifiedWhisper)
            XCTAssertNil(overlay.shownTake.voiceOffer)

            state.performWaitingAction()
            try await waitUntil { state.dictationState == .idle && state.waitingWords == nil }
            XCTAssertEqual(overlay.shownTake.voiceOffer?.kind, offered)
            XCTAssertEqual(overlay.shownTake.outcome == nil, offered != nil, "one of the two is said")
        }
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, [phrase, phrase])
        XCTAssertEqual(state.voiceOfferState.firstWhisper.shownCount, 1)
        XCTAssertEqual(state.voiceOfferState.whisper.shownCount, 0)
    }

    /// On another day the first offer is used up. The next one is about the same words, and they
    /// were just put in: nobody may read that nothing was written.
    func testWhatWasPutInIsNeverCalledUnwritten() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        harness.overlayOverride = overlay
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.30 }
        let start = state.voiceOfferClock()
        for (day, kind) in [(0, VoiceOfferKind.firstWhisper), (3, .whisper)] {
            state.voiceOfferClock = { start.addingTimeInterval(Double(day) * 86_400) }
            try await dictate(state, text: "Meet me near the library at five", samples: Self.whisperNoise(seconds: 3.0))
            state.performWaitingAction()
            try await waitUntil { overlay.shownTake.voiceOffer != nil }
            XCTAssertEqual(overlay.shownTake.voiceOffer?.kind, kind)
            XCTAssertEqual(overlay.shownTake.voiceOffer?.message, VoiceOfferCopy.message(for: .firstWhisper))
            overlay.dismissVoiceOffer()
        }
        XCTAssertNotEqual(VoiceOffer(kind: .whisper).message, VoiceOfferCopy.message(for: .firstWhisper), "an empty take says so")
    }

    /// "Paste" also teaches, and that is said before the click, only where it is so.
    func testPasteSaysThatItAlsoTeaches() async throws {
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.30 }
        try await dictate(state, text: "Meet me near the library at five", samples: Self.whisperNoise(seconds: 3.0))
        let waiting = try XCTUnwrap(state.waitingWords)
        XCTAssertEqual(waiting.alsoDoes, "If you paste it, Ramble also learns your whisper.")
        XCTAssertTrue(waiting.accessibilityLabel(keyName: "Fn", key: "Fn").hasSuffix("Ramble also learns your whisper."))
        XCTAssertNil(WaitingWords(words: "Meet me", cause: .otherVoice, holdReason: .unverifiedWhisper).alsoDoes, "known already")
        XCTAssertNil(WaitingWords(words: "Meet me", cause: .otherVoice, holdReason: .bystanderSuspect).alsoDoes)
    }

    /// A whisper that waits, put in by a click, with an overlay that shows what is offered.
    private func putInAWaitingWhisper(
        teaches: [Float]?, seconds: Double = 6, before: @MainActor (AppState) -> Void = { _ in }
    ) async throws -> (AppState, DictationOverlay) {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        harness.overlayOverride = overlay
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.30 }
        state.voiceOfSound = { _ in teaches }
        try await dictate(state, text: "Meet me near the library at five", samples: Self.whisperNoise(seconds: 3))
        // The network that aims the microphones isn't here, so the test says what it would have.
        let session = try XCTUnwrap(state.waitingWords?.heldSession)
        state.keepWhisperToLearn(Self.whisperNoise(seconds: seconds), of: session, on: "BuiltInMic")
        await state.whisperToLearnTask?.value
        before(state)
        state.performWaitingAction()
        try await waitUntil { state.dictationState == .idle && state.waitingWords == nil }
        try await waitUntil { overlay.shownTake.voiceOffer != nil || overlay.shownTake.outcome != nil }
        return (state, overlay)
    }

    /// A little like the owner's voice, as their whisper is, and one that isn't like it at all.
    private static let whisperVoiceprint: [Float] = (0..<VoiceLockGate.embeddingDimension).map { $0 == 0 ? 0.6 : $0 == 5 ? 0.8 : 0 }
    private static let colleaguesVoiceprint: [Float] = (0..<VoiceLockGate.embeddingDimension).map { $0 == 5 ? 1 : 0 }

    /// Somebody who taught no voice whispers: that voice leads the next whisper, stands in no
    /// lesson, and goes with "Delete my voice". Whoever is known is led by their own.
    func testAWhisperLeadsTheNextOneWhereNoVoiceIsTaught() async throws {
        let state = try await enrolledState()
        state.voiceOfSound = { _ in Self.whisperVoiceprint }
        await state.rememberWhisper(Self.whisperNoise(seconds: 6))
        XCTAssertNil(state.lastWhisper.voice, "their lesson knows more")

        state.voiceLockEnabled = false
        await state.rememberWhisper(Self.whisperNoise(seconds: 6))
        XCTAssertEqual(state.lastWhisper.voice, Self.whisperVoiceprint)
        XCTAssertFalse(state.hasWhisperedVoiceMark)
        state.forgetLastWhisper()
        XCTAssertNil(state.lastWhisper.voice)
        let nobody = await state.lastWhisperer(in: Self.whisperNoise(seconds: 3))
        XCTAssertNil(nobody)
    }

    /// The click that puts a waiting whisper in teaches it, and nothing more is asked: the
    /// whisper stands where the lesson would have put it. It is taken away in the same place,
    /// and all of the voice with "Delete my voice".
    func testTheClickOnAWaitingWhisperTeachesIt() async throws {
        let (state, overlay) = try await putInAWaitingWhisper(teaches: Self.whisperVoiceprint) { state in
            XCTAssertFalse(state.hasWhisperedVoiceMark, "words that only wait teach nothing")
        }
        XCTAssertTrue(state.hasWhisperedVoiceMark)
        let mark = try XCTUnwrap(state.activeVoiceLockProfile?.mark(in: .whispered)?.embedding)
        XCTAssertEqual(SpeakerClustering.cosineSimilarity(mark, Self.whisperVoiceprint), 1, accuracy: 0.000_1)
        XCTAssertEqual(state.activeVoiceLockProfile?.anchorEmbedding, Self.ownerVoiceprint)
        XCTAssertEqual(overlay.shownTake.outcome, .knowsWhisper)
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertNil(state.whisperToLearn)
        XCTAssertEqual(state.voiceOfferState.firstWhisper.shownCount, 0)
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, ["Meet me near the library at five"])
        let file = try AppPaths(root: harness.root).support().appending(path: "voice-lock-profile.json")
        XCTAssertEqual(VoiceLockProfileStore(fileURL: file).load()?.hasWhisperedMark, true)

        XCTAssertTrue(state.removeVoiceLockMark(.whispered))
        XCTAssertFalse(state.hasWhisperedVoiceMark)
        XCTAssertTrue(state.knowsVoice)
    }

    /// Short whispers add up, each put in by its own click. A colleague's between them doesn't count.
    func testTwoShortWhispersTeachAsOneLongOne() async throws {
        let (state, overlay) = try await putInAWaitingWhisper(teaches: Self.whisperVoiceprint, seconds: 3)
        XCTAssertFalse(state.hasWhisperedVoiceMark)
        XCTAssertNotNil(state.shortWhispers)
        for (voice, isTaught) in [(Self.colleaguesVoiceprint, false), (Self.whisperVoiceprint, true)] {
            state.voiceOfSound = { _ in voice }
            try await dictate(state, text: "Meet me near the library at five", samples: Self.whisperNoise(seconds: 3))
            let session = try XCTUnwrap(state.waitingWords?.heldSession)
            state.keepWhisperToLearn(Self.whisperNoise(seconds: 3), of: session, on: "BuiltInMic")
            await state.whisperToLearnTask?.value
            state.performWaitingAction()
            try await waitUntil { state.dictationState == .idle && state.waitingWords == nil }
            XCTAssertEqual(state.hasWhisperedVoiceMark, isTaught)
        }
        XCTAssertEqual(overlay.shownTake.outcome, .knowsWhisper)
        XCTAssertNil(state.shortWhispers)
    }

    func testAWhisperThatCannotTeachOffersTheLesson() async throws {
        for (teaches, seconds) in [
            (nil, 6), ([], 6), (Self.whisperVoiceprint, 4), (Self.colleaguesVoiceprint, 6),
        ] as [([Float]?, Double)] {
            let (state, overlay) = try await putInAWaitingWhisper(teaches: teaches, seconds: seconds)
            XCTAssertEqual(overlay.shownTake.voiceOffer?.actionTitle, "Add my whisper…")
            overlay.shownTake.triggerVoiceOfferAction()
            XCTAssertFalse(state.hasWhisperedVoiceMark)
            XCTAssertEqual(state.pendingVoiceLockExtraMark, .whispered)
            harness.tearDown()
            try await setUp()
        }
    }

    /// The numbers of the whisper live only as long as they may be needed. Whoever leaves the
    /// words alone, or dictates again, teaches nothing.
    func testAWhisperThatIsLeftAloneIsForgotten() async throws {
        let state = try await enrolledState()
        for forget in [
            { $0.forgetWhisperToLearn() }, { $0.clearHistory() }, { $0.resetVoiceLockProfile() },
        ] as [@MainActor (AppState) -> Void] {
            state.whisperToLearn = WhisperToLearn(
                session: DictationSessionID(), microphone: nil, embedding: Self.whisperVoiceprint,
                stats: WhisperFromTake.heard(in: Self.whisperNoise(seconds: 6))
            )
            forget(state)
            XCTAssertNil(state.whisperToLearn)
            XCTAssertFalse(state.hasWhisperedVoiceMark)
        }
        for forget in [{ $0.clearHistory() }, { $0.resetVoiceLockProfile() }] as [@MainActor (AppState) -> Void] {
            state.shortWhispers = WhisperToLearn(
                session: DictationSessionID(), microphone: nil, embedding: Self.whisperVoiceprint,
                stats: WhisperFromTake.heard(in: Self.whisperNoise(seconds: 3))
            )
            forget(state)
            XCTAssertNil(state.shortWhispers)
        }
    }

    /// Another take's whisper is never learned with this one's click.
    func testOnlyTheTakeThatWasPutInTeaches() async throws {
        let (state, overlay) = try await putInAWaitingWhisper(teaches: Self.whisperVoiceprint) { state in
            state.whisperToLearn = state.whisperToLearn.map {
                WhisperToLearn(session: DictationSessionID(), microphone: $0.microphone, embedding: $0.embedding, stats: $0.stats)
            }
        }
        XCTAssertEqual(overlay.shownTake.voiceOffer?.actionTitle, "Add my whisper…")
        XCTAssertNil(state.whisperToLearn)
        XCTAssertFalse(state.hasWhisperedVoiceMark)
    }

    /// Two ways lead to the whisper lesson: a click on a waiting whisper, and whispers that went
    /// in by themselves (`WhispersHeard`). Whichever asks first, the other is quiet for a day.
    func testTheLessonIsNotOfferedAgainByAClickOnTheSameDay() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        harness.overlayOverride = overlay
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.30 }
        var now = Date(timeIntervalSince1970: 1_798_272_000)
        state.voiceOfferClock = { now }
        state.voiceOfferState.recordShown(.firstWhisper, at: now)

        let days: [(later: TimeInterval, offered: VoiceOfferKind?)] = [(3_600, nil), (86_400, .whisper)]
        for (later, offered) in days {
            now += later
            try await dictate(state, text: "Meet me near the library at five", samples: Self.whisperNoise(seconds: 3.0))
            XCTAssertEqual(state.waitingWords?.holdReason, .unverifiedWhisper)
            state.performWaitingAction()
            try await waitUntil { state.dictationState == .idle && state.waitingWords == nil }
            XCTAssertEqual(overlay.shownTake.voiceOffer?.kind, offered)
        }
        XCTAssertEqual(state.voiceOfferState.firstWhisper.shownCount, 1)
        XCTAssertEqual(state.voiceOfferState.whisper.shownCount, 1)
    }

    /// Any other sentence that waited says nothing about whispers.
    func testAnOrdinaryTakePutInByAClickOffersNothing() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(5))
        harness.overlayOverride = overlay
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.10 }

        try await dictate(state, text: "Send the notes to Anna today please", samples: Self.sineTone(seconds: 3, amplitude: 0.3))
        XCTAssertNotNil(state.waitingWords)
        XCTAssertNotEqual(state.waitingWords?.holdReason, .unverifiedWhisper)
        state.performWaitingAction()
        try await waitUntil { state.dictationState == .idle && state.waitingWords == nil }
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertNotNil(overlay.shownTake.outcome)
    }
}

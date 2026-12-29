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

        // Reloading from disk preserves holdReason and accessibility announces Held for review.
        let reloaded = harness.makeState()
        XCTAssertEqual(reloaded.history.first?.holdReason, .veryQuietAmbiguous)
        let row = RowWords(entry, isCovered: false)
        XCTAssertTrue(row.spokenValue.contains("Held for review"))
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

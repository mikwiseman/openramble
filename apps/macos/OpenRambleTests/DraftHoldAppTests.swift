import DictationCore
import Foundation
import LocalASR
import XCTest

/// End-to-end Mac app tests proving the unified `DraftHoldRule` wires through
/// `AppState` -> `DictationController` -> `DictationHistoryStore` (including without
/// Voice Cleaner, on changed microphones, very quiet takes, short replies, and
/// unverified whispers): words that may be somebody else's go nowhere, nobody is
/// asked about them, and History keeps them.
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
        // Deterministic bursty high-frequency breathy noise (low voicing, rising breath band).
        let count = Int(seconds * 16_000)
        var seed: UInt64 = 0x5EED_CAFE_1234_5678
        var prev: Float = 0
        return (0..<count).map { i in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let u = Float(Int64(bitPattern: seed) >> 33) / Float(Int32.max)
            let hp = u - 0.85 * prev
            prev = u
            let burst = Float(0.08 + 0.92 * abs(sin(2.0 * .pi * 0.7 * Double(i) / 16_000.0)))
            return amplitude * 1.25 * burst * hp
        }
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    /// They stay out: nothing in the document, no card and no question, one line, and a row in
    /// History that says why.
    @discardableResult
    private func assertStaysOut(
        _ state: AppState, _ words: String, _ reason: DraftHoldReason,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> HistoryEntry {
        let typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty, "never pasted", file: file, line: line)
        XCTAssertNil(state.waitingWords, "nobody is asked", file: file, line: line)
        XCTAssertNil(state.lastTakeText, "the next paste brings the person's own words", file: file, line: line)
        XCTAssertTrue(harness.copied.isEmpty, "the clipboard is the person's", file: file, line: line)
        try await waitUntil({ state.lastNotice?.topic == .notYou }, file: file, line: line)
        XCTAssertNil(state.lastNotice?.topic.button, file: file, line: line)

        let entry = try XCTUnwrap(state.history.first, file: file, line: line)
        XCTAssertEqual(entry.text, words, "never erased", file: file, line: line)
        XCTAssertTrue(entry.isHeldForReview, file: file, line: line)
        XCTAssertEqual(entry.holdReason, reason, file: file, line: line)
        return entry
    }

    func testAChangedMicrophoneKeepsDoubtfulWordsOutEvenWithoutVoiceCleaner() async throws {
        let state = try await enrolledState(enrolledDevice: "BuiltInMic", activeDevice: "USBHeadset")
        state.cleanerLikenessOfSound = { _, _ in 0.44 }
        let phrase = "Meet me at the station on Friday"

        try await dictate(state, text: phrase, samples: Self.sineTone(seconds: 3.0, amplitude: 0.2))
        let entry = try await assertStaysOut(state, phrase, .microphoneChanged)

        // Whoever wants them after all takes them from the list.
        XCTAssertTrue(state.copyHistoryEntry(entry))
        XCTAssertEqual(harness.copied, [phrase])
    }

    /// "Your recording is saved" and "couldn't be saved" in one line tell nobody anything.
    func testWhereTheListCannotBeWrittenTheMessageSaysOneThing() async throws {
        let support = try AppPaths(root: harness.root).support()
        FileManager.default.createFile(atPath: support.appending(path: "History").path, contents: Data())
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.40 }

        try await dictate(state, text: "Send it tonight, please", samples: Self.sineTone(seconds: 3.0, amplitude: 0.004))
        try await waitUntil { state.lastNotice?.topic == .notYou }
        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertEqual(notice.reason, .storage)
        XCTAssertFalse(notice.message.contains(L10n.mac("This dictation couldn’t be saved.")))
    }

    /// The last voice check can still make a quiet take a guess.
    func testAGuessStaysOutOfLessonsAndTotals() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer())
        harness.overlayOverride = overlay
        harness.inserter.frontmost = TargetApplication(
            bundleIdentifier: "com.apple.Notes", processIdentifier: 42, localizedName: "Notes"
        )
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.62 }
        try await dictate(state, text: "The earlier sentence.", samples: Self.sineTone(seconds: 3, amplitude: 0.2))
        let counted = state.rambleStats
        state.learnFromEdits = true
        let reads = harness.focusedField.captured
        state.cleanerLikenessOfSound = { _, _ in 0.40 }
        state.controller?.knowsVoice = { false }
        let phrase = "Please send the updated budget tonight"
        try await dictate(state, text: phrase, samples: Self.sineTone(seconds: 3, amplitude: 0.004))
        // The window hears of it a moment after the take has ended, in its own line of work.
        try await waitUntil { overlay.shownTake.outcome == .unsure }
        XCTAssertEqual(harness.focusedField.captured, reads)
        XCTAssertEqual(state.rambleStats, counted)
        let guess = try XCTUnwrap(state.history.first)
        XCTAssertNil(guess.spokenTake)
        XCTAssertFalse(guess.mayTeachOwner)
        XCTAssertFalse(state.canContinueHistoryEntry(guess))

        await overlay.dismiss()
    }

    func testAVeryQuietTakeStaysOutAndHistoryKeepsWhy() async throws {
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.40 }
        let phrase = "Please send the updated budget tonight"

        // Peak 0.004 -> ~-51 dBFS (< -45 dBFS absolute ceiling).
        try await dictate(state, text: phrase, samples: Self.sineTone(seconds: 3.0, amplitude: 0.004))
        let entry = try await assertStaysOut(state, phrase, .veryQuietAmbiguous)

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
        try await assertStaysOut(state, "Да, хорошо", .shortUtteranceUncertain)

        // Same short phrase with strong owner likeness pastes directly.
        state.cleanerLikenessOfSound = { _, _ in 0.62 }
        try await dictate(state, text: "Да, хорошо", samples: Self.sineTone(seconds: 1.2, amplitude: 0.2))
        let typed = await harness.inserter.insertedTexts
        XCTAssertEqual(typed, ["Да, хорошо"])
    }

    /// It teaches nothing, either, and Home offers no lesson because of it.
    func testAWhisperThatMayBeSomebodyElsesStaysOutAndTeachesNothing() async throws {
        let state = try await enrolledState()
        state.cleanerLikenessOfSound = { _, _ in 0.30 }
        state.voiceOfSound = { [voice = Self.whisperVoiceprint] _ in voice }
        let phrase = "Meet me near the library at five"

        try await dictate(state, text: phrase, samples: Self.whisperNoise(seconds: 3.0))
        try await assertStaysOut(state, phrase, .unverifiedWhisper)
        XCTAssertFalse(state.hasWhisperedVoiceMark)
        XCTAssertNil(state.homeOffer)
    }

    /// A little like the owner's voice, as their whisper is.
    private static let whisperVoiceprint: [Float] = (0..<VoiceLockGate.embeddingDimension).map { $0 == 0 ? 0.6 : $0 == 5 ? 0.8 : 0 }

    /// The listener has queued a main actor task, but Delete all runs before that task begins.
    func testDeleteAllForgetsAWhisperStillOnItsWay() async throws {
        let provider = OreThreeMicProvider(isEnabled: { false }, aimsAtMe: { _ in true })
        harness.threeMicProvider = provider
        let state = try await enrolledState()
        state.voiceLockEnabled = false
        let whisper = try XCTUnwrap(AimSigns([1, 0, 0, 0, 0, 0]))
        let old = Self.whisperNoise(seconds: 6), fresh = Self.whisperNoise(seconds: 7)
        state.voiceOfSound = { [voice = Self.whisperVoiceprint] samples in
            XCTAssertEqual(samples.count, fresh.count, "the deleted whisper reached the speaker model")
            return voice
        }
        provider.heard(old, signs: [whisper])
        state.clearHistory()
        provider.heard(fresh, signs: [whisper])
        try await waitUntil { state.lastWhisper.voice == Self.whisperVoiceprint }
    }

    /// Somebody who taught no voice whispers: that voice leads the next whisper, stands in no
    /// lesson, and goes with "Delete my voice". Whoever is known is led by their own.
    func testAWhisperLeadsTheNextOneWhereNoVoiceIsTaught() async throws {
        let state = try await enrolledState()
        state.voiceOfSound = { [voice = Self.whisperVoiceprint] _ in voice }
        await state.rememberWhisper(Self.whisperNoise(seconds: 6))
        XCTAssertNil(state.lastWhisper.voice, "their lesson knows more")

        state.voiceLockEnabled = false
        await state.rememberWhisper(Self.whisperNoise(seconds: 6))
        XCTAssertEqual(state.lastWhisper.voice, Self.whisperVoiceprint)
        XCTAssertFalse(state.hasWhisperedVoiceMark)
        state.forgetLastWhisper()
        XCTAssertNil(state.lastWhisper.voice)
    }
}

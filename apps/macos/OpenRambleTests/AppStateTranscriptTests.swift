import DictationAudio
import DictationCore
import XCTest

/// The live transcript: segments the recorder hands over become paragraphs
/// while the recording runs, dictation always wins the engine, and the
/// engine is never given back underneath a recording.
@MainActor
final class AppStateTranscriptTests: XCTestCase {
    private var harness: AppHarness!

    private func makeHarness() throws -> AppHarness {
        let harness = try AppHarness()
        harness.permissions.microphoneGranted = true
        // These tests are about the microphone path; the other side has its
        // own suite. Declined, the button records without asking first.
        harness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        self.harness = harness
        return harness
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () async -> Bool,
        timeout: Duration = .seconds(60),
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) {
            if ContinuousClock.now > deadline {
                XCTFail("timed out waiting", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Two seconds of "speech" under the recording, as the recorder would have
    /// written it — left open, because the recorder is still writing.
    private func writeSpeech(into harness: AppHarness, frames: Int = 32_000) throws -> MeetingWriter {
        let directory = try XCTUnwrap(harness.meetingCapture.directory)
        let writer = MeetingWriter(directory: directory)
        try writer.open()
        try writer.append(
            microphone: [Float](repeating: 0.5, count: frames),
            system: [Float](repeating: 0, count: frames)
        )
        return writer
    }

    func testSegmentsBecomeParagraphsWhileRecordingAndTheTranscriptIsFiledAtStop() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Can everyone hear me?")
        harness.recognizer = recognizer
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }

        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        let writer = try writeSpeech(into: harness)
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { !state.liveTranscript.isEmpty }
        let paragraph = try XCTUnwrap(state.liveTranscript.first)
        XCTAssertEqual(paragraph.text, "Can everyone hear me?")
        XCTAssertEqual(paragraph.channel, .microphone)
        XCTAssertEqual(paragraph.start, 0)
        XCTAssertEqual(paragraph.end, 2)
        XCTAssertEqual(state.transcriptBacklogSeconds, 0, accuracy: 0.001)
        let live = try XCTUnwrap(state.liveRecording)
        XCTAssertEqual(state.transcript(for: live.id).map(\.text), ["Can everyone hear me?"], "live text is what the pane shows")

        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
        let filed = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(filed.transcriptionState, .complete)
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        XCTAssertEqual(store.transcript(for: filed.id)?.utterances.map(\.text), ["Can everyone hear me?"])
        XCTAssertEqual(state.transcript(for: filed.id).map(\.text), ["Can everyone hear me?"])
    }

    func testTheOtherSideIsItsOwnParagraph() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Loud and clear.")
        harness.recognizer = recognizer
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        let writer = try writeSpeech(into: harness, frames: 64_000)
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .system, startFrame: 32_000, frameCount: 32_000))
        try await waitUntil { state.liveTranscript.count == 2 }
        XCTAssertEqual(state.liveTranscript.map(\.channel), [.microphone, .system])
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.transcribingRecordingID == nil }
    }

    func testTheEngineIsNotUnloadedWhileARecordingRunsAndIsAfterwards() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        harness.recognizer = ReadinessControlledRecognizer()
        harness.idleUnloadDelayOverride = .milliseconds(40)
        // Setup keeps the engine, so the countdown waits for real activity.
        harness.defaults.set(false, forKey: AppState.onboardingCompletedKey)
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }

        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(state.isEngineReady, "the countdown does not run under a recording")

        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
        try await waitUntil { !state.isEngineReady }
    }

    func testRecordingStartedDuringIdleUnloadWarmsTheEngineAgain() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.holdNextIdleUnload()
        harness.recognizer = recognizer
        harness.idleUnloadDelayOverride = .milliseconds(40)
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }

        // Ready arms the countdown, and the held unload waits mid-flight.
        try await waitUntil { await recognizer.isIdleUnloadWaiting }
        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        await recognizer.finishIdleUnload()

        try await waitUntil {
            let warmUps = await recognizer.warmUps
            return state.isEngineReady && warmUps == 2
        }
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
        try await waitUntil { !state.isEngineReady }
    }

    func testRepeatedFailuresPauseTranscriptionAndRetryTakesItUpAgain() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesError(CocoaError(.fileReadCorruptFile))
        harness.recognizer = recognizer
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        let writer = try writeSpeech(into: harness, frames: 160_000)
        for index in 0..<4 {
            harness.meetingCapture.emitSegment(
                MeetingSegmentRef(channel: .microphone, startFrame: index * 32_000, frameCount: 32_000)
            )
        }
        try await waitUntil { state.isTranscriptionPaused }
        XCTAssertEqual(state.liveTranscript.filter(\.isFailed).count, 3, "three failed paragraphs, then the queue held")
        XCTAssertGreaterThan(state.transcriptBacklogSeconds, 0, "the fourth is still waiting")

        await recognizer.setSamplesError(nil)
        await recognizer.setSamplesText("Back again.")
        state.resumeTranscription()
        try await waitUntil { state.liveTranscript.contains { $0.text == "Back again." } }
        XCTAssertFalse(state.isTranscriptionPaused)
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.transcribingRecordingID == nil }
        let filed = try XCTUnwrap(state.recordings.first)
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let saved = try XCTUnwrap(store.transcript(for: filed.id))
        XCTAssertEqual(saved.utterances.map(\.isFailed), [true, true, true, false])
        XCTAssertEqual(saved.utterances.last?.text, "Back again.")
        XCTAssertEqual(filed.transcriptionState, .partial, "Retry resumed the queue but did not recover the first three paragraphs")
        XCTAssertNotNil(store.rawAudioURL(for: filed.id))
    }

    /// The queue never paused. Its last successful answer cannot fill the
    /// hole left by an earlier failure or make it safe to discard the WAV.
    func testAnEarlierDecodeFailureKeepsAnOtherwiseFinishedNoteRetryable() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        await recognizer.setSamplesError(CocoaError(.fileReadCorruptFile))
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        state.startNewRecording()
        try await waitUntil { state.meetingState == .recording }
        harness.meetingCapture.frames = 64_000
        let writer = try writeSpeech(into: harness, frames: 64_000)
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { state.liveTranscript.count == 1 }
        XCTAssertTrue(state.liveTranscript.first?.isFailed == true)
        XCTAssertFalse(state.isTranscriptionPaused)

        await recognizer.setSamplesError(nil)
        await recognizer.setSamplesText("Still here.")
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 32_000, frameCount: 32_000))
        try await waitUntil { state.liveTranscript.count == 2 }
        XCTAssertFalse(state.isTranscriptionPaused)
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }

        let filed = try XCTUnwrap(state.recordings.first)
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let saved = try XCTUnwrap(store.transcript(for: filed.id))
        XCTAssertEqual(saved.utterances.map(\.isFailed), [true, false])
        XCTAssertEqual(saved.utterances.map(\.text), ["", "Still here."])
        XCTAssertEqual(filed.transcriptionState, .partial)
        XCTAssertNotNil(store.rawAudioURL(for: filed.id))
        XCTAssertTrue(state.canTranscribeAgain(filed))
    }

    func testOnlyMeUsesTheInputForEachPhraseEvenAfterChangingBack() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        try harness.installDiarizationModelMarker()
        harness.activeInputDeviceUIDOverride = { _ in "a" }
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = harness.makeState()
        let a = VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "a"
        )
        var b = a
        b.enrolledDeviceUID = "b"
        b.embedding[0] = -a.embedding[0]
        state.voiceLockProfiles = ["a": a, "b": b]
        try await waitUntil { state.isEngineReady && state.diarizationModelState.isReady }
        XCTAssertFalse(state.writeOnlyMe(true))
        state.startRecording(includingSystemAudio: false, solo: true)
        try await waitUntil { state.meetingState == .recording }
        let id = try XCTUnwrap(state.liveRecording?.id)
        let capture = harness.meetingCapture
        capture.microphoneUIDs = { frames in
            if frames == 0..<4_000 || frames == 8_000..<12_000 { return ["a"] }
            if frames == 4_000..<8_000 { return ["b"] }
            if frames == 3_999..<4_001 { return ["a", "b"] }
            return [nil]
        }
        state.pauseRecording()
        try await waitUntil { state.meetingState == .paused }
        state.resumeRecording()
        try await waitUntil { state.meetingState == .recording }
        XCTAssertEqual(state.noteReference(for: id, frames: 0..<4_000), a)
        XCTAssertEqual(state.noteReference(for: id, frames: 4_000..<8_000), b)
        XCTAssertEqual(state.noteReference(for: id, frames: 8_000..<12_000), a)
        XCTAssertNil(state.noteReference(for: id, frames: 3_999..<4_001))
        XCTAssertNil(state.noteReference(for: id, frames: 12_000..<13_000))

        // A different capture can be running by the time the first one decodes.
        let writer = try writeSpeech(into: harness, frames: 12_000)
        capture.frames = 12_000
        await recognizer.holdNextSample()
        capture.emitSegment(.init(channel: .microphone, startFrame: 0, frameCount: 4_000))
        try writer.finish()
        try await waitUntil { await recognizer.isSampleWaiting }
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
        let second = FakeMeetingCapture()
        second.microphoneUIDs = { _ in ["b"] }
        harness.nextMeetingCapture.withLock { $0 = second }
        state.startRecording(includingSystemAudio: false, solo: true)
        try await waitUntil { state.meetingState == .recording }
        let newID = try XCTUnwrap(state.liveRecording?.id)
        XCTAssertEqual(state.noteReference(for: id, frames: 0..<4_000), a)
        XCTAssertEqual(state.noteReference(for: newID, frames: 0..<4_000), b)
        await recognizer.finishSample()
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
    }

    /// The first and last segments are outside the locked part. A switch
    /// inside the middle segment protects that whole segment. All three
    /// callbacks arrive after returning to Everyone.
    func testOnlyMeProtectsAnIntervalInsideASegmentButNotItsNeighbours() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        let state = try await lockedNote(harness, recognizer)
        XCTAssertFalse(state.writeOnlyMe(false))
        harness.meetingCapture.frames = 96_000
        let writer = try writeSpeech(into: harness, frames: 96_000)
        try writer.finish()
        harness.meetingCapture.recordedThrough = 40_000
        state.voiceLockEnabled = true
        XCTAssertTrue(state.isVoiceLockActive)
        harness.meetingCapture.recordedThrough = 56_000
        XCTAssertFalse(state.writeOnlyMe(false))
        harness.meetingCapture.recordedThrough = 96_000
        for (index, text) in ["Before.", "Private.", "After."].enumerated() {
            await recognizer.setSamplesText(text)
            harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: index * 32_000, frameCount: 32_000))
            try await waitUntil {
                let count = await recognizer.sampleDecodes
                return count == index + 1 && state.transcriptBacklogSeconds == 0
            }
        }
        XCTAssertEqual(state.liveTranscript.map(\.text), ["Before.", "", "After."])
        XCTAssertEqual(state.liveTranscript.map(\.isFailed), [false, true, false])
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
        XCTAssertEqual(state.recordings.first?.transcriptionState, .partial)
    }

    /// Speech that crosses a switch belongs to the more private setting.
    /// Start and end use the file's frame clock, including a delayed callback.
    func testSoloNoteUsesTheLimitInForceWhenEachWordWasRecorded() {
        var audience = NoteAudience()
        XCTAssertEqual(audience.requirement(for: 0..<12), .everyone)
        audience.change(at: 30, to: .owner(lesson: 1))
        audience.change(at: 50, to: .everyone)
        XCTAssertEqual(audience.requirement(for: 0..<30), .everyone)
        XCTAssertEqual(audience.requirement(for: 30..<50), .owner(lesson: 1))
        XCTAssertEqual(audience.requirement(for: 50..<60), .everyone)
        XCTAssertEqual(audience.requirement(for: 0..<31), .owner(lesson: 1))
        XCTAssertEqual(audience.requirement(for: 49..<90), .owner(lesson: 1))
        XCTAssertEqual(audience.requirement(for: 29..<54), .owner(lesson: 1))
        audience.change(at: 65, to: .owner(lesson: 2))
        XCTAssertEqual(audience.requirement(for: 46..<82), .unavailable)
        XCTAssertEqual(audience.requirement(for: 56..<64), .everyone)
        XCTAssertEqual(audience.requirement(for: 56..<82), .owner(lesson: 2))
        audience.change(at: 65, to: .everyone)
        XCTAssertEqual(audience.requirement(for: 50..<82), .everyone)
    }

    func testVoiceNoteProtectsAClosedSegmentWhoseCallbackArrivesLate() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("This was said in private.")
        let state = try await lockedNote(harness, recognizer)
        let writer = try writeSpeech(into: harness)
        try writer.finish()
        harness.meetingCapture.recordedThrough = 32_000
        XCTAssertFalse(state.writeOnlyMe(false))
        // Delivery may happen later than the switch in Settings.
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { !state.liveTranscript.isEmpty }
        XCTAssertEqual(state.liveTranscript.map(\.isFailed), [true])
        XCTAssertTrue(state.liveTranscript.allSatisfy { $0.text.isEmpty })
        state.stopRecording()
        try await waitUntil { state.transcribingRecordingID == nil }
        XCTAssertEqual(state.recordings.first?.transcriptionState, .partial)
    }

    /// A voice note with Voice Lock on, of a person whose voice is known.
    private func lockedNote(_ harness: AppHarness, _ recognizer: ReadinessControlledRecognizer) async throws -> AppState {
        harness.recognizer = recognizer
        let state = harness.makeState()
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        try await waitUntil { state.isEngineReady }
        state.startRecording(includingSystemAudio: false, solo: true)
        try await waitUntil { state.meetingState == .recording }
        return state
    }

    /// Without its small model the lock cannot say whose words these are. The
    /// note says so and keeps its sound, instead of "no speech was heard".
    func testANoteTheLockCouldNotCompareKeepsItsSound() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("A thought to keep.")
        let state = try await lockedNote(harness, recognizer)
        let writer = try writeSpeech(into: harness)
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { !state.liveTranscript.isEmpty }
        XCTAssertEqual(state.liveTranscript.map(\.isFailed), [true])
        XCTAssertEqual(state.liveTranscript.map(\.text), [""], "nobody knows whose words they are")
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.transcribingRecordingID == nil }
        let filed = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(filed.transcriptionState, .partial)
        XCTAssertFalse(state.canTranscribeAgain(filed))
        XCTAssertFalse(state.writeOnlyMe(false))
        XCTAssertTrue(state.canTranscribeAgain(filed), "its whole sound is still there")
    }

    /// Like the Record button. The person chooses Only me after starting.
    /// The fake produces words even for a 250 ms input. Voice Lock must
    /// withhold that input at its duration precheck, before speaker inference.
    func testOnlyMeAlsoProtectsANoteStartedOnEveryone() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        try harness.installDiarizationModelMarker()
        harness.activeInputDeviceUIDOverride = { _ in "mic" }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Synthetic bystander.")
        harness.recognizer = recognizer
        let state = harness.makeState()
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        try await waitUntil { state.isEngineReady && state.diarizationModelState.isReady }
        XCTAssertFalse(state.isVoiceLockActive)
        state.startRecording(includingSystemAudio: false, solo: true)
        try await waitUntil { state.meetingState == .recording }
        XCTAssertFalse(state.writeOnlyMe(true), "An enrolled voice needs no lesson")
        XCTAssertTrue(state.isVoiceLockActive)
        let note = try XCTUnwrap(state.liveRecording?.id)
        XCTAssertEqual(state.noteReference(for: note, frames: 0..<4_000)?.enrolledDeviceUID, "mic")
        harness.meetingCapture.microphoneUIDs = { _ in ["headset", "mic"] }
        XCTAssertEqual(state.noteReference(for: note, frames: 0..<4_000)?.enrolledDeviceUID, "mic")
        harness.meetingCapture.frames = 4_000
        let writer = try writeSpeech(into: harness, frames: 4_000)
        try writer.finish()
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 4_000))
        try await waitUntil {
            let started = await recognizer.sampleDecodes > 0
            return started && state.transcriptBacklogSeconds == 0
        }
        XCTAssertTrue(state.liveTranscript.allSatisfy { $0.text.isEmpty })
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
        let id = try XCTUnwrap(state.recordings.first?.id)
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let transcript = try XCTUnwrap(store.transcript(for: id))
        XCTAssertTrue(transcript.utterances.allSatisfy { $0.text.isEmpty })
    }

    /// A temporary engine error keeps an earlier, locked segment in flight.
    /// Selecting Everyone for future speech cannot reveal the earlier words.
    func testEveryoneCannotReleaseEarlierOnlyMeAudioAwaitingRetry() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Synthetic earlier words.")
        await recognizer.setSamplesError(ASREngineError.modelsNotLoaded)
        let state = try await lockedNote(harness, recognizer)
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertFalse(state.diarizationModelState.isReady)
        let writer = try writeSpeech(into: harness)
        try writer.finish()
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { await recognizer.sampleDecodes > 0 }
        XCTAssertGreaterThan(state.transcriptBacklogSeconds, 0)
        XCTAssertFalse(state.writeOnlyMe(false))
        XCTAssertFalse(state.isVoiceLockActive)
        await recognizer.setSamplesError(nil)
        try await waitUntil { state.transcriptBacklogSeconds == 0 }
        let attempts = await recognizer.sampleDecodes
        XCTAssertGreaterThanOrEqual(attempts, 2)
        XCTAssertEqual(state.liveTranscript.map(\.text), [""])
        XCTAssertEqual(state.liveTranscript.map(\.isFailed), [true])
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
        let filed = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(filed.transcriptionState, .partial)
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let transcript = try XCTUnwrap(store.transcript(for: filed.id))
        XCTAssertEqual(transcript.utterances.map(\.text), [""])
    }

    /// "Everyone" in the middle of a note: from there on everyone is
    /// written, the person too.
    func testANoteGoesOnWhenTheLockIsSwitchedOff() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Now both of us.")
        let state = try await lockedNote(harness, recognizer)
        XCTAssertFalse(state.writeOnlyMe(false))
        let writer = try writeSpeech(into: harness)
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { !state.liveTranscript.isEmpty }
        XCTAssertEqual(state.liveTranscript.map(\.text), ["Now both of us."])
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.transcribingRecordingID == nil }
        XCTAssertEqual(state.recordings.first?.transcriptionState, .complete)
    }

    /// The speaker check can fail even though recognition works. Nobody
    /// should need to press Retry to write the next, unrestricted segment.
    func testThreeUnavailableVoiceChecksDoNotPauseEveryone() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Keep this out.")
        let state = try await lockedNote(harness, recognizer)
        XCTAssertFalse(state.diarizationModelState.isReady)
        harness.meetingCapture.frames = 128_000
        let writer = try writeSpeech(into: harness, frames: 128_000)
        for index in 0..<3 {
            harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: index * 32_000, frameCount: 32_000))
            try await waitUntil { state.liveTranscript.count == index + 1 }
        }
        XCTAssertEqual(state.liveTranscript.map(\.isFailed), [true, true, true])
        XCTAssertFalse(state.writeOnlyMe(false))
        await recognizer.setSamplesText("Now both of us.")
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 96_000, frameCount: 32_000))
        try await waitUntil {
            state.liveTranscript.count == 4 || (state.isTranscriptionPaused && state.transcriptBacklogSeconds > 0)
        }
        XCTAssertFalse(state.isTranscriptionPaused)
        XCTAssertEqual(state.liveTranscript.map(\.text), ["", "", "", "Now both of us."])
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }
        let note = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(note.transcriptionState, .partial)
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        XCTAssertEqual(store.transcript(for: note.id)?.utterances.map(\.text), ["", "", "", "Now both of us."])
        XCTAssertNotNil(store.rawAudioURL(for: note.id))
    }

    /// Press ⌘N while the previous note's final answer is still pending.
    /// Both decodes succeed, so neither note should need a retry.
    func testStartingANewNoteWhileThePreviousOneDrainsDoesNotStrandIt() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        await recognizer.setSamplesText("First thought.")
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        state.startNewRecording()
        try await waitUntil { state.meetingState == .recording }
        let firstNote = try XCTUnwrap(state.liveRecording)
        let firstID = firstNote.id
        harness.meetingCapture.frames = 64_000
        let firstWriter = try writeSpeech(into: harness, frames: 64_000)
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { state.liveTranscript.count == 1 }
        await recognizer.setSamplesText("Last thought.")
        await recognizer.holdNextSample()
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 32_000, frameCount: 32_000))
        try firstWriter.finish()
        try await waitUntil { await recognizer.isSampleWaiting }
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
        XCTAssertEqual(state.transcribingRecordingID, firstID)

        state.startNewRecording()
        XCTAssertTrue(state.areWordsComing(for: firstID))
        XCTAssertEqual(state.transcript(for: firstID).map(\.text), ["First thought."])
        XCTAssertTrue(state.liveTranscript.isEmpty, "the new note starts with its own empty page")
        XCTAssertFalse(state.canMakePage(of: firstID), "an older note is still finishing")
        let progress = RecordingWork(state: state, recording: firstNote)
        XCTAssertEqual(progress.coming, WordsOnTheWay(title: RecordingsPlaceholder.stillTranscribing.title))
        await recognizer.finishSample()
        try await waitUntil { state.meetingState == .recording }
        let secondID = try XCTUnwrap(state.liveRecording?.id)
        XCTAssertNotEqual(secondID, firstID)
        await recognizer.setSamplesText("Second note.")
        harness.meetingCapture.frames = 32_000
        let secondWriter = try writeSpeech(into: harness)
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { state.liveTranscript.contains { $0.text == "Second note." } }
        try secondWriter.finish()
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && state.transcribingRecordingID == nil }

        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        XCTAssertEqual(store.metadata(for: secondID)?.transcriptionState, .complete)
        XCTAssertEqual(store.transcript(for: secondID)?.utterances.map(\.text), ["Second note."])
        let first = try XCTUnwrap(store.metadata(for: firstID))
        let text = try XCTUnwrap(store.transcript(for: firstID)).utterances.map(\.text).joined(separator: " ")
        XCTAssertEqual(first.transcriptionState, .complete)
        XCTAssertEqual(text, "First thought. Last thought.")
        XCTAssertEqual(state.transcript(for: firstID).map(\.text).joined(separator: " "), text)
        XCTAssertTrue(state.canMakePage(of: firstID))
        XCTAssertNil(progress.coming)
    }

    /// In the Trash its words have nowhere to go, and nobody is told that a
    /// recording continues.
    func testANoteInTheTrashStopsBeingTranscribed() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesError(ASREngineError.modelsNotLoaded)
        harness.recognizer = recognizer
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        let writer = try writeSpeech(into: harness)
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle && !state.recordings.isEmpty }
        let id = try XCTUnwrap(state.recordings.first?.id)
        state.trashRecordings([id])
        XCTAssertNil(state.transcribingRecordingID)
        XCTAssertTrue(state.recordings.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(state.lastNotice)
    }

    func testCopyTranscriptPutsThePlainTextOnTheClipboard() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Copied.")
        harness.recognizer = recognizer
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        let writer = try writeSpeech(into: harness)
        harness.meetingCapture.emitSegment(MeetingSegmentRef(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { !state.liveTranscript.isEmpty }
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.transcribingRecordingID == nil }
        let filed = try XCTUnwrap(state.recordings.first)
        state.copyTranscript(filed.id)
        XCTAssertEqual(harness.copied.last, "00:00:00\nCopied.", "the page of a short note shows no name either")
    }

    func testCopyDuringRecordingIncludesBothSourcesAndThePendingParagraphWithoutStopping() async throws {
        let harness = try makeHarness()
        defer { harness.tearDown() }
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        state.startRecording()
        try await waitUntil { state.meetingState == .recording }
        let id = try XCTUnwrap(state.liveRecording?.id)
        let writer = try writeSpeech(into: harness, frames: 128_000)

        await recognizer.setSamplesText("First paragraph.")
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 0, frameCount: 32_000))
        try await waitUntil { !state.liveTranscript.isEmpty }
        await recognizer.setSamplesText("The other side.")
        harness.meetingCapture.emitSegment(.init(channel: .system, startFrame: 32_000, frameCount: 32_000))
        try await waitUntil { state.liveTranscript.count == 2 }

        state.copyTranscript(id)
        let firstCopy = "You · 00:00:00\nFirst paragraph.\n\nOthers · 00:00:02\nThe other side."
        XCTAssertEqual(harness.copied.last, firstCopy)
        XCTAssertEqual(state.meetingState, .recording)
        XCTAssertEqual(harness.meetingCapture.stopCount, 0)
        XCTAssertEqual(harness.meetingCapture.pauseCount, 0)

        await recognizer.setSamplesText("Latest words.")
        harness.meetingCapture.emitSegment(.init(channel: .microphone, startFrame: 64_000, frameCount: 32_000))
        try await waitUntil { state.liveTranscript.count == 3 }
        XCTAssertEqual(harness.copied.last, firstCopy, "incoming text must not replace the copied snapshot")
        state.pauseRecording()
        try await waitUntil { state.meetingState == .paused }
        state.copyTranscript(id)
        XCTAssertEqual(harness.copied.last, firstCopy + "\n\nYou · 00:00:04\nLatest words.")
        XCTAssertEqual(state.meetingState, .paused)
        try writer.finish()
        state.stopRecording()
        try await waitUntil { state.transcribingRecordingID == nil }
    }
}

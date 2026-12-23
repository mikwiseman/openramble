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
        timeout: Duration = .seconds(3),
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
        XCTAssertEqual(state.recordings.first?.transcriptionState, .complete)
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

    /// "Everyone here" in the middle of a note: from there on everyone is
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
        XCTAssertEqual(harness.copied.last, "You · 00:00:00\nCopied.")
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

import AVFoundation
import DictationAudio
import DictationCore
import XCTest

/// A long recording asks "Still recording?" when the room has gone quiet,
/// stops itself only when nobody answers, keeps the part with sound in it,
/// and lets one tap record again.
@MainActor
final class StillRecordingTests: XCTestCase {
    private var harness: AppHarness!

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: Duration = .seconds(60),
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

    /// A recording whose file holds `loud` seconds of sound, then `quiet`
    /// seconds of nothing, as the recorder would have written it.
    private func recording(loud: Int, quiet: Int) async throws -> AppState {
        harness = try AppHarness()
        harness.permissions.microphoneGranted = true
        let state = harness.makeState()
        state.startRecording(includingSystemAudio: false)
        try await waitUntil { state.meetingState == .recording }
        let directory = try XCTUnwrap(harness.meetingCapture.directory)
        let writer = MeetingWriter(directory: directory)
        try writer.open()
        let rate = MeetingWriter.sampleRate
        try writer.append(
            microphone: [Float](repeating: 0.4, count: loud * rate),
            system: [Float](repeating: 0, count: loud * rate)
        )
        try writer.append(
            microphone: [Float](repeating: 0, count: quiet * rate),
            system: [Float](repeating: 0, count: quiet * rate)
        )
        try writer.finish()
        harness.meetingCapture.frames = (loud + quiet) * rate
        return state
    }

    func testNobodyAnsweringStopsKeepsTheSoundAndOffersToContinue() async throws {
        // The clock below is the watch's; the file only has to run past the cut.
        let state = try await recording(loud: 4, quiet: 30)
        state.observeLongRecording(at: 3, heard: true, otherAppUsesMicrophone: false)
        state.observeLongRecording(at: 60, heard: false, otherAppUsesMicrophone: false)
        XCTAssertNil(state.stillRecordingPrompt, "a minute of quiet is not worth a question")
        state.observeLongRecording(at: 130, heard: false, otherAppUsesMicrophone: false)
        XCTAssertEqual(state.stillRecordingPrompt, .question(callEnded: false))
        state.observeLongRecording(at: 400, heard: false, otherAppUsesMicrophone: false)
        XCTAssertEqual(state.meetingState, .recording, "it waits five minutes for an answer")
        state.observeLongRecording(at: 430, heard: false, otherAppUsesMicrophone: false)

        try await waitUntil { state.meetingState == .idle && !state.recordings.isEmpty }
        let filed = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(filed.duration, 5, accuracy: 0.001, "the last sound plus two seconds")
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        // Transcription may already have swapped the WAV for the compact AAC
        // archive, so measure whichever file the recording kept.
        let audio = try XCTUnwrap(store.audioURL(for: filed.id))
        let kept = try AVAudioFile(forReading: audio)
        XCTAssertEqual(Double(kept.length) / kept.fileFormat.sampleRate, 5, accuracy: 0.25, "AAC may add a few frames")
        XCTAssertEqual(state.stillRecordingPrompt, .stopped)
        XCTAssertEqual(harness.stillRecordingPrompts.last, .stopped)

        state.continueAfterQuietStop()
        XCTAssertNil(state.stillRecordingPrompt)
        try await waitUntil { state.meetingState == .recording }
        XCTAssertEqual(harness.meetingCapture.startCount, 2)
        XCTAssertEqual(harness.meetingCapture.includeSystemAudio, false, "continues the way it was recording")
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    func testKeepGoingHidesTheQuestionAndWaitsAgain() async throws {
        let state = try await recording(loud: 2, quiet: 10)
        state.observeLongRecording(at: 1, heard: true, otherAppUsesMicrophone: false)
        state.observeLongRecording(at: 125, heard: false, otherAppUsesMicrophone: false)
        XCTAssertEqual(state.stillRecordingPrompt, .question(callEnded: false))
        state.keepRecording()
        XCTAssertNil(state.stillRecordingPrompt)
        state.observeLongRecording(at: 500, heard: false, otherAppUsesMicrophone: false)
        XCTAssertEqual(state.meetingState, .recording, "an answer is never followed by a stop")
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    func testSoundTakesTheQuestionBack() async throws {
        let state = try await recording(loud: 2, quiet: 10)
        state.observeLongRecording(at: 1, heard: true, otherAppUsesMicrophone: false)
        state.observeLongRecording(at: 125, heard: false, otherAppUsesMicrophone: false)
        XCTAssertNotNil(state.stillRecordingPrompt)
        state.observeLongRecording(at: 126, heard: true, otherAppUsesMicrophone: false)
        XCTAssertNil(state.stillRecordingPrompt)
        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    /// Stop from the question is the person's own stop: nothing is cut.
    func testStopFromTheQuestionKeepsEverything() async throws {
        let state = try await recording(loud: 2, quiet: 10)
        state.observeLongRecording(at: 1, heard: true, otherAppUsesMicrophone: false)
        state.observeLongRecording(at: 125, heard: false, otherAppUsesMicrophone: false)
        state.stopRecordingFromQuestion()
        try await waitUntil { state.meetingState == .idle && !state.recordings.isEmpty }
        XCTAssertEqual(try XCTUnwrap(state.recordings.first).duration, 12, accuracy: 0.001)
        XCTAssertNil(state.stillRecordingPrompt)
    }

    func testTheEndOfACallAsks() async throws {
        let state = try await recording(loud: 2, quiet: 10)
        for second in 0...40 {
            state.observeLongRecording(at: TimeInterval(second), heard: true, otherAppUsesMicrophone: true)
        }
        for second in 41...50 {
            state.observeLongRecording(at: TimeInterval(second), heard: true, otherAppUsesMicrophone: false)
        }
        XCTAssertEqual(state.stillRecordingPrompt, .question(callEnded: true))
        state.stopRecordingFromQuestion()
        try await waitUntil { state.meetingState == .idle }
    }
}

import DictationCore
import XCTest

@MainActor
final class EditModeAndSummaryTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        try harness.installModelMarker()
        harness.permissions.accessibilityGranted = true
        harness.permissions.microphoneGranted = true
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    func testEditModeRewritesSelectedTextAndLeavesNormalDictationClean() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        state.refreshPermissions()

        harness.focusedField.selected = "hey can u pls send the deck asap thx"
        harness.transcription.text = "Make this polite and concise."
        harness.intelligence.rewrittenResult = "Could you please send the deck when you have a moment?"

        harness.editSelectionMonitor.onPress?()
        for _ in 0..<200 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(state.isEditingSelection)

        harness.editSelectionMonitor.onPress?()
        for _ in 0..<400 {
            let count = await harness.inserter.insertedTexts.count
            if state.dictationState == .idle && count >= 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(harness.intelligence.lastRewrite?.text, "hey can u pls send the deck asap thx")
        XCTAssertEqual(harness.intelligence.lastRewrite?.instruction, "Make this polite and concise.")
        let firstInserted = await harness.inserter.insertedTexts.last
        XCTAssertEqual(firstInserted, "Could you please send the deck when you have a moment?")
        XCTAssertFalse(state.isEditingSelection)

        // Subsequent normal dictation must bypass the on-device LLM completely.
        harness.transcription.text = "Normal verbatim dictation."
        harness.monitor.onPress?()
        for _ in 0..<200 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        harness.monitor.onRelease?()
        for _ in 0..<400 {
            let count = await harness.inserter.insertedTexts.count
            if state.dictationState == .idle && count >= 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let secondInserted = await harness.inserter.insertedTexts.last
        XCTAssertEqual(secondInserted, "Normal verbatim dictation.")
    }

    func testEditCannotReplaceANewerSelection() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        state.refreshPermissions()
        harness.focusedField.selected = "Original words"
        harness.transcription.text = "Make this concise."
        harness.intelligence.rewrittenResult = "Revised."
        harness.editSelectionMonitor.onPress?()
        for _ in 0..<200 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)
        harness.focusedField.selected = "Different words"
        harness.editSelectionMonitor.onPress?()
        for _ in 0..<400 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .idle)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        XCTAssertNil(state.recoveredText)
        XCTAssertEqual(state.history.first?.text, "Make this concise.")
    }

    func testSummarizeRecordingPersistsSummaryToMetadata() async throws {
        let paths = AppPaths(root: harness.root)
        let store = MeetingStore(root: try paths.recordings())
        let id = UUID()
        let meta = MeetingRecordingMetadata(
            id: id,
            startedAt: Date(),
            duration: 95,
            title: "Launch Review",
            systemAudio: SystemAudioSummary(wasRequested: true),
            transcriptionState: .complete
        )
        try store.write(meta)
        try store.write(
            MeetingTranscript(utterances: [
                MeetingUtterance(channel: .microphone, start: 0, end: 5, text: "Let's ship macOS and iOS together."),
            ]),
            for: id
        )

        let state = harness.makeState()
        state.loadTranscript(id)
        state.summarizeRecording(id)

        for _ in 0..<200 where state.summarizingRecordingID != nil || state.recordings.first(where: { $0.id == id })?.summary == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        let updated = try XCTUnwrap(state.recordings.first(where: { $0.id == id }))
        XCTAssertEqual(updated.summary?.overview, "Aligned on shipping the unified release.")
        XCTAssertEqual(updated.summary?.decisions, ["Ship macOS and iOS together."])
        XCTAssertEqual(store.metadata(for: id)?.summary?.actionItems, ["Verify TestFlight build."])
    }
}

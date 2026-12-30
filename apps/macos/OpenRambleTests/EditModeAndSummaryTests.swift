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
        for _ in 0..<12_000 where state.dictationState != .listening {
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
        for _ in 0..<12_000 where state.dictationState != .listening {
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

    private func failedEdit() async throws -> AppState {
        let state = harness.makeState()
        await state.refreshModelState()
        state.refreshPermissions()
        harness.focusedField.selected = "The original selection."
        harness.transcription.text = "Make it shorter."
        harness.editSelectionMonitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(state.isEditingSelection)
        harness.intelligence.available = false
        harness.editSelectionMonitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(state.isEditingSelection)
        return state
    }

    func testVoiceEditRetriesTheRewriteWithoutPastingItsInstruction() async throws {
        let state = try await failedEdit()
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.text, "Make it shorter.")
        XCTAssertNotNil(state.historyAudioURL(for: entry))
        XCTAssertEqual(state.waitingWords?.words, entry.text)
        XCTAssertEqual(state.waitingWords?.actionVerb, L10n.tr("Retry"))
        XCTAssertNil(state.lastTakeText)
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertTrue(state.menuTakes.isEmpty)
        XCTAssertTrue(harness.copied.isEmpty)

        harness.intelligence.available = true
        harness.intelligence.rewrittenResult = "  "
        state.performWaitingAction()
        for _ in 0..<12_000 where state.isRecoveryOperationActive { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.waitingWords?.words, entry.text)
        XCTAssertTrue(harness.copied.isEmpty)
        let sent = await harness.inserter.insertedTexts
        XCTAssertTrue(sent.isEmpty)

        harness.intelligence.rewrittenResult = "Shorter."
        state.retryRecoveredText()
        for _ in 0..<12_000 where state.isRecoveryOperationActive { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(harness.intelligence.lastRewrite?.instruction, entry.text)
        let retried = await harness.inserter.insertedTexts
        XCTAssertEqual(retried, ["Shorter."])
        XCTAssertEqual(state.lastTakeText, "Shorter.")
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(state.history, [entry])
        XCTAssertTrue(harness.copied.isEmpty)
    }

    func testDeletingTheFailedEditCancelsItsRetry() async throws {
        let state = try await failedEdit()
        let entry = try XCTUnwrap(state.history.first)
        harness.intelligence.available = true
        state.performWaitingAction()
        state.deleteHistoryEntry(entry)
        for _ in 0..<12_000 where state.isRecoveryOperationActive { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.lastTakeText)
        let sent = await harness.inserter.insertedTexts
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(harness.copied.isEmpty)
    }

    func testEditCannotReplaceANewerSelection() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        state.refreshPermissions()
        harness.focusedField.selected = "Original words"
        harness.transcription.text = "Make this concise."
        harness.intelligence.rewrittenResult = "Revised."
        harness.editSelectionMonitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)
        harness.focusedField.selected = "Different words"
        harness.editSelectionMonitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .idle {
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

        for _ in 0..<6_000 where state.summarizingRecordingID != nil || state.recordings.first(where: { $0.id == id })?.summary == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        let updated = try XCTUnwrap(state.recordings.first(where: { $0.id == id }))
        XCTAssertEqual(updated.summary?.overview, "Aligned on shipping the unified release.")
        XCTAssertEqual(updated.summary?.decisions, ["Ship macOS and iOS together."])
        XCTAssertEqual(store.metadata(for: id)?.summary?.actionItems, ["Verify TestFlight build."])
    }
}

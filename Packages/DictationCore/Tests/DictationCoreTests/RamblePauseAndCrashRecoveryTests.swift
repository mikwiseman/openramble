import XCTest
@testable import DictationCore

final class RamblePauseAndCrashRecoveryTests: XCTestCase {
    // MARK: - RamblePauseState

    func testActiveSpeechDurationExcludesMultiplePausedSpans() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var state = RamblePauseState()
        state.start(at: t0)
        XCTAssertEqual(state.phase, .recording)
        XCTAssertTrue(state.isActive)
        XCTAssertFalse(state.isPaused)

        // Speak 10s, pause for 15s
        XCTAssertTrue(state.pause(at: t0.addingTimeInterval(10)))
        XCTAssertTrue(state.isPaused)
        XCTAssertEqual(state.activeSpeechDuration(asOf: t0.addingTimeInterval(20)), 10, accuracy: 0.001)
        XCTAssertEqual(state.totalPausedDuration(asOf: t0.addingTimeInterval(20)), 10, accuracy: 0.001)

        XCTAssertTrue(state.resume(at: t0.addingTimeInterval(25)))
        XCTAssertFalse(state.isPaused)

        // Speak another 12s, pause 8s, finish while paused
        XCTAssertTrue(state.pause(at: t0.addingTimeInterval(37)))
        let finalSpeech = state.finish(at: t0.addingTimeInterval(45))
        XCTAssertEqual(state.phase, .finished)
        XCTAssertFalse(state.isActive)
        XCTAssertEqual(finalSpeech, 22, accuracy: 0.001)
        XCTAssertEqual(state.totalPausedDuration(asOf: t0.addingTimeInterval(45)), 23, accuracy: 0.001)
    }

    func testSpacebarInterceptionOnlyInterceptsInHandsFreeWhenActive() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        var state = RamblePauseState()
        XCTAssertEqual(state.spacebarDecision(isHandsFreeMode: true), .passThrough)

        state.start(at: t0)
        XCTAssertEqual(state.spacebarDecision(isHandsFreeMode: false), .passThrough)
        XCTAssertEqual(state.spacebarDecision(isHandsFreeMode: true, interceptSpacebar: false), .passThrough)
        XCTAssertEqual(state.spacebarDecision(isHandsFreeMode: true), .pauseRecording)

        state.togglePause(at: t0.addingTimeInterval(5))
        XCTAssertEqual(state.phase, .paused)
        XCTAssertEqual(state.spacebarDecision(isHandsFreeMode: true), .resumeRecording)

        state.togglePause(at: t0.addingTimeInterval(8))
        XCTAssertEqual(state.phase, .recording)
    }

    func testEscCancelRetainsRecoverableDraftAndBoundsRetention() {
        let t0 = Date(timeIntervalSince1970: 3_000)
        var state = RamblePauseState(canceledDraftRetentionLimit: 2)

        let id1 = UUID()
        state.start(sessionID: id1, at: t0)
        let draft1 = state.cancel(
            at: t0.addingTimeInterval(14),
            audioURL: URL(fileURLWithPath: "/tmp/take-1.wav"),
            partialTranscript: "first draft words",
            targetBundleIdentifier: "com.apple.Notes"
        )
        XCTAssertNotNil(draft1)
        XCTAssertEqual(draft1?.id, id1)
        XCTAssertEqual(draft1?.activeSpeechDuration ?? 0, 14, accuracy: 0.001)
        XCTAssertEqual(state.lastCanceledDraft?.id, id1)

        let id2 = UUID()
        state.start(sessionID: id2, at: t0.addingTimeInterval(20))
        _ = state.cancel(at: t0.addingTimeInterval(30), partialTranscript: "second draft")

        let id3 = UUID()
        state.start(sessionID: id3, at: t0.addingTimeInterval(40))
        _ = state.cancel(at: t0.addingTimeInterval(50), partialTranscript: "third draft")

        XCTAssertEqual(state.canceledDrafts.map(\.id), [id3, id2])

        let restored = state.restoreCanceledDraft(id: id2)
        XCTAssertEqual(restored?.partialTranscript, "second draft")
        XCTAssertEqual(state.canceledDrafts.map(\.id), [id3])
    }

    // MARK: - CrashRecoveryDraftStore

    func testCrashRecoveryStorePersistsCheckpointsAndSurfacesInterruptedDraftsOnRelaunch() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "openramble-crash-draft-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CrashRecoveryDraftStore(indexURL: tempDir.appending(path: "drafts.json"))
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let crashedID = UUID()
        let finishedID = UUID()
        let canceledID = UUID()

        try store.saveCheckpoint(CrashRecoveryDraft(
            id: crashedID,
            startedAt: t0,
            lastCheckpointAt: t0.addingTimeInterval(60),
            activeSpeechDuration: 52,
            pauseSpans: [PauseSpan(start: t0.addingTimeInterval(20), end: t0.addingTimeInterval(28))],
            audioRelativePath: "pending/\(crashedID.uuidString).wav",
            partialTranscript: "Checkpoint before crash",
            status: .inProgress
        ))
        try store.saveCheckpoint(CrashRecoveryDraft(
            id: finishedID,
            startedAt: t0.addingTimeInterval(100),
            lastCheckpointAt: t0.addingTimeInterval(120),
            activeSpeechDuration: 20,
            partialTranscript: "Finished cleanly",
            status: .inProgress
        ))
        try store.saveCheckpoint(CrashRecoveryDraft(
            id: canceledID,
            startedAt: t0.addingTimeInterval(200),
            lastCheckpointAt: t0.addingTimeInterval(215),
            activeSpeechDuration: 15,
            partialTranscript: "Accidental escape",
            status: .inProgress
        ))

        try store.markCleanFinish(id: finishedID)
        try store.markCanceledRecoverable(id: canceledID, at: t0.addingTimeInterval(216))

        // Simulate fresh relaunch reading the index from disk.
        let relaunchedStore = CrashRecoveryDraftStore(indexURL: store.indexURL)
        let crashPending = relaunchedStore.pendingRecoveryDrafts()
        XCTAssertEqual(crashPending.map(\.id), [crashedID])
        XCTAssertEqual(crashPending.first?.partialTranscript, "Checkpoint before crash")

        let includingCanceled = relaunchedStore.pendingRecoveryDrafts(includeCanceled: true)
        XCTAssertEqual(Set(includingCanceled.map(\.id)), [crashedID, canceledID])

        // Ghost mode prevents writing new checkpoints.
        let ghostID = UUID()
        try relaunchedStore.saveCheckpoint(
            CrashRecoveryDraft(
                id: ghostID,
                startedAt: t0,
                lastCheckpointAt: t0,
                activeSpeechDuration: 10,
                partialTranscript: "Never saved"
            ),
            ghostMode: .active
        )
        XCTAssertFalse(relaunchedStore.loadAll().contains(where: { $0.id == ghostID }))
    }

    /// A draft with neither words nor sound has nothing to give back. Ones
    /// with either stay.
    func testDraftsWithNothingInThemAreCleared() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ramble-draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CrashRecoveryDraftStore(indexURL: folder.appending(path: "drafts.json"))
        let now = Date(timeIntervalSince1970: 1_000)
        func draft(_ text: String, audio: String? = nil) -> CrashRecoveryDraft {
            CrashRecoveryDraft(
                startedAt: now, lastCheckpointAt: now, activeSpeechDuration: 1,
                audioRelativePath: audio, partialTranscript: text
            )
        }
        XCTAssertTrue(draft(" \n").isEmpty)
        XCTAssertFalse(draft("words").isEmpty)
        XCTAssertFalse(draft("", audio: "take.m4a").isEmpty)

        for item in [draft(""), draft("words"), draft("", audio: "take.m4a")] { try store.saveCheckpoint(item) }
        try store.removeEmpty()
        XCTAssertEqual(Set(store.loadAll().map(\.partialTranscript)), ["words", ""])
        XCTAssertEqual(store.loadAll().count, 2)
    }
}

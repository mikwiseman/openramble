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

        state.pause(at: t0.addingTimeInterval(5))
        XCTAssertEqual(state.phase, .paused)
        XCTAssertEqual(state.spacebarDecision(isHandsFreeMode: true), .resumeRecording)

        state.resume(at: t0.addingTimeInterval(8))
        XCTAssertEqual(state.phase, .recording)
    }

    func testEscCancelGivesBackARecoverableDraft() {
        let t0 = Date(timeIntervalSince1970: 3_000)
        var state = RamblePauseState()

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
        XCTAssertEqual(draft1?.partialTranscript, "first draft words")
        XCTAssertNil(state.cancel(at: t0.addingTimeInterval(15)), "a cancelled take has nothing left to give")
    }

    // MARK: - CrashRecoveryDraftStore

    func testDeleteAllRemovesOnlyAbandonedDraftWritesEvenWithoutAnIndex() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let store = CrashRecoveryDraftStore(indexURL: folder.appending(path: "crash-recovery-drafts.json"))
        let prefix = ".\(store.indexURL.lastPathComponent).tmp."
        let id = UUID().uuidString
        let unrelated = [".another.json.tmp." + id, prefix + "personal", prefix + id + ".bak"]
        let marker = Data("interrupted checkpoint".utf8)
        for name in unrelated { try marker.write(to: folder.appending(path: name)) }
        for hasIndex in [false, true] {
            if hasIndex { try marker.write(to: store.indexURL) }
            for _ in 0..<2 { try marker.write(to: folder.appending(path: prefix + UUID().uuidString)) }
            try store.removeAll()
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).sorted(), unrelated.sorted())
        }
    }

    func testDeleteAllKeepsTheDraftOfTheTakeBeingSaid() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CrashRecoveryDraftStore(indexURL: folder.appending(path: "drafts.json"))
        func draft(_ words: String) -> CrashRecoveryDraft {
            .init(
                startedAt: Date(timeIntervalSince1970: 10), lastCheckpointAt: Date(timeIntervalSince1970: 20),
                activeSpeechDuration: 10, partialTranscript: words
            )
        }
        let old = draft("said before"), open = draft("being said")
        try store.saveCheckpoint(old)
        try store.saveCheckpoint(open)
        let sibling = folder.appending(path: ".drafts.json.tmp.\(UUID().uuidString)")
        try Data("said before".utf8).write(to: sibling)

        try store.removeAll(except: open.id)
        XCTAssertEqual(store.loadAll().map(\.partialTranscript), ["being said"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: sibling.path))
        XCTAssertFalse(try String(contentsOf: store.indexURL, encoding: .utf8).contains("said before"))

        // A take that has no draft yet leaves nothing of the others.
        try store.removeAll(except: UUID())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.indexURL.path))
    }

    func testLaunchSweepKeepsTheCommittedDraftAndSkipsLinksAndFolders() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let store = CrashRecoveryDraftStore(indexURL: folder.appending(path: "drafts.json"))
        try store.removeAbandonedWrites()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        func sibling() -> URL { folder.appending(path: ".drafts.json.tmp.\(UUID().uuidString)") }
        let file = sibling(), link = sibling(), directory = sibling()
        let committed = Data("kept checkpoint".utf8)
        try committed.write(to: store.indexURL)
        try Data("uncommitted words".utf8).write(to: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: store.indexURL)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try store.removeAbandonedWrites()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertEqual(try LocalFile.read(store.indexURL), committed)
        XCTAssertTrue(fm.fileExists(atPath: directory.path))
        XCTAssertNoThrow(try fm.destinationOfSymbolicLink(atPath: link.path))
    }

    func testAnUnreadableDraftFolderFailsBothSweeps() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("not a directory".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = CrashRecoveryDraftStore(indexURL: file.appending(path: "drafts.json"))
        XCTAssertThrowsError(try store.removeAbandonedWrites())
        XCTAssertThrowsError(try store.removeAll())
    }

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

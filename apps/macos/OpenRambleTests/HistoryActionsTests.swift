import DictationCore
import XCTest

/// What History does with one dictation: what it copies, what it points at, and
/// what it says when the disk refuses.
@MainActor
final class HistoryActionsTests: XCTestCase {
    private var harness: AppHarness!
    private var directory: URL!

    override func setUp() async throws {
        harness = try AppHarness()
        harness.intelligence.available = false
        directory = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        harness.tearDown()
    }

    private let words = "We ship on Friday, and Anna writes the notes."

    private func state(with texts: [String]) throws -> AppState {
        let state = harness.makeState()
        let store = DictationHistoryStore(directory: directory)
        for text in texts { _ = try store.record(text: text, audio: nil, limit: 0) }
        state.reloadHistoryForTests()
        return state
    }

    private func refuseWriting() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    }

    private func notice() async -> DictationNotice? {
        for _ in 0..<200 {
            if let notice = await harness.overlay.notices.last { return notice }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    /// The page shows the dictation shaped, so Copy hands over those words.
    func testCopyHandsOverTheWordsOnThePage() async throws {
        let state = try state(with: [words])
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertTrue(state.copyHistoryEntry(entry))
        XCTAssertEqual(harness.copied.last, words)

        await state.shapeHistoryEntryAsync(entry, recipe: .bullets)
        XCTAssertNotEqual(state.activeText(for: entry), words)
        XCTAssertTrue(state.copyHistoryEntry(entry))
        XCTAssertEqual(harness.copied.last, state.activeText(for: entry))
    }

    /// "Copied" is said only of what is on the clipboard.
    func testACopyThatFailedDoesNotSayCopied() async throws {
        let state = try state(with: [words])
        harness.copyFailure = CocoaError(.featureUnsupported)
        XCTAssertFalse(state.copyHistoryEntry(try XCTUnwrap(state.history.first)))
        let said = await notice()
        XCTAssertEqual(said?.message, L10n.tr("Couldn't copy the dictation."))
    }

    /// A shape and a translation were made from the words as they were. A word
    /// put right afterwards must not be missing from what the page shows.
    func testACorrectedWordTakesTheShapeAndTheTranslationWithIt() async throws {
        let state = try state(with: [words])
        let entry = try XCTUnwrap(state.history.first)
        await state.shapeHistoryEntryAsync(entry, recipe: .bullets)
        state.recordTranslatedText("Wir liefern am Freitag.", in: "de", for: entry.id)

        state.fixWordInHistory(entry: entry, WordCorrection(wordIndex: 5, spoken: "Anna", written: "Hanna", replaceAll: false, always: false))
        let fixed = try XCTUnwrap(state.history.first)
        XCTAssertEqual(fixed.text, "We ship on Friday, and Hanna writes the notes.")
        XCTAssertEqual(state.activeText(for: fixed), fixed.text)
        XCTAssertNil(state.translations[entry.id])

        await state.shapeHistoryEntryAsync(fixed, recipe: .bullets)
        XCTAssertTrue(state.activeText(for: fixed).contains("Hanna"), "shaped from the words as they are now")
        await state.shapeHistoryEntryAsync(fixed, recipe: nil)
        XCTAssertEqual(state.activeText(for: fixed), fixed.text)
    }

    /// Whoever takes the dots off ё, or writes "Вы" large, in Ramble's own
    /// window gets the next dictation written so.
    func testWordsPutRightByHandShowHowThePersonWrites() throws {
        let state = try state(with: ["Он ещё идёт к вам, а ваш отчёт готов."])
        func written(inAMeeting: Bool = false) -> String {
            state.makePipeline(for: nil, spokenCorrections: !inAMeeting).run("он еще идет к вам").output.text
                .trimmingCharacters(in: .whitespaces)
        }
        XCTAssertEqual(written(), "Он ещё идёт к вам")
        for (index, spoken, written) in [(1, "ещё", "еще"), (2, "идёт", "идет"), (4, "вам", "Вам"), (6, "ваш", "Ваш")] {
            state.fixWordInHistory(
                entry: try XCTUnwrap(state.history.first),
                WordCorrection(wordIndex: index, spoken: spoken, written: written, replaceAll: false, always: false)
            )
        }
        XCTAssertEqual(state.history.first?.text, "Он еще идет к Вам, а Ваш отчёт готов.")
        XCTAssertEqual(written(), "Он еще идет к Вам")
        // Other people talk to each other in a meeting.
        XCTAssertEqual(written(inAMeeting: true), "Он еще идет к вам")
    }

    /// The card names the language the words are in, whatever was chosen next.
    func testATranslationKnowsItsLanguage() throws {
        let state = try state(with: [words, "And one more."])
        state.recordTranslatedText("Wir liefern am Freitag.", in: "de", for: state.history[1].id)
        state.translateTargetLanguage = "es"
        XCTAssertEqual(state.translations[state.history[1].id]?.language, "de")
    }

    /// Nothing changes and nothing is said to have changed when the disk refuses.
    func testWhatCouldNotBeSavedIsSaid() async throws {
        let state = try state(with: [words])
        let entry = try XCTUnwrap(state.history.first)
        try refuseWriting()

        state.setHistoryEntryKept(true, for: entry)
        let kept = await notice()
        XCTAssertEqual(kept?.message, L10n.tr("Couldn’t save the change."))
        XCTAssertEqual(state.history, [entry])

        state.deleteHistoryEntry(entry)
        await wait(for: L10n.tr("Couldn’t delete the dictation."))
        XCTAssertEqual(state.history, [entry], "it is still in the list, as it is still on the disk")

        state.clearHistory()
        await wait(for: L10n.tr("Couldn’t delete the history."))
        XCTAssertEqual(state.history, [entry])
    }

    /// Each change writes the whole file and draws the whole list, so many
    /// dictations go as one.
    func testManyDictationsAreDeletedAsOneChange() throws {
        let state = try state(with: ["one", "two", "three", "four"])
        let left = state.history[1]
        let gone = Set(state.history.map(\.id)).subtracting([left.id])
        let watch = StateWatch { _ = state.history }

        // Recordings can be among what was chosen. They are not its business.
        state.deleteHistoryEntries(gone.union([UUID()]))

        XCTAssertEqual(watch.changes, 1)
        XCTAssertEqual(state.history, [left])
        XCTAssertEqual(DictationHistoryStore(directory: directory).load(), [left])

        state.deleteHistoryEntries([UUID()])
        XCTAssertEqual(watch.changes, 1, "nothing to delete, nothing to write")
    }

    /// ⌫ is easily pressed once too often, so Undo brings all of it back.
    func testUndoBringsBackEverythingThatWasJustDeleted() throws {
        let state = try state(with: ["one", "two", "three"])
        let all = state.history
        state.momentFlagsByItemID[all[0].id] = MomentFlagTimeline(flags: [MomentFlag(offsetSeconds: 2)])
        state.deleteHistoryEntry(all[0])
        state.deleteHistoryEntry(all[1])
        XCTAssertEqual(state.justDeleted?.title, "Deleted 2 items.")
        XCTAssertNil(state.momentFlagsByItemID[all[0].id])

        XCTAssertEqual(Set(state.putBackDeleted()), [all[0].id, all[1].id])
        XCTAssertEqual(state.history, all)
        XCTAssertEqual(state.momentFlagsByItemID[all[0].id]?.flags.count, 1)
        XCTAssertNil(state.justDeleted)
        XCTAssertEqual(state.putBackDeleted(), [])
    }

    /// Once the moment is over, and with Delete all, nothing comes back.
    func testUndoEnds() throws {
        let state = try state(with: ["one", "two"])
        state.deleteHistoryEntry(state.history[0])
        XCTAssertEqual(state.justDeleted?.title, "Deleted.")
        state.forgetDeleted()
        XCTAssertEqual(state.putBackDeleted(), [])

        state.deleteHistoryEntry(state.history[0])
        state.clearHistory()
        XCTAssertNil(state.justDeleted)
        XCTAssertEqual(state.history, [])
    }

    /// Telling the voices apart takes a while. A word that was put right
    /// meanwhile used to be lost when it ended.
    func testTheVoicesGoOntoTheWordsAsTheyAreNow() throws {
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let id = try recording(in: store)
        let said = [
            MeetingUtterance(channel: .microphone, start: 0, end: 2, text: "I talked to githab."),
            MeetingUtterance(channel: .microphone, start: 2, end: 4, text: "And what did they say?"),
        ]
        try store.write(MeetingTranscript(utterances: said, decodedFrames: [.microphone: 64_000]), for: id)
        let state = harness.makeState()
        state.loadTranscript(id)
        let heard = DiarizationResult(segments: [
            DiarizationSegment(start: 0, end: 2, speakerID: "Speaker 1"),
            DiarizationSegment(start: 2, end: 4, speakerID: "Speaker 2"),
        ], centroids: ["Speaker 1": [1, 0], "Speaker 2": [0, 1]])

        state.fixWordInRecording(recordingID: id, utteranceID: said[0].id, WordCorrection(
            wordIndex: 3, spoken: "githab", written: "GitHub", replaceAll: false, always: false
        ))
        try state.keepVoices(heard, of: id, in: [.microphone, .system])

        XCTAssertEqual(state.transcript(for: id).map(\.text), ["I talked to GitHub.", "And what did they say?"])
        XCTAssertEqual(state.transcript(for: id).map(\.speakerID), ["Speaker 1", "Speaker 2"])
        XCTAssertEqual(store.transcript(for: id)?.utterances, state.transcript(for: id))
        XCTAssertEqual(store.metadata(for: id)?.speakerEmbeddings, heard.centroids)
    }

    private func recording(in store: MeetingStore, at place: TimeInterval = 0) throws -> UUID {
        let recording = MeetingRecordingMetadata(
            startedAt: Date().addingTimeInterval(-place), duration: 5, title: "Plans",
            systemAudio: SystemAudioSummary(wasRequested: false), captureKind: .screen
        )
        try store.write(recording)
        return recording.id
    }

    /// One recording that will not go does not bring back those that went.
    func testRecordingsThatWentToTheTrashLeaveTheList() async throws {
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let first = try recording(in: store)
        let second = try recording(in: store, at: 60)
        let state = harness.makeState()
        state.reloadRecordings()
        XCTAssertEqual(Set(state.recordings.map(\.id)), [first, second])

        state.trashRecordings([first, second, UUID()])
        XCTAssertEqual(state.recordings, [])
        await wait(for: L10n.tr("Couldn't move the recording to the Trash."))
    }

    /// Saving over a file replaces it only with a whole one.
    func testAVideoThatCannotBeCopiedLeavesTheFileThatWasThere() async throws {
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let id = try recording(in: store)
        let video = store.directory(for: id).appending(path: MeetingStore.videoFileName)
        try Data("new".utf8).write(to: video)
        let state = harness.makeState()
        state.reloadRecordings()
        let destination = harness.root.appending(path: "Plans.mp4")
        try Data("old".utf8).write(to: destination)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: video.path)
        state.exportVideo(id, to: destination)
        await wait(for: L10n.tr("Couldn't save the video."))
        XCTAssertEqual(try Data(contentsOf: destination), Data("old".utf8))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: video.path)
        state.exportVideo(id, to: destination)
        for _ in 0..<200 where (try? Data(contentsOf: destination)) != Data("new".utf8) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(try Data(contentsOf: destination), Data("new".utf8))
    }

    private func wait(for message: String, line: UInt = #line) async {
        for _ in 0..<200 {
            if await harness.overlay.notices.last?.message == message { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("nobody said: \(message)", line: line)
    }
}

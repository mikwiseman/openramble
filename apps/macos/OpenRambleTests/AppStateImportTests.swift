import DictationAudio
import DictationCore
import LocalASR
import XCTest

/// Importing a file, as the app does it: the Library lists it, its words
/// arrive, and dictation's own model is never asked for anything.
@MainActor
final class AppStateImportTests: XCTestCase {
    private var harness: AppHarness!
    private var files: URL!

    override func setUp() async throws {
        harness = try AppHarness()
        files = FileManager.default.temporaryDirectory
            .appending(path: "import-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        harness.tearDown()
        try? FileManager.default.removeItem(at: files)
    }

    private func speech(_ name: String, seconds: Int = 5) throws -> URL {
        let url = files.appending(path: name)
        try SpeechLikeAudio.write(to: url, seconds: seconds)
        return url
    }

    private func mainEngineDirectory() throws -> URL {
        try ModelInstallLayout(manifest: try ModelManifest.bundled(), root: try AppPaths(root: harness.root).models())
            .engineDirectory
    }

    private func hebrewEngineDirectory() throws -> URL {
        try ModelInstallLayout(manifest: try ModelManifest.bundledHebrew(), root: try AppPaths(root: harness.root).models())
            .engineDirectory
    }

    private func wait(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        until done: () async -> Bool
    ) async throws {
        for _ in 0..<12_000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("never happened: \(what)", file: file, line: line)
    }

    func testAnImportedFileIsListedShownTranscribedAndArchived() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.importEngine.holdNextDecode()

        state.importFiles([try speech("Interview with Dana.m4a.wav")])
        try await wait("the first decode") { await self.harness.importEngine.isDecodeWaiting }

        // Its sound is in the Library before a word of it is.
        let recording = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(state.recordings.count, 1)
        XCTAssertEqual(recording.title, "Interview with Dana.m4a")
        XCTAssertEqual(state.lastFinishedRecordingID, recording.id, "what was just brought in is what the window shows")
        XCTAssertEqual(state.importActivity.transcribing, recording.id)
        XCTAssertEqual(state.transcript(for: recording.id), [])
        XCTAssertNotNil(state.recordingAudioURL(recording.id), "and it plays")
        XCTAssertTrue(state.areWordsComing(for: recording.id))

        await harness.importEngine.releaseDecode()
        try await wait("the transcript") {
            state.importActivity.isIdle && state.recordings.first?.transcriptionState == .complete
        }

        XCTAssertEqual(state.transcript(for: recording.id).map(\.text), ["Piece 1."])
        XCTAssertFalse(state.areWordsComing(for: recording.id))
        let prepared = await harness.importEngine.prepared
        XCTAssertEqual(prepared, [try mainEngineDirectory()])
        // Whoever speaks in a file, it is not "You": the text leaves the app
        // with its times and no names.
        let markdown = try XCTUnwrap(state.transcriptMarkdown(recording.id))
        XCTAssertTrue(markdown.contains("Imported file"), markdown)
        XCTAssertTrue(markdown.contains("**00:00:00**\nPiece 1."), markdown)
        XCTAssertFalse(markdown.contains("You"), markdown)
        // A finished recording keeps the compact copy of its sound, as one
        // the app recorded does.
        try await wait("the compact archive") {
            state.recordingAudioURL(recording.id)?.lastPathComponent == MeetingStore.compressedAudioFileName
        }
    }

    /// A transcript that did not finish has a way out, and only where the
    /// sound can be read the way it was recorded.
    func testATranscriptThatDidNotFinishCanBeAskedForAgain() async throws {
        try harness.installModelMarker()
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        var failed = try await RecordingImporter.store(file: try speech("Lecture.wav"), language: .automatic, in: store, now: Date())
        failed.transcriptionState = .failed
        try store.write(failed)
        let state = harness.makeState()
        await state.refreshModelState()
        let recording = try XCTUnwrap(state.recordings.first)
        XCTAssertTrue(state.canTranscribeAgain(recording))

        var call = recording
        call.systemAudio = SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true)
        call.importLanguage = nil
        XCTAssertFalse(state.canTranscribeAgain(call), "the other side would be lost")
        var whole = recording
        whole.transcriptionState = .complete
        XCTAssertFalse(state.canTranscribeAgain(whole))

        state.transcribeAgain(recording.id)
        try await wait("the transcript") {
            state.importActivity.isIdle && state.recordings.first?.transcriptionState == .complete
        }
        XCTAssertEqual(state.transcript(for: recording.id).map(\.text), ["Piece 1."])
    }

    /// The transcription writes all its words again when it ends. A word put
    /// right before that was gone, so it is not taken, and the person is told.
    func testAWordIsNotPutRightWhileItsRecordingIsTranscribed() async throws {
        try harness.installModelMarker()
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        var partial = try await RecordingImporter.store(file: try speech("Lecture.wav"), language: .automatic, in: store, now: Date())
        partial.transcriptionState = .partial
        try store.write(partial)
        let old = MeetingUtterance(channel: .microphone, start: 0, end: 2, text: "Use rambel here.")
        try store.write(MeetingTranscript(utterances: [old]), for: partial.id)
        let state = harness.makeState()
        await state.refreshModelState()
        state.loadTranscript(partial.id)
        await harness.importEngine.holdNextDecode()
        state.transcribeAgain(partial.id)
        try await wait("the decode") { await self.harness.importEngine.isDecodeWaiting }
        XCTAssertEqual(state.transcript(for: partial.id), [old], "the old words stay until the new ones are there")

        let correction = WordCorrection(wordIndex: 1, spoken: "rambel", written: "Ramble", replaceAll: false, always: true)
        state.fixWordInRecording(recordingID: partial.id, utteranceID: old.id, correction)
        XCTAssertEqual(state.transcript(for: partial.id), [old])
        XCTAssertTrue(state.replacements.isEmpty)
        XCTAssertEqual(state.lastNotice?.message, L10n.tr("Couldn’t save the change."))

        await harness.importEngine.releaseDecode()
        try await wait("the transcript") { state.importActivity.isIdle }
        let new = try XCTUnwrap(state.transcript(for: partial.id).first)
        state.fixWordInRecording(recordingID: partial.id, utteranceID: new.id, WordCorrection(
            wordIndex: 0, spoken: "Piece", written: "Part", replaceAll: false, always: false
        ))
        XCTAssertEqual(state.transcript(for: partial.id).map(\.text), ["Part 1."])
    }

    /// Of several files, the window shows the first: its words are the
    /// ones arriving. The last one brought in is only waiting.
    func testOfSeveralFilesTheFirstIsTheOneShown() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.importEngine.holdNextDecode()

        state.importFiles([try speech("First.wav"), try speech("Second.wav"), try speech("Third.wav")])
        try await wait("three files in the Library") { state.recordings.count == 3 }
        try await wait("the first decode") { await self.harness.importEngine.isDecodeWaiting }

        let first = try XCTUnwrap(state.recordings.first { $0.title == "First" })
        XCTAssertEqual(state.lastFinishedRecordingID, first.id)
        XCTAssertEqual(state.importActivity.transcribing, first.id)
        XCTAssertEqual(state.importActivity.waiting.count, 2)

        await harness.importEngine.releaseDecode()
        try await wait("all three transcripts") {
            state.importActivity.isIdle && state.recordings.allSatisfy { $0.transcriptionState == .complete }
        }
    }

    func testOnlyAMacWithHebrewIsAskedTheLanguage() async throws {
        try harness.installModelMarker()
        let plain = harness.makeState()
        await plain.refreshModelState()
        XCTAssertFalse(plain.importAsksForLanguage, "the main model tells its languages apart itself")

        try harness.installHebrewModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertTrue(state.importAsksForLanguage)
        XCTAssertEqual(state.suggestedImportLanguage, .automatic, "the keyboard is not Hebrew")
    }

    func testTheKeyboardSuggestsTheAnswer() async throws {
        try harness.installModelMarker()
        try harness.installHebrewModelMarker()
        harness.keyboardLanguages = KeyboardLanguages(current: "he", enabled: ["en", "he"])
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertEqual(state.suggestedImportLanguage, .hebrew)
    }

    /// The reason the importer has an engine of its own: a Hebrew file on a
    /// Mac whose keyboard is English. Nothing about dictation changes.
    func testAHebrewFileIsReadInHebrewWhateverTheKeyboardIs() async throws {
        try harness.installModelMarker()
        try harness.installHebrewModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        let modelBefore = state.modelState

        state.importFiles([try speech("שיעור.wav")], language: .hebrew)
        try await wait("the transcript") {
            state.importActivity.isIdle && state.recordings.first?.transcriptionState == .complete
        }

        let prepared = await harness.importEngine.prepared
        XCTAssertEqual(prepared, [try hebrewEngineDirectory()])
        XCTAssertEqual(state.recordings.first?.importLanguage, .hebrew)
        XCTAssertEqual(state.modelState, modelBefore, "dictation's model is as it was")
    }

    func testAFileBroughtInBeforeTheModelWaitsForIt() async throws {
        let state = harness.makeState()
        await state.refreshModelState()

        state.importFiles([try speech("Early.wav")])
        try await wait("the file in the Library") { state.recordings.count == 1 }
        try await wait("the wait for a model") { state.importActivity.needsModel }
        let id = try XCTUnwrap(state.recordings.first?.id)
        XCTAssertEqual(state.importActivity.waiting, [id])
        XCTAssertEqual(
            RecordingsPlaceholder.importLine(for: id, activity: state.importActivity, isDictating: false),
            "Waiting for the speech model."
        )

        try harness.installModelMarker()
        await state.refreshModelState()
        try await wait("the transcript") {
            state.importActivity.isIdle && state.recordings.first?.transcriptionState == .complete
        }
    }

    func testAFileThatCannotBeReadIsSaidAndItsNameStaysOutOfTheJournal() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        let file = files.appending(path: "Private Client Call.m4a")
        try Data("not audio".utf8).write(to: file)

        state.importFiles([file])
        try await wait("the notice") { state.lastNotice?.kind == .failure }

        XCTAssertEqual(state.lastNotice?.reason, .recordingImport)
        XCTAssertEqual(
            state.lastNotice?.message,
            "Couldn’t read “Private Client Call”. Ramble reads audio and video such as M4A, MP3, WAV, MP4 and MOV."
        )
        XCTAssertEqual(state.recordings, [])
        let journal = String(decoding: state.diagnostics.snapshot().data, as: UTF8.self)
        XCTAssertTrue(journal.contains("recordingImport"))
        XCTAssertFalse(journal.contains("Private"), "a file's name is the person's own")
        XCTAssertFalse(journal.contains("Client"))
    }

    func testMovingAnImportToTheTrashStopsIt() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.importEngine.holdNextDecode()
        state.importFiles([try speech("Mistake.wav", seconds: 100)])
        try await wait("the first decode") { await self.harness.importEngine.isDecodeWaiting }
        let id = try XCTUnwrap(state.recordings.first?.id)

        state.trashRecordings([id])
        await harness.importEngine.releaseDecode()
        try await wait("the importer to rest") { state.importActivity.isIdle }

        XCTAssertEqual(state.recordings, [])
        let decodes = await harness.importEngine.decodes
        XCTAssertEqual(decodes, 1, "nothing more of it was transcribed")
    }

    func testAnImportAQuitInterruptedIsFinishedAtTheNextLaunch() async throws {
        try harness.installModelMarker()
        let first = harness.makeState()
        await first.refreshModelState()
        await harness.importEngine.holdNextDecode()
        first.importFiles([try speech("Lecture.wav")])
        try await wait("the first decode") { await self.harness.importEngine.isDecodeWaiting }
        let id = try XCTUnwrap(first.recordings.first?.id)

        // The quit: the engines are released, and the decode under way ends
        // with nobody to hear it.
        first.releaseEngineBeforeTermination(timeout: .milliseconds(300))
        await harness.importEngine.releaseDecode()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(first.recordings.first?.transcriptionState, .live)

        let second = harness.makeState()
        await second.refreshModelState()
        try await wait("the transcript") {
            second.importActivity.isIdle && second.recordings.first?.transcriptionState == .complete
        }
        XCTAssertEqual(second.recordings.map(\.id), [id], "the same recording, not a second copy")
        XCTAssertFalse(second.transcript(for: id).isEmpty)
    }

    /// A quit can come before the last words of a recording are written, or
    /// before the model is there at all. Such a recording said "Still
    /// transcribing" for ever, without a button.
    func testARecordingAQuitInterruptedIsFinishedAtTheNextLaunch() async throws {
        try harness.installModelMarker()
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        func recorded(
            _ name: String, at second: TimeInterval, state: MeetingTranscriptionState, isCall: Bool = false
        ) async throws -> UUID {
            var recording = try await RecordingImporter.store(
                file: try speech(name), language: .automatic, in: store,
                now: Date(timeIntervalSince1970: 1_796_000_000 + second)
            )
            recording.importLanguage = nil
            recording.transcriptionState = state
            recording.systemAudio = SystemAudioSummary(
                wasRequested: isCall, everDeliveredBuffers: isCall, everDeliveredAudio: isCall
            )
            try store.write(recording)
            return recording.id
        }
        let early = try await recorded("Early.wav", at: 0, state: .waitingForModel)
        let note = try await recorded("Note.wav", at: 60, state: .live)
        let call = try await recorded("Call.wav", at: 120, state: .live, isCall: true)
        let firstWords = MeetingUtterance(channel: .microphone, start: 0, end: 2, text: "The first words.")
        try store.write(MeetingTranscript(utterances: [firstWords]), for: note)

        let state = harness.makeState()
        XCTAssertTrue(state.areWordsComing(for: early))
        XCTAssertTrue(state.areWordsComing(for: note))
        XCTAssertEqual(store.metadata(for: note)?.transcriptionState, .live, "another quit before its turn costs nothing")
        XCTAssertFalse(state.areWordsComing(for: call), "the other side would be lost")
        XCTAssertEqual(state.recordings.first { $0.id == call }?.transcriptionState, .partial)

        await state.refreshModelState()
        try await wait("both transcripts") {
            state.importActivity.isIdle && state.recordings.filter { $0.transcriptionState == .complete }.count == 2
        }
        XCTAssertEqual(state.transcript(for: note).map(\.text), ["Piece 1."])
        XCTAssertEqual(state.transcript(for: early).map(\.text), ["Piece 2."])
        XCTAssertEqual(store.metadata(for: call)?.transcriptionState, .partial)
    }

    func testOpenedFilesFromFinderAreQueuedAndDrainedOnce() throws {
        let state = harness.makeState()
        let first = try speech("VoiceMemo.wav")
        let second = try speech("Call.wav")
        let web = try XCTUnwrap(URL(string: "https://example.com/audio.m4a"))

        state.receiveOpenedFiles([first, web, first, second])
        XCTAssertEqual(state.pendingOpenedFiles, [first, second])

        let taken = state.takePendingOpenedFiles()
        XCTAssertEqual(taken, [first, second])
        XCTAssertEqual(state.pendingOpenedFiles, [])
    }
}

import DictationCore
import XCTest

/// A take the model found no words in is kept in History, not lost; a take
/// that heard only silence says which microphone it came from.
@MainActor
final class AppStateEmptyTakeTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        try harness.installModelMarker()
        harness.transcription.text = ""
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("timed out waiting", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func dictate(_ state: AppState) async throws {
        await state.refreshModelState()
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle && state.lastNotice != nil }
    }

    private func nothing(_ whereItIs: String) -> String { L10n.tr("Nothing recognized.") + whereItIs }

    private func noSound(from microphone: String?) -> String {
        microphone.map { L10n.tr("No sound from %@.", $0) } ?? L10n.tr("The microphone recorded nothing.")
    }

    /// Room noise, well under the speech floor.
    private let quiet = [Float](repeating: 0.001, count: 16_000)

    func testAnEmptyTakeWithSoundIsKeptInHistoryWithNoText() async throws {
        await harness.capture.setBufferedSamples(quiet + [0.1] + quiet)
        let state = harness.makeState()

        try await dictate(state)

        let entry = try XCTUnwrap(state.history.first, "the take is in History")
        XCTAssertEqual(entry.text, "")
        XCTAssertNotNil(state.historyAudioURL(for: entry), "with its audio, to play and recognize again")
        XCTAssertEqual(state.lastNotice?.kind, .info)
        XCTAssertEqual(state.lastNotice?.topic, .nothingRecognized)
        XCTAssertEqual(state.lastNotice?.message, nothing(L10n.tr(" The recording is in Ramble.")))
        let journal = String(decoding: state.diagnostics.snapshot().data, as: UTF8.self)
        XCTAssertTrue(journal.contains("dictationUnrecognized"), "the kept take is counted, numbers only")
    }

    /// A damaged model hears nothing and reports no error. The files of a test
    /// have the right size and time and no right byte.
    func testADictationWithoutWordsFindsADamagedModel() async throws {
        await harness.capture.setBufferedSamples(quiet + [0.1] + quiet)
        let state = harness.makeState()
        state.doubtsItsModel = true
        await state.refreshModelState()
        XCTAssertTrue(state.modelState.isReady, "the size and the time tell nothing")

        try await dictate(state)

        XCTAssertNotNil(state.history.first, "the take is kept all the same")
        try await waitUntil { state.modelState.requiresRepair }
        XCTAssertGreaterThan(state.remainingDownloadMegabytes, 0, "the button says what it downloads")
    }

    /// "Never" keeps no words, but here there are none: the sound is all the
    /// person has. It can be heard and tried again until Ramble quits, and is
    /// not lying about for the next start.
    func testWithHistoryOffAWordlessTakeStaysUntilQuit() async throws {
        await harness.capture.setBufferedSamples(quiet + [0.1] + quiet)
        let state = harness.makeState()
        state.historyRetention = .never

        try await dictate(state)

        XCTAssertEqual(
            state.lastNotice?.message, nothing(L10n.tr(" The recording stays only until you quit Ramble."))
        )
        let held = try XCTUnwrap(state.history.first)
        XCTAssertEqual(state.history.map(\.text), [""])
        XCTAssertNil(held.voiceLockDeviceKey)
        let sound = try XCTUnwrap(state.historyAudioURL(for: held))
        let take = try AppPaths(root: harness.root).takes().appending(path: "test-take.wav")
        try await waitUntil { !FileManager.default.fileExists(atPath: take.path) }

        state.forgetWhatStaysUntilQuit()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sound.path))
        XCTAssertTrue(harness.makeState().history.isEmpty)
    }

    /// The journal counts a wordless take only once History holds it, so the
    /// count can be checked against the rows rather than proving itself. The
    /// take History could not store stays in Takes, where automatic recovery
    /// looks.
    func testAWordlessTakeHistoryCouldNotStoreIsNotCounted() async throws {
        await harness.capture.setBufferedSamples(quiet + [0.1] + quiet)
        let history = try AppPaths(root: harness.root).support()
            .appending(path: "History", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: history.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: history.path) }
        let state = harness.makeState()

        try await dictate(state)

        XCTAssertTrue(state.history.isEmpty)
        XCTAssertEqual(
            state.lastNotice?.message,
            nothing(L10n.tr(" Your recording is saved. You’ll find it in Ramble the next time you open it.")),
            "never points at a row that is not there"
        )
        let journal = String(decoding: state.diagnostics.snapshot().data, as: UTF8.self)
        XCTAssertFalse(journal.contains("dictationUnrecognized"), "counted a row that does not exist")
        // The disposer deletes in order: once a file handed to it now is
        // gone, anything the take handed it earlier is gone too.
        let marker = harness.root.appending(path: "disposer-marker.wav")
        try Data([0]).write(to: marker)
        RecordingFileDisposer.shared.submit(marker)
        try await waitUntil { !FileManager.default.fileExists(atPath: marker.path) }
        let take = try AppPaths(root: harness.root).takes().appending(path: "test-take.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.path), "the take History could not store was deleted")
    }

    /// The voice is known and the small model that compares voices is not
    /// here. The take is held back as the lock promises, the person hears of it,
    /// and its sound is not lost, whether History is on or off.
    func testALockWithoutItsModelHoldsTheTakeAndSaysSo() async throws {
        for retention in [HistoryRetention.forever, .never] {
            harness.tearDown()
            harness = try AppHarness()
            try harness.installModelMarker()
            harness.transcription.text = "Can I get a latte?"
            await harness.capture.setBufferedSamples(quiet + [0.1] + quiet)
            let state = harness.makeState()
            state.historyRetention = retention
            state.voiceLockProfiles = ["mic": VoiceLockProfile(
                embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
                enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
            )]
            state.voiceLockEnabled = true

            try await dictate(state)

            let inserted = await harness.inserter.insertedTexts
            XCTAssertEqual(inserted, [])
            let said = try XCTUnwrap(state.lastNotice)
            XCTAssertEqual(said.topic, .voiceNotChecked, "nobody can say whose voice it was")
            XCTAssertEqual(said.kind, .warning, "Home shows it until it is put right")
            XCTAssertTrue(said.hasButton, "it opens the page that puts it right")
            XCTAssertEqual(state.history.map(\.text), retention == .never ? [] : [""])
            if retention == .never {
                let take = try AppPaths(root: harness.root).takes().appending(path: "test-take.wav")
                XCTAssertTrue(FileManager.default.fileExists(atPath: take.path))
            }
        }
    }

    /// Switched on where the model is missing, the page that brings it opens
    /// first, however well the voice is known.
    func testSwitchingTheLockOnWithoutItsModelOpensThePageFirst() {
        let state = harness.makeState()
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        XCTAssertTrue(state.writeOnlyMe(true))
        XCTAssertFalse(state.voiceLockEnabled)
        XCTAssertFalse(state.writeOnlyMe(false))
    }

    /// The menu's recent dictations are there to be copied, and a take with
    /// no words has nothing to copy: offered there, it would put an empty
    /// string over whatever the person had on the clipboard.
    func testAWordlessTakeIsNotOfferedAmongRecentDictations() async throws {
        await harness.capture.setBufferedSamples(quiet + [0.1] + quiet)
        let state = harness.makeState()

        try await dictate(state)

        XCTAssertEqual(state.history.map(\.text), [""])
        XCTAssertEqual(state.recentDictations.map(\.text), [])
    }

    /// The name is the microphone the take recorded from: the one chosen,
    /// or the system default.
    func testSilenceNamesTheMicrophoneTheCaptureRecordsFrom() async throws {
        await harness.capture.setBufferedSamples(quiet)
        let devices = AudioInputDevices.available()
        let chosen = devices.dropFirst().first ?? devices.first
        if let chosen { harness.defaults.set(chosen.uid, forKey: "inputDeviceUID") }
        let state = harness.makeState()

        try await dictate(state)

        XCTAssertTrue(state.history.isEmpty, "silence is not kept")
        let name = chosen?.name ?? AudioInputDevices.recordingName(of: nil)
        XCTAssertEqual(state.lastNotice?.topic, .noSound)
        XCTAssertEqual(state.lastNotice?.message, noSound(from: name))
        XCTAssertEqual(state.lastNotice?.kind, .warning)
        let journal = String(decoding: state.diagnostics.snapshot().data, as: UTF8.self)
        XCTAssertTrue(journal.contains("dictationWarning"), "silence is counted as the warning it is")
        XCTAssertFalse(journal.contains("dictationUnrecognized"))
    }

    /// A microphone besides the system default, so a name can tell them apart.
    private func anotherMicrophone() throws -> AudioInputDevice {
        let fallback = AudioInputDevices.recordingName(of: nil)
        guard let other = AudioInputDevices.available().first(where: { $0.name != fallback }) else {
            throw XCTSkip("needs a microphone besides the default")
        }
        return other
    }

    /// Chosen after launch, it is the microphone the take heard through, and
    /// the one a silent take names.
    func testSilenceNamesAMicrophoneChosenAfterLaunch() async throws {
        let chosen = try anotherMicrophone()
        await harness.capture.setBufferedSamples(quiet)
        let state = harness.makeState()
        state.inputDeviceUID = chosen.uid

        try await dictate(state)

        XCTAssertEqual(state.lastNotice?.message, noSound(from: chosen.name))
    }

    /// Chosen and then pulled out, it is no longer what the take heard
    /// through: the default is, and the default is named.
    func testSilenceNamesTheDefaultOnceTheChosenMicrophoneIsPulledOut() async throws {
        let chosen = try anotherMicrophone()
        let id = try XCTUnwrap(AudioInputDevices.deviceID(forUID: chosen.uid))
        let microphones = FakeMicrophones()
        microphones.plug(chosen.uid, as: id)
        harness.inputDevices = { microphones.device($0) }
        harness.defaults.set(chosen.uid, forKey: "inputDeviceUID")
        await harness.capture.setBufferedSamples(quiet)
        let state = harness.makeState()
        microphones.unplug(chosen.uid)

        try await dictate(state)

        let fallback = try XCTUnwrap(AudioInputDevices.recordingName(of: nil))
        XCTAssertEqual(state.lastNotice?.message, noSound(from: fallback))
    }

    private func seedWordlessTake(text: String = "", voiceLockDeviceKey: String? = nil) throws -> AppState {
        let audio = harness.root.appending(path: "seed.wav")
        try Data("RIFF-test-audio".utf8).write(to: audio)
        let history = try AppPaths(root: harness.root).support()
            .appending(path: "History", directoryHint: .isDirectory)
        _ = try DictationHistoryStore(directory: history).record(
            text: text, audio: audio, limit: 5, voiceLockDeviceKey: voiceLockDeviceKey
        )
        return harness.makeState()
    }

    func testUndoDoesNotApplyAnEarlierRecognitionRetry() async throws {
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "changed", audioDuration: 1, processingDuration: 0))
        harness.recognizer = recognizer
        let state = try seedWordlessTake(text: "Original")
        try await waitUntil { state.isEngineReady }
        let entry = try XCTUnwrap(state.history.first)
        state.retranscribeHistoryEntry(entry)
        state.deleteHistoryEntry(entry)
        XCTAssertEqual(state.putBackDeleted(), [entry.id])
        try await waitUntil { !state.isRetranscribing }
        XCTAssertEqual(state.history, [entry])
        state.retranscribeHistoryEntry(entry)
        try await waitUntil { !state.isRetranscribing }
        XCTAssertEqual(state.history.first?.text, "Changed")
    }

    func testRecognizingAWordlessTakeAgainToNothingSaysSoAndKeepsIt() async throws {
        harness.recognizer = ReadinessControlledRecognizer()
        let state = try seedWordlessTake()
        try await waitUntil { state.isEngineReady }
        let entry = try XCTUnwrap(state.history.first)

        state.retranscribeHistoryEntry(entry)
        try await waitUntil { state.lastNotice != nil && !state.isRetranscribing }

        XCTAssertEqual(state.lastNotice?.message, "Still nothing recognized.")
        XCTAssertEqual(state.history, [entry])
    }

    func testRecognizingAWordlessTakeAgainToWordsFillsTheRow() async throws {
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "hello there", audioDuration: 1, processingDuration: 0))
        harness.recognizer = recognizer
        let state = try seedWordlessTake()
        try await waitUntil { state.isEngineReady }
        let entry = try XCTUnwrap(state.history.first)

        state.retranscribeHistoryEntry(entry)
        try await waitUntil { state.history.first?.text.isEmpty == false && !state.isRetranscribing }

        let filled = try XCTUnwrap(state.history.first)
        XCTAssertEqual(filled.id, entry.id)
        XCTAssertEqual(filled.text, "Hello there")
        XCTAssertNotNil(state.historyAudioURL(for: filled), "the audio stays for another try")
    }

    /// A word put right while the take was recognized again was written over by
    /// the words of that run, and nobody said so.
    func testRecognizingAgainKeepsACorrectionMadeMeanwhile() async throws {
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "call jon today", audioDuration: 1, processingDuration: 0))
        harness.recognizer = recognizer
        let state = try seedWordlessTake(text: "Call Jon today.")
        try await waitUntil { state.isEngineReady }
        let entry = try XCTUnwrap(state.history.first)

        state.retranscribeHistoryEntry(entry)
        state.fixWordInHistory(
            entry: entry, WordCorrection(wordIndex: 1, spoken: "Jon", written: "John", replaceAll: false, always: false)
        )
        try await waitUntil { state.lastNotice != nil && !state.isRetranscribing }

        XCTAssertEqual(state.history.first?.text, "Call John today.")
        XCTAssertEqual(state.lastNotice?.message, "Your correction was kept.")
    }

    /// Voice Lock kept part of this take. Its recording holds the rest too,
    /// and with no way to check the voice the text stays as it was.
    func testRecognizingATakeTheLockCutAgainKeepsItsWordsOnly() async throws {
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(
            ASRResult(text: "ship it oat latte today", audioDuration: 1, processingDuration: 0)
        )
        harness.recognizer = recognizer
        let state = try seedWordlessTake(text: "Ship it today.", voiceLockDeviceKey: "mic")
        try await waitUntil { state.isEngineReady }
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.voiceLockDeviceKey, "mic", "kept on disk")

        state.retranscribeHistoryEntry(entry)
        try await waitUntil { state.lastNotice != nil && !state.isRetranscribing }

        XCTAssertEqual(state.lastNotice?.message, "Nothing new was recognized, so the text was kept.")
        XCTAssertEqual(state.history, [entry])
    }

    /// Where Voice Lock left a take empty, it stays in History and one action
    /// writes its words down without the Lock while default retranscription
    /// still holds it to the Lock.
    func testOneActionWritesALockedWordlessTakeDownWithoutTheLock() async throws {
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(
            ASRResult(text: "send the draft tonight", audioDuration: 1, processingDuration: 0)
        )
        harness.recognizer = recognizer
        let state = try seedWordlessTake(text: "", voiceLockDeviceKey: "mic")
        try await waitUntil { state.isEngineReady }
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.text, "")
        XCTAssertEqual(entry.voiceLockDeviceKey, "mic")

        // Default retranscription still enforces the Lock and keeps it empty.
        state.retranscribeHistoryEntry(entry)
        try await waitUntil { state.lastNotice != nil && !state.isRetranscribing }
        XCTAssertEqual(state.history, [entry])

        // One explicit unlock action writes it down without the Lock and clears the lock key.
        XCTAssertTrue(DictationPage.retranscribesWithoutLock(entry))
        state.retranscribeHistoryEntry(entry, withoutVoiceLock: DictationPage.retranscribesWithoutLock(entry))
        try await waitUntil { state.history.first?.text.isEmpty == false && !state.isRetranscribing }

        let unlocked = try XCTUnwrap(state.history.first)
        XCTAssertEqual(unlocked.id, entry.id)
        XCTAssertEqual(unlocked.text, "Send the draft tonight")
        XCTAssertNil(unlocked.voiceLockDeviceKey, "unlocking clears the lock marker on disk")
        XCTAssertNotNil(state.historyAudioURL(for: unlocked), "audio stays available")
    }

    /// A sound brought back from a damaged list does not say whether the lock
    /// had left it out, so with the lock on its words are not shown unasked.
    func testASoundFromADamagedListIsNotReadPastTheLock() async throws {
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setFileResult(ASRResult(text: "somebody else", audioDuration: 1, processingDuration: 0))
        harness.recognizer = recognizer
        let state = try seedWordlessTake()
        try await waitUntil { state.isEngineReady }
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertNil(entry.voiceLockDeviceKey)

        state.retranscribeHistoryEntry(entry)
        try await waitUntil { state.lastNotice != nil && !state.isRetranscribing }

        XCTAssertEqual(state.history, [entry])
    }

    /// The list is empty, and yet words of the person's are on the disk.
    func testDeleteAllReachesADamagedListSetAside() throws {
        let history = try AppPaths(root: harness.root).support()
            .appending(path: "History", directoryHint: .isDirectory)
        let state = harness.makeState()
        XCTAssertFalse(state.canClearHistory)

        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        let aside = history.appending(path: "history-unreadable-1.json")
        try Data("words".utf8).write(to: aside)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(state.canClearHistory)

        state.clearHistory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside.path))
        XCTAssertFalse(state.canClearHistory)
    }
}

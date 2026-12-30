import DictationAudio
import DictationCore
import LocalASR
import XCTest

/// History keeps the text when audio really cannot be saved, reports the audio
/// failure separately from saving text, and tells the person once, quietly.
@MainActor
final class HistoryAudioSafetyMacTests: XCTestCase {
    private var directory: URL!
    private var store: DictationHistoryStore!

    override func setUp() async throws {
        directory = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appending(path: "history-audio-safety-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = DictationHistoryStore(directory: directory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRecordReportsAudioCopyFailureSeparatelyWhileKeepingText() throws {
        let missing = directory.appending(path: "missing-take.wav", directoryHint: .notDirectory)
        var audioFailed = false

        let entries = try store.record(
            text: "Ship it Friday.", audio: missing, limit: 0,
            onAudioFailure: { audioFailed = true }
        )

        XCTAssertTrue(audioFailed, "missing audio must be reported separately from text persistence")
        XCTAssertEqual(entries.map(\.text), ["Ship it Friday."])
        XCTAssertNil(entries.first?.audioFileName)
        XCTAssertEqual(store.load().map(\.text), ["Ship it Friday."])
    }

    func testRecordReportsNoAudioFailureWhenWholeAudioIsCopied() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appending(path: "whole-take.wav", directoryHint: .notDirectory)
        try writeAbandonedTestWAV(to: source, sampleBytes: 32_000, isClosed: true)
        var audioFailed = false

        let entries = try store.record(
            text: "Ship it Friday.", audio: source, limit: 0,
            onAudioFailure: { audioFailed = true }
        )

        XCTAssertFalse(audioFailed)
        XCTAssertEqual(entries.map(\.text), ["Ship it Friday."])
        XCTAssertNotNil(entries.first?.audioFileName)
        let storedURL = try XCTUnwrap(entries.first.flatMap(store.audioURL(for:)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedURL.path))
    }

    func testAppStateRebuildsMemoryOnlyRecordingIntoHistoryWithPlayableAudio() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = try await makeReadyState(harness: harness, samplesText: "Ping test", capture: MemoryOnlyMacCapture(
            directory: try AppPaths(root: harness.root).takes(),
            samples: [Float](repeating: 0.1, count: 32_000)
        ))

        try await dictate(harness: harness, state: state, expectsNotice: false)

        XCTAssertEqual(state.history.map(\.text), ["Ping test"])
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertNotNil(entry.audioFileName, "rebuilt WAV must be copied into History")
        let storedAudio = try XCTUnwrap(state.historyAudioURL(for: entry))
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedAudio.path))
        XCTAssertNil(state.lastNotice, "no error notice when rebuild succeeded")
        let shown = await harness.overlay.notices
        XCTAssertTrue(shown.isEmpty)
    }

    func testAppStateKeepsTextAndNotifiesOnceQuietlyWhenAudioCannotBeSaved() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = try await makeReadyState(harness: harness, samplesText: "Ping test", capture: UnwritableMacCapture(
            url: try AppPaths(root: harness.root).takes().appending(path: "unwritable.wav"),
            samples: [Float](repeating: 0.1, count: 32_000)
        ))

        try await dictate(harness: harness, state: state, expectsNotice: true)

        XCTAssertEqual(state.history.map(\.text), ["Ping test"], "text must still be kept in History")
        XCTAssertNil(state.history.first?.audioFileName, "unavailable audio must not leave a broken audio reference")
        let notice = try XCTUnwrap(state.lastNotice)
        XCTAssertEqual(notice.kind, .warning)
        XCTAssertEqual(notice.message, "Couldn't save the audio.")
        XCTAssertFalse(notice.wordsDidNotLand)
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(shown, ["Couldn't save the audio."], "tell the person once")
    }

    func testAppStateMergesAudioSaveFailureWithFailedPasteAndKeepsWaitingWordsMarkedSaved() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        await harness.inserter.setError(.accessibilityPermissionDenied)
        let state = try await makeReadyState(harness: harness, samplesText: "Ping test", capture: UnwritableMacCapture(
            url: try AppPaths(root: harness.root).takes().appending(path: "unwritable.wav"),
            samples: [Float](repeating: 0.1, count: 32_000)
        ))

        try await dictate(harness: harness, state: state, expectsNotice: true)

        let expected = "The words couldn't be pasted. They are waiting. Couldn't save the audio."
        XCTAssertEqual(state.history.map(\.text), ["Ping test"])
        XCTAssertEqual(state.lastNotice?.message, expected)
        XCTAssertEqual(state.waitingWords?.isKeptNowhereElse, false, "text is kept in History")
        let shown = await harness.overlay.notices.map(\.message)
        XCTAssertEqual(shown, [expected], "one notice per take")
    }

    /// Half of the take's own file is on the disk and the whole copy from memory comes too late. Whether the
    /// words went in or wait, History has them without a sound and never a name of a file that isn't there.
    func testAppStateNeverPointsAtHalfAFileWhenTheWholeSoundComesTooLate() async throws {
        for pastes in [true, false] {
            let harness = try AppHarness()
            defer { harness.tearDown() }
            if !pastes { await harness.inserter.setError(.accessibilityPermissionDenied) }
            let paths = AppPaths(root: harness.root), takes = try paths.takes()
            let capture = LateCopyMacCapture(directory: takes, samples: [Float](repeating: 0.1, count: 32_000))
            let state = try await makeReadyState(harness: harness, samplesText: "Ping test", capture: capture)

            try await dictate(harness: harness, state: state, expectsNotice: true)
            XCTAssertEqual(state.history.map(\.text), ["Ping test"])
            await capture.letTheCopyThrough()
            try await Task.sleep(for: .milliseconds(200))
            try await drainDisposer(in: takes)

            XCTAssertEqual(state.history.map(\.text), ["Ping test"])
            XCTAssertNil(state.history.first?.audioFileName)
            XCTAssertEqual(state.waitingWords?.words, pastes ? nil : "Ping test")
            let left = try FileManager.default.contentsOfDirectory(atPath: takes.path).filter { $0.hasSuffix(".wav") }
            XCTAssertEqual(left, [], "the row already has the words, so nothing comes back beside it")
        }
    }

    func testDeletingFailedPasteTextOnlyEntryRetiresWaitingRecoverySoundAfterUndoExpires() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let paths = AppPaths(root: harness.root)
        let takesDir = try paths.takes()
        let recoveryDir = try paths.audioRecovery()
        let capture = UnreadableCopyMacCapture(
            directory: takesDir,
            samples: [Float](repeating: 0.1, count: 32_000)
        )
        await harness.inserter.setError(.pasteNotRead)
        let state = try await makeReadyState(harness: harness, samplesText: "Ping test", capture: capture)

        try await dictate(harness: harness, state: state, expectsNotice: true)

        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.text, "Ping test")
        XCTAssertNil(entry.audioFileName)
        let recordedURL = await capture.lastURL
        let takeURL = try XCTUnwrap(recordedURL)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: takeURL.path))

        // Restore readability and age the file past grace so recovery would import it if left behind.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path)
        let oldDate = Date(timeIntervalSinceNow: -300)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: takeURL.path)

        // During the Undo window, Undo puts the entry back and keeps its waiting sound.
        state.deleteHistoryEntry(entry)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(state.putBackDeleted(), [entry.id])
        XCTAssertEqual(state.history.map(\.id), [entry.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: takeURL.path))

        // Once deleted and Undo expires, the waiting sound must be retired and never return.
        state.deleteHistoryEntry(entry)
        state.forgetDeleted()
        try await drainDisposer(in: takesDir)

        XCTAssertFalse(FileManager.default.fileExists(atPath: takeURL.path))
        let afterRestart = try await RecordingRecoveryStore(directory: recoveryDir)
            .importAbandoned(from: takesDir)
        XCTAssertEqual(afterRestart.recordings, [])
        XCTAssertEqual(afterRestart.newlyImportedCount, 0)
        XCTAssertTrue(state.history.isEmpty)
    }

    func testDeletingEntryAfterRetryCardIsGoneRetiresMovedRecoverySound() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.recordingRecoveryMaintenanceRetryDelay = 0.05
        harness.recordingRecoveryIdleScanInterval = 0.05
        let paths = AppPaths(root: harness.root)
        let takesDir = try paths.takes()
        let recoveryDir = try paths.audioRecovery()
        let capture = UnreadableCopyMacCapture(
            directory: takesDir,
            samples: [Float](repeating: 0.1, count: 32_000)
        )
        await harness.inserter.setError(.pasteNotRead)
        let state = try await makeReadyState(harness: harness, samplesText: "First failed take", capture: capture)

        try await dictate(harness: harness, state: state, expectsNotice: true)

        let first = try XCTUnwrap(state.history.first)
        XCTAssertEqual(first.text, "First failed take")
        XCTAssertNil(first.audioFileName)
        XCTAssertNotNil(state.waitingWords)
        let recordedURL = await capture.lastURL
        let takeURL = try XCTUnwrap(recordedURL)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path) }

        // Let recovery move the file into RecoveredAudio while the retry card still blocks takeUp.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -120)],
            ofItemAtPath: takeURL.path
        )
        var movedURL: URL?
        for _ in 0..<400 {
            let found = (try? FileManager.default.contentsOfDirectory(at: recoveryDir, includingPropertiesForKeys: nil)) ?? []
            if let wav = found.first(where: { $0.pathExtension.lowercased() == "wav" }) {
                movedURL = wav
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let recovered = try XCTUnwrap(movedURL)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recovered.path) }
        // Keep the moved copy uncopyable while the retry card disappears and a second take lands.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: recovered.path)

        state.keepWaitingWordsForLater()
        await harness.inserter.setError(nil)
        await capture.setFailCopy(false)
        let recognizer = try XCTUnwrap(harness.recognizer as? ReadinessControlledRecognizer)
        await recognizer.setSamplesText("Second take")
        try await dictate(harness: harness, state: state, expectsNotice: false)

        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)
        XCTAssertEqual(state.history.map(\.text), ["Second take", "First failed take"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovered.path))

        // Delete the first row after its retry card is gone and let Undo expire.
        state.deleteHistoryEntry(first)
        state.forgetDeleted()
        try await drainDisposer(in: takesDir)

        XCTAssertFalse(FileManager.default.fileExists(atPath: recovered.path))
        let afterRestart = try await RecordingRecoveryStore(directory: recoveryDir)
            .importAbandoned(from: takesDir)
        XCTAssertEqual(afterRestart.recordings, [])
        XCTAssertEqual(state.history.map(\.text), ["Second take"])
    }

    func testDeleteAllRemovesWaitingRecoverySoundAfterCardIsGoneAndAfterRestart() async throws {
        // Part 1: Delete all in the same run after the retry card is gone.
        do {
            let harness = try AppHarness()
            defer { harness.tearDown() }
            let paths = AppPaths(root: harness.root)
            let takesDir = try paths.takes()
            let capture = UnreadableCopyMacCapture(
                directory: takesDir,
                samples: [Float](repeating: 0.1, count: 32_000)
            )
            await harness.inserter.setError(.pasteNotRead)
            let state = try await makeReadyState(harness: harness, samplesText: "First take", capture: capture)

            try await dictate(harness: harness, state: state, expectsNotice: true)
            let recordedURL = await capture.lastURL
            let firstURL = try XCTUnwrap(recordedURL)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: firstURL.path) }

            state.keepWaitingWordsForLater()
            await harness.inserter.setError(nil)
            await capture.setFailCopy(false)
            let recognizer = try XCTUnwrap(harness.recognizer as? ReadinessControlledRecognizer)
            await recognizer.setSamplesText("Second take")
            try await dictate(harness: harness, state: state, expectsNotice: false)
            XCTAssertNil(state.waitingWords)
            XCTAssertNil(state.recoveredText)
            XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.path))

            state.clearHistory()
            for _ in 0..<12_000 where state.isClearingHistory {
                try await Task.sleep(for: .milliseconds(5))
            }
            try await drainDisposer(in: takesDir)

            XCTAssertTrue(state.history.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))
        }

        // Part 2: Delete all after restarting the app.
        do {
            let harness = try AppHarness()
            defer { harness.tearDown() }
            let paths = AppPaths(root: harness.root)
            let takesDir = try paths.takes()
            let recoveryDir = try paths.audioRecovery()
            let capture = UnreadableCopyMacCapture(
                directory: takesDir,
                samples: [Float](repeating: 0.1, count: 32_000)
            )
            await harness.inserter.setError(.pasteNotRead)
            let state = try await makeReadyState(harness: harness, samplesText: "Waiting after restart", capture: capture)

            try await dictate(harness: harness, state: state, expectsNotice: true)
            let recordedURL = await capture.lastURL
            let takeURL = try XCTUnwrap(recordedURL)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: takeURL.path))

            let restarted = harness.makeState()
            XCTAssertEqual(restarted.history.map(\.text), ["Waiting after restart"])
            restarted.clearHistory()
            for _ in 0..<12_000 where restarted.isClearingHistory {
                try await Task.sleep(for: .milliseconds(5))
            }
            try await drainDisposer(in: takesDir)

            XCTAssertTrue(restarted.history.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: takeURL.path))
            let leftover = (try? FileManager.default.contentsOfDirectory(atPath: recoveryDir.path)) ?? []
            XCTAssertFalse(leftover.contains { $0.hasSuffix(".wav") })
        }
    }

    func testMaintenanceDoesNotTakeUpReadableRecoverySoundOwnedBySavedRow() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.recordingRecoveryMaintenanceRetryDelay = 0.05
        harness.recordingRecoveryIdleScanInterval = 0.05
        let paths = AppPaths(root: harness.root)
        let takesDir = try paths.takes()
        let recoveryDir = try paths.audioRecovery()
        let historyDir = try paths.support().appending(path: "History", directoryHint: .isDirectory)
        let capture = UnreadableCopyMacCapture(
            directory: takesDir,
            samples: [Float](repeating: 0.1, count: 32_000)
        )
        await harness.inserter.setError(.pasteNotRead)
        let state = try await makeReadyState(harness: harness, samplesText: "First failed take", capture: capture)

        try await dictate(harness: harness, state: state, expectsNotice: true)

        let first = try XCTUnwrap(state.history.first)
        XCTAssertEqual(first.text, "First failed take")
        XCTAssertNil(first.audioFileName)
        let recordedURL = await capture.lastURL
        let takeURL = try XCTUnwrap(recordedURL)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path) }

        // Restore readability and let maintenance move A's WAV into RecoveredAudio,
        // keeping it readable so History maintenance could copy it if unguarded.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -120)],
            ofItemAtPath: takeURL.path
        )
        var movedURL: URL?
        for _ in 0..<400 {
            let found = (try? FileManager.default.contentsOfDirectory(at: recoveryDir, includingPropertiesForKeys: nil)) ?? []
            if let wav = found.first(where: { $0.pathExtension.lowercased() == "wav" }) {
                movedURL = wav
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let recovered = try XCTUnwrap(movedURL)

        // Dismiss A's retry card and dictate B successfully.
        state.keepWaitingWordsForLater()
        await harness.inserter.setError(nil)
        await capture.setFailCopy(false)
        let recognizer = try XCTUnwrap(harness.recognizer as? ReadinessControlledRecognizer)
        await recognizer.setSamplesText("Second take")
        try await dictate(harness: harness, state: state, expectsNotice: false)

        let second = try XCTUnwrap(state.history.first)
        XCTAssertEqual(second.text, "Second take")
        let secondAudio = try XCTUnwrap(second.audioFileName)
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)

        // Run several readable-file maintenance passes between B landing and deleting A.
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(state.history.map(\.text), ["Second take", "First failed take"])
        XCTAssertEqual(state.recoveredRecordingCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovered.path))
        let historyAudioBeforeDelete = ((try? FileManager.default.contentsOfDirectory(atPath: historyDir.path)) ?? [])
            .filter { $0.hasSuffix(".wav") || $0.hasSuffix(SoundPacking.suffix) }
        XCTAssertEqual(historyAudioBeforeDelete, [secondAudio], "A's waiting sound must not be imported as an extra History copy")

        // Delete A and let Undo expire: neither the original path nor any extra History copy may survive.
        state.deleteHistoryEntry(first)
        state.forgetDeleted()
        try await drainDisposer(in: takesDir)

        XCTAssertFalse(FileManager.default.fileExists(atPath: recovered.path))
        XCTAssertEqual(state.history.map(\.text), ["Second take"])
        let historyAudioAfterDelete = ((try? FileManager.default.contentsOfDirectory(atPath: historyDir.path)) ?? [])
            .filter { $0.hasSuffix(".wav") || $0.hasSuffix(SoundPacking.suffix) }
        XCTAssertEqual(historyAudioAfterDelete, [secondAudio])
        let afterRestart = try await RecordingRecoveryStore(directory: recoveryDir)
            .importAbandoned(from: takesDir)
        XCTAssertEqual(afterRestart.recordings, [])
    }

    func testCrashDuringUndoDoesNotBringBackDeletedRecoverySound() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let paths = AppPaths(root: harness.root)
        let takesDir = try paths.takes()
        let recoveryDir = try paths.audioRecovery()
        let historyDir = try paths.support().appending(path: "History", directoryHint: .isDirectory)
        let capture = UnreadableCopyMacCapture(
            directory: takesDir,
            samples: [Float](repeating: 0.1, count: 32_000)
        )
        await harness.inserter.setError(.pasteNotRead)
        let state = try await makeReadyState(harness: harness, samplesText: "Delete during undo", capture: capture)

        try await dictate(harness: harness, state: state, expectsNotice: true)

        let entry = try XCTUnwrap(state.history.first)
        XCTAssertNil(entry.audioFileName)
        let recordedURL = await capture.lastURL
        let takeURL = try XCTUnwrap(recordedURL)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path) }

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: takeURL.path)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -300)],
            ofItemAtPath: takeURL.path
        )

        // Deleting stages the waiting WAV off recovery's path; Undo puts it back.
        state.deleteHistoryEntry(entry)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: takeURL.path))
        XCTAssertEqual(state.putBackDeleted(), [entry.id])
        XCTAssertEqual(state.history.map(\.id), [entry.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: takeURL.path))

        // Delete again and simulate a crash during the ten-second Undo window (no forgetDeleted).
        state.deleteHistoryEntry(entry)
        XCTAssertTrue(DictationHistoryStore(directory: historyDir).load().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: takeURL.path))

        let relaunched = harness.makeState()
        try await Task.sleep(for: .milliseconds(200))
        let afterRestart = try await RecordingRecoveryStore(directory: recoveryDir)
            .importAbandoned(from: takesDir)

        XCTAssertTrue(relaunched.history.isEmpty)
        XCTAssertEqual(relaunched.recoveredRecordingCount, 0)
        XCTAssertEqual(afterRestart.recordings, [])
        XCTAssertEqual(afterRestart.newlyImportedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: takeURL.path))
        let historyAudio = ((try? FileManager.default.contentsOfDirectory(atPath: historyDir.path)) ?? [])
            .filter { $0.hasSuffix(".wav") || $0.hasSuffix(SoundPacking.suffix) }
        XCTAssertEqual(historyAudio, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyDir.appending(path: "Deleted").path))
    }

    private func drainDisposer(in directory: URL) async throws {
        let marker = directory.appending(path: "take-drain-\(UUID().uuidString).wav")
        try Data([1]).write(to: marker)
        RecordingFileDisposer.shared.submit(marker)
        for _ in 0..<12_000 where FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    private func makeReadyState(
        harness: AppHarness,
        samplesText: String,
        capture: any AudioCapturing
    ) async throws -> AppState {
        try harness.installModelMarker()
        harness.permissions.microphoneGranted = true
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText(samplesText)
        harness.recognizer = recognizer
        harness.makeCaptureOverride = { _, _, _, _, _ in capture }

        let state = harness.makeState()
        for _ in 0..<12_000 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(state.isEngineReady)
        return state
    }

    private func dictate(harness: AppHarness, state: AppState, expectsNotice: Bool) async throws {
        harness.monitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)
        harness.monitor.onRelease?()
        for _ in 0..<400 {
            let notices = await harness.overlay.notices
            if state.dictationState == .idle, (!expectsNotice || !notices.isEmpty) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(state.dictationState, .idle)
    }
}

private actor MemoryOnlyMacCapture: AudioCapturing {
    private let url: URL
    private let rebuiltURL: URL
    private let samples: [Float]

    init(directory: URL, samples: [Float]) {
        self.url = directory.appending(path: "missing-live.wav")
        self.rebuiltURL = directory.appending(path: "memory-recovery-\(UUID().uuidString).wav")
        self.samples = samples
    }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("memory-only capture")
    }
    func freezeRecording() async throws -> CapturedRecording {
        let failed = Task<URL, Error> { throw AudioCaptureError.writeFailed("no live writer") }
        let rebuiltURL = rebuiltURL
        let sampleBytes = samples.count * 2
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            readableTask: failed,
            durableTask: failed,
            materializeRecovery: {
                try FileManager.default.createDirectory(
                    at: rebuiltURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try writeAbandonedTestWAV(to: rebuiltURL, sampleBytes: sampleBytes, isClosed: true)
                return rebuiltURL
            }
        )
    }
    func abortRecording() async {}
}

/// Its own file stopped halfway, and the copy from memory comes only when it is let through.
private actor LateCopyMacCapture: AudioCapturing {
    private let url: URL
    private let copy: URL
    private let samples: [Float]
    private var waiter: CheckedContinuation<Void, Never>?
    private var isThrough = false

    init(directory: URL, samples: [Float]) {
        url = directory.appending(path: "take-half-\(UUID().uuidString).wav")
        copy = directory.appending(path: "memory-recovery-\(UUID().uuidString).wav")
        self.samples = samples
    }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("half a file")
    }
    func abortRecording() async {}

    func letTheCopyThrough() {
        isThrough = true
        waiter?.resume()
        waiter = nil
    }

    private func wait() async {
        guard !isThrough else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func freezeRecording() async throws -> CapturedRecording {
        try writeAbandonedTestWAV(to: url, sampleBytes: samples.count, isClosed: true)
        let failed = Task<URL, Error> { throw AudioCaptureError.writeFailed("half a file") }
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            readableTask: failed,
            durableTask: failed,
            materializeRecovery: { [copy, bytes = samples.count * 2] in
                await self.wait()
                try writeAbandonedTestWAV(to: copy, sampleBytes: bytes, isClosed: true)
                return copy
            }
        )
    }
}

private actor UnwritableMacCapture: AudioCapturing {
    private let url: URL
    private let samples: [Float]

    init(url: URL, samples: [Float]) {
        self.url = url
        self.samples = samples
    }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("disk full")
    }
    func freezeRecording() async throws -> CapturedRecording {
        let failed = Task<URL, Error> { throw CocoaError(.fileWriteOutOfSpace) }
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            readableTask: failed,
            durableTask: failed,
            materializeRecovery: { throw CocoaError(.fileWriteOutOfSpace) }
        )
    }
    func abortRecording() async {}
}

private actor UnreadableCopyMacCapture: AudioCapturing {
    private let directory: URL
    private let samples: [Float]
    private var url: URL
    private var disposition = RecordingDisposition()
    private var failCopy = true
    private(set) var lastURL: URL?

    init(directory: URL, samples: [Float]) {
        self.directory = directory
        self.samples = samples
        self.url = directory.appending(path: "take-\(UUID().uuidString).wav")
    }

    func setFailCopy(_ fail: Bool) { failCopy = fail }

    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        self.disposition = disposition
        let next = directory.appending(path: "take-\(UUID().uuidString).wav")
        url = next
        lastURL = next
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try writeAbandonedTestWAV(to: next, sampleBytes: samples.count * 2, isClosed: true)
        if failCopy {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: next.path)
        }
        disposition.register([next])
        return next
    }

    func startRecording() async throws -> URL { url }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        (url, Double(samples.count) / 16_000)
    }

    func freezeRecording() async throws -> CapturedRecording {
        CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            disposition: disposition
        )
    }

    func abortRecording() async {}
}

import AppKit
import Carbon.HIToolbox
import CoreAudio
import DictationCore
import LocalASR
import SwiftUI
import XCTest

@MainActor
final class RoadmapMacFeaturesTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    // MARK: - Helpers

    private func settle() async {
        for _ in 0..<40 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func dictate(_ words: String, _ state: AppState) async throws {
        let before = state.dictationState
        _ = before
        harness.transcription.text = words
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        for _ in 0..<400 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - 1. #2 Infinite Unkillable Ramble (Pause + Timer + Crash Recovery)

    func testInfiniteRamblePauseTimerAndCrashRecovery() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        // Start hands-free dictation
        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertEqual(state.dictationState, .listening)
        XCTAssertFalse(state.isRamblePaused)

        // Spacebar in hands-free pauses without passing through
        let pauseHandled = state.handleHandsFreeSpacebar(at: Date())
        XCTAssertTrue(pauseHandled)
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertEqual(state.ramblePauseState.phase, .paused)
        XCTAssertTrue(harness.capture.pause.withLock { $0 }, "Paused must mean the sound is not taken")

        // Overlay reflects paused state and keeps 10:00+ elapsed timer legible
        let pausedOverlay = OverlayContent.make(
            state: .listening,
            notice: nil,
            elapsed: 615,
            handsFreeFinishKey: "Right Command",
            isPaused: true
        )
        XCTAssertEqual(pausedOverlay.title, L10n.tr("Paused"))
        XCTAssertEqual(pausedOverlay.elapsedTimer, "10:15")

        // Spacebar resumes
        let resumeHandled = state.handleHandsFreeSpacebar(at: Date().addingTimeInterval(2))
        XCTAssertTrue(resumeHandled)
        XCTAssertFalse(state.isRamblePaused)
        XCTAssertEqual(state.ramblePauseState.phase, .recording)
        XCTAssertFalse(harness.capture.pause.withLock { $0 })

        // Simulate partial transcript and Esc cancel -> saves recoverable draft
        state.recordRecoveryCheckpoint(partialTranscript: "We must keep every long ramble safe.")
        state.cancelCurrentDictation()
        await settle()

        XCTAssertEqual(state.pendingRecoveryDrafts.count, 1)
        XCTAssertEqual(state.pendingRecoveryDrafts.first?.status, .canceledRecoverable)

        // One cancelled before a word was heard has nothing to offer.
        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertEqual(state.dictationState, .listening)
        state.cancelCurrentDictation()
        await settle()
        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertEqual(state.crashRecoveryDraftStore?.loadAll().count, 1)
        XCTAssertEqual(state.pendingRecoveryDrafts.count, 1)

        // Relaunched AppState loads pending recovery drafts on launch
        let relaunched = harness.makeState()
        XCTAssertFalse(relaunched.pendingRecoveryDrafts.isEmpty)
        let draft = try XCTUnwrap(relaunched.pendingRecoveryDrafts.first)

        // Restore recovers text into History and clears draft
        relaunched.restoreRecoveryDraft(draft)
        XCTAssertTrue(relaunched.pendingRecoveryDrafts.isEmpty)
        XCTAssertTrue(relaunched.history.contains { $0.text.contains("We must keep every long ramble safe.") })
    }

    // MARK: - 2. #4 AirPods A2DP Shield and Auto-Pause Media

    private final class FakeMediaDriver: MediaTransportDriving, @unchecked Sendable {
        var playing = true
        var route: MediaOutputRoute = .bluetooth
        var pauseCount = 0
        var resumeCount = 0
        func isMediaActivelyPlaying() -> Bool { playing }
        func activeOutputRoute() -> MediaOutputRoute { route }
        func sendPause() { pauseCount += 1; playing = false }
        func sendResume() { resumeCount += 1; playing = true }
    }

    func testDisableOrQuitResumesAnActiveOrPendingPauseOnce() {
        for ended in [false, true] {
            let driver = FakeMediaDriver()
            let media = MediaPlaybackController(driver: driver, isEnabled: true)
            media.handleDictationStarted()
            XCTAssertFalse(driver.playing)
            if ended { media.handleDictationEnded() }

            // The termination hook also disables the controller synchronously.
            media.setEnabled(false)
            XCTAssertTrue(driver.playing)
            media.handleDictationEnded()
            media.setEnabled(false)
            XCTAssertEqual(driver.resumeCount, 1)
        }
    }

    func testDisableLeavesManualPlaybackAndNoResumeRulesAlone() {
        let driver = FakeMediaDriver()
        let media = MediaPlaybackController(driver: driver, isEnabled: true)
        media.handleDictationStarted()
        media.checkForSilence()
        media.handleDictationEnded()
        driver.playing = true
        media.setEnabled(false)
        XCTAssertEqual(driver.resumeCount, 0)

        media.setEnabled(true)
        media.rules.resumeAfterDictation = false
        media.handleDictationStarted()
        media.setEnabled(false)
        XCTAssertEqual(driver.resumeCount, 0)
        XCTAssertFalse(driver.playing)
    }

    func testPlaybackRestartedBetweenTakesIsAudibleToTheVolumeControl() {
        let driver = FakeMediaDriver()
        driver.route = .speakers
        let media = MediaPlaybackController(driver: driver, isEnabled: true)
        media.handleDictationStarted()
        XCTAssertTrue(media.didPauseMediaForCurrentSession)
        XCTAssertTrue(media.checkForSilence())
        media.handleDictationEnded()

        driver.playing = true
        media.handleDictationStarted()
        XCTAssertFalse(media.didPauseMediaForCurrentSession)
        media.handleDictationEndedImmediatelyForTests()
        XCTAssertTrue(driver.playing)
        XCTAssertEqual(driver.pauseCount, 1)
        XCTAssertEqual(driver.resumeCount, 0)
    }

    func testWiredHeadphonesBetweenTakesKeepTheOriginalResume() {
        let driver = FakeMediaDriver()
        driver.route = .speakers
        let media = MediaPlaybackController(driver: driver, isEnabled: true)
        media.handleDictationStarted()
        media.handleDictationEnded()
        driver.route = .wired
        media.handleDictationStarted()
        XCTAssertEqual(driver.pauseCount, 1)
        XCTAssertEqual(driver.resumeCount, 0)

        media.rules.resumeDelaySeconds = 0
        media.handleDictationEnded()
        media.handleDictationEnded()
        XCTAssertEqual(driver.resumeCount, 1)
        XCTAssertTrue(driver.playing)

        // A new take entirely on the wire still leaves playback alone.
        media.handleDictationStarted()
        media.handleDictationEnded()
        XCTAssertEqual(driver.pauseCount, 1)
        XCTAssertEqual(driver.resumeCount, 1)
    }

    func testAirPodsA2DPShieldAndAutoPauseMedia() {
        let btOutput = AudioDeviceDescriptor(
            id: "airpods-out",
            transport: .bluetoothA2DP,
            isDefault: true,
            isBuiltIn: false,
            hasInput: false,
            hasOutput: true
        )
        let btMic = AudioDeviceDescriptor(
            id: "airpods-mic",
            transport: .bluetoothHFP,
            isDefault: true,
            isBuiltIn: false,
            hasInput: true
        )
        let builtInMic = AudioDeviceDescriptor(
            id: "macbook-mic",
            transport: .builtIn,
            isDefault: false,
            isBuiltIn: true,
            hasInput: true
        )
        let usbMic = AudioDeviceDescriptor(
            id: "usb-mic",
            transport: .usb,
            isDefault: false,
            isBuiltIn: false,
            hasInput: true
        )

        let policy = AudioRoutingPolicy(protectBluetoothA2DP: true, preferExternalMicOverBuiltIn: true)
        let resolvedUSB = AudioInputDevices.resolveProtectedInputDeviceID(
            policy: policy,
            availableInputs: [btMic, builtInMic, usbMic],
            activeOutput: btOutput,
            deviceIDForUID: { uid in
                uid == "usb-mic" ? 77 : (uid == "macbook-mic" ? 88 : 99)
            }
        )
        XCTAssertEqual(resolvedUSB, 77)

        let resolvedBuiltIn = AudioInputDevices.resolveProtectedInputDeviceID(
            policy: policy,
            availableInputs: [btMic, builtInMic],
            activeOutput: btOutput,
            deviceIDForUID: { uid in uid == "macbook-mic" ? 88 : 99 }
        )
        XCTAssertEqual(resolvedBuiltIn, 88)

        // Auto-pause media resumes ONLY what OpenRamble paused
        let driver = FakeMediaDriver()
        let media = MediaPlaybackController(driver: driver, rules: MediaAutoPauseRules(resumeDelaySeconds: 0))
        media.setEnabled(true)
        media.handleDictationStarted()
        XCTAssertEqual(driver.pauseCount, 1)
        media.handleDictationEndedImmediatelyForTests()
        XCTAssertEqual(driver.resumeCount, 1)

        // When media was NOT playing, never pause or resume
        driver.playing = false
        media.handleDictationStarted()
        media.handleDictationEndedImmediatelyForTests()
        XCTAssertEqual(driver.pauseCount, 1)
        XCTAssertEqual(driver.resumeCount, 1)

        // A player sends silence for a while after its pause: that is not the
        // person pressing play.
        final class TailingMediaDriver: MediaTransportDriving, @unchecked Sendable {
            var playing = true
            var presses = 0
            func isMediaActivelyPlaying() -> Bool { playing }
            func activeOutputRoute() -> MediaOutputRoute { .speakers }
            func sendPause() { presses += 1 }
            func sendResume() { presses += 1 }
        }
        let tail = TailingMediaDriver()
        let short = MediaPlaybackController(driver: tail, isEnabled: true)
        short.handleDictationStarted()
        short.handleDictationEndedImmediatelyForTests()
        XCTAssertEqual(tail.presses, 2)

        // Once it has gone quiet, sound is the person's own doing.
        short.handleDictationStarted()
        tail.playing = false
        short.checkForSilence()
        tail.playing = true
        short.handleDictationEndedImmediatelyForTests()
        XCTAssertEqual(tail.presses, 3, "paused, and left alone after that")

        // A second take before the music is back leaves the pause as it is.
        short.handleDictationStarted()
        short.handleDictationEnded()
        short.handleDictationStarted()
        XCTAssertEqual(tail.presses, 4)
        XCTAssertTrue(short.didPauseMediaForCurrentSession)
        short.setEnabled(false)
        XCTAssertEqual(tail.presses, 5, "disabling gives back the pending pause")
    }

    /// Once a name stood in two dictations, the next one spells it the same way.
    /// A deleted history is a forgotten name.
    func testANameKeepsTheSpellingItHadInTheHistory() async {
        let state = harness.makeState()
        func written() -> String { state.makePipeline(for: nil).run("сборка упала в битрайз").output.text }
        func entry(_ text: String) -> HistoryEntry { HistoryEntry(date: Date(), text: text, audioFileName: nil) }

        state.history = [entry("Открой Bitrise сейчас.")]
        await state.ownNamesFound()
        XCTAssertTrue(written().contains("битрайз"), written())

        state.history.insert(entry("Упал Bitrise ночью."), at: 0)
        await state.ownNamesFound()
        XCTAssertTrue(written().contains("в Bitrise"), written())

        state.history = []
        await state.ownNamesFound()
        XCTAssertTrue(written().contains("битрайз"), written())
    }

    // MARK: - 4. #6 Zero-Config Git Repo Context (@file + Spoken Shell Idioms)

    /// Three switches left Settings after 0.65. Whoever had turned one off
    /// keeps it off: the names in a project, above all, were not to be read.
    func testASwitchThatLeftSettingsStaysOffForWhoeverTurnedItOff() async throws {
        let repo = harness.root.appending(path: "Repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        try Data().write(to: repo.appending(path: "KestrelRouter.swift"))
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal", processIdentifier: 1, localizedName: "Terminal")
        let state = harness.makeState()
        await state.refreshRepoContext(for: terminal, workingDirectory: repo)?.value
        XCTAssertNotNil(state.activeRepoContext)
        XCTAssertTrue(state.audioRoutingPolicy.protectBluetoothA2DP)
        func written(_ said: String) -> String { state.makePipeline(for: terminal).run(said).output.text }
        XCTAssertTrue(written("git push force").contains("push --force"), written("git push force"))

        for key in ["useRepoContext", "protectBluetoothA2DP", "formatSpokenShellIdioms"] { harness.defaults.set(false, forKey: key) }
        await state.refreshRepoContext(for: terminal, workingDirectory: repo)?.value
        XCTAssertNil(state.activeRepoContext)
        XCTAssertFalse(state.audioRoutingPolicy.protectBluetoothA2DP)
        XCTAssertTrue(written("git push force").contains("push force"), written("git push force"))
        // An option said with "dash dash" is written as one since 0.69, whatever the switch says.
        XCTAssertTrue(written("git push dash dash force").contains("push --force"), written("git push dash dash force"))
    }

    func testRepoContextScannerDynamicVocabAtFileAndShellIdioms() async throws {
        let repoDir = harness.root.appending(path: "sample-repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repoDir.appending(path: ".git", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoDir.appending(path: ".github", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoDir.appending(path: "Sources/Engine", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("ref: refs/heads/feat/bauspiel-lattice\n".utf8).write(to: repoDir.appending(path: ".git/HEAD"))
        try Data("- KestrelRouter\n- LatticeEncoder\n".utf8).write(to: repoDir.appending(path: ".github/dictation.md"))
        try Data("struct KestrelRouter {}\n".utf8).write(to: repoDir.appending(path: "Sources/Engine/KestrelRouter.swift"))

        let state = harness.makeState()
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal", processIdentifier: 101, localizedName: "Terminal")

        // The scan runs beside the take, so the call returns before it is done
        // and a take that ends first leaves nothing behind.
        let abandoned = state.refreshRepoContext(for: terminal, workingDirectory: repoDir.appending(path: "Sources/Engine"))
        XCTAssertNil(state.activeRepoContext)
        state.clearRepoContext()
        await abandoned?.value
        XCTAssertNil(state.activeRepoContext)

        await state.refreshRepoContext(for: terminal, workingDirectory: repoDir.appending(path: "Sources/Engine"))?.value
        XCTAssertNotNil(state.activeRepoContext)
        XCTAssertTrue(state.activeRepoContext?.allBoostTerms.contains("KestrelRouter") == true)

        // DynamicVocabularyPriority keeps personal dictionary ahead of repo terms
        state.addDictionaryWord(written: "OpenRamble")
        let merged = state.effectiveRecognitionVocabulary
        XCTAssertEqual(merged.first, "OpenRamble")
        XCTAssertTrue(merged.contains("KestrelRouter"))

        // Clearing repo context removes ephemeral RAM state completely
        state.clearRepoContext()
        XCTAssertNil(state.activeRepoContext)
    }

    // MARK: - 5. #8 Rolling Ramble ('Continue / Append to Last Take')

    func testRollingRambleContinueAppendsWithinWindow() throws {
        let state = harness.makeState()
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        let now = Date()
        _ = try store.record(text: "First paragraph of thought.", audio: nil, limit: 10, date: now, durationSeconds: 12)
        state.reloadHistoryForTests()

        let entry = try XCTUnwrap(state.history.first)
        XCTAssertTrue(state.canContinueHistoryEntry(entry, at: now.addingTimeInterval(600)))
        XCTAssertFalse(state.canContinueHistoryEntry(entry, at: now.addingTimeInterval(50 * 60)))

        state.appendSegmentToHistoryEntry(
            entry,
            transcript: "Second thought appended seamlessly.",
            duration: 9,
            at: now.addingTimeInterval(120)
        )
        XCTAssertEqual(state.history.first?.text, "First paragraph of thought. Second thought appended seamlessly.")
        XCTAssertEqual(state.rollingChainsByHistoryID[entry.id]?.segments.count, 2)
    }

    /// The parts of a continued take were kept in memory with their first
    /// words, so continuing it once more brought back a word put right since.
    func testContinuingKeepsWhatWasCorrectedInTheTake() throws {
        let state = harness.makeState()
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let now = Date()
        _ = try DictationHistoryStore(directory: historyDir)
            .record(text: "Please call Jon.", audio: nil, limit: 0, date: now, durationSeconds: 3)
        state.reloadHistoryForTests()
        state.appendSegmentToHistoryEntry(
            try XCTUnwrap(state.history.first), transcript: "Then book lunch.", duration: 3, at: now.addingTimeInterval(60)
        )
        state.fixWordInHistory(entry: try XCTUnwrap(state.history.first), WordCorrection(
            wordIndex: 2, spoken: "Jon", written: "John", replaceAll: false, always: false
        ))
        let corrected = try XCTUnwrap(state.history.first)
        XCTAssertEqual(corrected.text, "Please call John. Then book lunch.")
        XCTAssertTrue(state.canContinueHistoryEntry(corrected, at: now.addingTimeInterval(120)))
        state.appendSegmentToHistoryEntry(
            corrected, transcript: "For two.", duration: 2, at: now.addingTimeInterval(120)
        )
        XCTAssertEqual(state.history.first?.text, "Please call John. Then book lunch. For two.")
    }

    func testAContinuedTakeKeepsTheSoundOfBothParts() throws {
        func wav(_ name: String, _ value: Int16, _ count: Int) throws -> URL {
            let url = harness.root.appending(path: name)
            var data = Data("RIFF".utf8)
            func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
            put(UInt32(36 + count * 2)); data.append(Data("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
            put(UInt32(16_000)); put(UInt32(32_000)); put(UInt16(2)); put(UInt16(16))
            data.append(Data("data".utf8)); put(UInt32(count * 2))
            for _ in 0..<count { put(value) }
            try data.write(to: url)
            return url
        }
        let state = harness.makeState()
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        _ = try store.record(
            text: "First.", audio: try wav("a.wav", 1_000, 16_000), limit: 10,
            words: [WordTimestamp(text: "First.", start: 0.1, end: 0.5)]
        )
        state.reloadHistoryForTests()
        let entry = try XCTUnwrap(state.history.first)
        let oldAudio = try XCTUnwrap(store.audioURL(for: entry))

        XCTAssertTrue(state.appendSegmentToHistoryEntry(
            entry, transcript: "Second.", duration: 0.5, audio: try wav("b.wav", 2_000, 8_000),
            words: [WordTimestamp(text: "Second.", start: 0.1, end: 0.4)], voiceLockDeviceKey: "mic"
        ))
        let joined = try XCTUnwrap(state.history.first)
        XCTAssertEqual(joined.text, "First. Second.")
        XCTAssertEqual(joined.voiceLockDeviceKey, "mic", "A second look must still be filtered")
        XCTAssertEqual(try XCTUnwrap(store.words(for: joined)?.last).start, 1.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(joined.durationSeconds), 1.9, accuracy: 0.001)
        let sound = try Data(contentsOf: try XCTUnwrap(store.audioURL(for: joined)))
        XCTAssertEqual(sound.count, 44 + (16_000 + 6_400 + 8_000) * 2)
        XCTAssertEqual(sound[44 + 22_400 * 2], UInt8(2_000 & 0xff))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldAudio.path))

        // Sound that cannot be joined changes nothing, so the caller keeps the part on its own.
        let broken = harness.root.appending(path: "broken.wav")
        try Data("not a recording".utf8).write(to: broken)
        XCTAssertFalse(state.appendSegmentToHistoryEntry(joined, transcript: "Third.", duration: 1, audio: broken))
        XCTAssertEqual(state.history.first, joined)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: historyDir.path).filter { $0.hasSuffix(".wav") }.count, 1)
    }

    func testAnOrdinaryEndingNeverReshapesTheTake() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        for said in ["I'll send it to Anna. Let's keep it short.", "Я ей всё написал, короче.", "Send these as tasks."] {
            try await dictate(said, state)
            let last = await harness.inserter.insertedTexts.last
            let ending = try XCTUnwrap(said.split(separator: " ").last).trimmingCharacters(in: .punctuationCharacters)
            XCTAssertTrue(try XCTUnwrap(last).contains(ending), "got: \(last ?? "")")
            XCTAssertEqual(last?.split(separator: " ").count, said.split(separator: " ").count)
        }
    }

    func testRestoreFromAnOldMenuCannotBringBackADeletedDraft() throws {
        let state = harness.makeState()
        let draft = CrashRecoveryDraft(
            startedAt: Date(), lastCheckpointAt: Date(), activeSpeechDuration: 1, partialTranscript: "One."
        )
        try XCTUnwrap(state.crashRecoveryDraftStore).saveCheckpoint(draft)
        state.reloadPendingRecoveryDrafts()
        XCTAssertEqual(state.pendingRecoveryDrafts.first?.id, draft.id)
        state.clearHistory()
        state.restoreRecoveryDraft(draft)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(harness.copied.isEmpty)
    }

    func testLaunchAndDeleteAllSweepDraftSiblingsAndExposeRemovalFailure() throws {
        let support = try AppPaths(root: harness.root).support()
        let interrupted = support.appending(path: ".crash-recovery-drafts.json.tmp.\(UUID().uuidString)")
        let marker = Data("unfinished words".utf8)
        try marker.write(to: interrupted)
        let state = harness.makeState()
        XCTAssertFalse(FileManager.default.fileExists(atPath: interrupted.path))

        try marker.write(to: interrupted)
        state.clearHistory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: interrupted.path))

        let blocked = support.appending(path: "blocked")
        try marker.write(to: blocked)
        state.crashRecoveryDraftStore = CrashRecoveryDraftStore(indexURL: blocked.appending(path: "drafts.json"))
        state.clearHistory()
        XCTAssertTrue(state.historyClearFailed)
        XCTAssertTrue(state.canClearHistory)
    }

    func testDeleteAllTakesTheSavedDraftsToo() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        await settle()
        state.recordRecoveryCheckpoint(partialTranscript: "Words nobody should find.")
        state.cancelCurrentDictation()
        await settle()
        let drafts = try XCTUnwrap(state.crashRecoveryDraftStore)
        XCTAssertFalse(drafts.loadAll().isEmpty)
        state.clearHistory()
        XCTAssertTrue(drafts.loadAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: drafts.indexURL.path))
    }

    /// Without it a crash before the next checkpoint would cost the words of the
    /// take that is being said while everything before it is deleted.
    func testDeleteAllWhileSpeakingKeepsThatTakesDraftAlone() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        await settle()
        state.recordRecoveryCheckpoint(partialTranscript: "Said before.")
        state.cancelCurrentDictation()
        await settle()
        harness.monitor.onDoubleTap?()
        await settle()
        state.recordRecoveryCheckpoint(partialTranscript: "Being said.")
        let drafts = try XCTUnwrap(state.crashRecoveryDraftStore)
        XCTAssertEqual(drafts.loadAll().count, 2)

        state.clearHistory()
        XCTAssertEqual(drafts.loadAll().map(\.partialTranscript), ["Being said."])
        XCTAssertFalse(state.historyClearFailed)

        // Given up afterwards, it is something that was said before the next "Delete all".
        state.cancelCurrentDictation()
        await settle()
        state.clearHistory()
        XCTAssertTrue(drafts.loadAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: drafts.indexURL.path))
    }

    // MARK: - 6. #9 Two-Layer Ramble: Clean Verbatim + Local 'Shape It' Recipes

    func testTwoLayerShapeItRecipesAndSuffixDetectorKeepVerbatimUntouched() async throws {
        let state = harness.makeState()
        harness.intelligence.available = false // verify 0-ms offline deterministic fallback
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        _ = try store.record(
            text: "We need to fix the audio routing bug. Also ship the beta on Friday. Let's review the release notes.",
            audio: nil,
            limit: 10
        )
        state.reloadHistoryForTests()
        let entry = try XCTUnwrap(state.history.first)

        await state.shapeHistoryEntryAsync(entry, recipe: .actionItems)
        let shaped = try XCTUnwrap(state.shapedRambles[entry.id])
        XCTAssertEqual(shaped.original, entry.text)
        XCTAssertEqual(shaped.recipe, .actionItems)
        XCTAssertTrue(shaped.activeText.contains("- [ ] "))

        // Reverting back to Original returns exact Clean Verbatim in 1 click
        await state.shapeHistoryEntryAsync(entry, recipe: nil)
        XCTAssertEqual(state.activeText(for: entry), entry.text)
        XCTAssertNil(state.shapedRambles[entry.id]?.shaped)

        // Suffix detector recognizes spoken recipe cue
        let detected = ShapeSuffixDetector.detect(in: "Buy milk and eggs, call Alex as bullets.")
        XCTAssertEqual(detected.recipe, .bullets)
        XCTAssertEqual(detected.cleanedText, "Buy milk and eggs, call Alex")
    }

    /// Making a text shorter takes a language model. Without one the page must
    /// not show the original under the name of a recipe.
    func testAShapeThatNeededAModelAndFailedSaysSo() async {
        harness.intelligence.available = false
        let state = harness.makeState()
        let entry = HistoryEntry(date: Date(), text: "We ship on Friday, and Anna writes the notes.", audioFileName: nil)
        await state.shapeHistoryEntryAsync(entry, recipe: .bullets)
        let bullets = state.shapedRambles[entry.id]
        XCTAssertNotNil(bullets?.shaped)
        XCTAssertNil(state.shapeProblem)

        await state.shapeHistoryEntryAsync(entry, recipe: .shorten)
        XCTAssertEqual(state.shapeProblem?.entryID, entry.id)
        XCTAssertEqual(state.shapedRambles[entry.id], bullets, "what was on the page stays")

        await state.shapeHistoryEntryAsync(entry, recipe: nil)
        XCTAssertNil(state.shapeProblem)
        XCTAssertEqual(state.activeText(for: entry), entry.text)
    }

    /// Drafts hold the same words as History, so the same setting speaks for them.
    func testDraftsLiveNoLongerThanTheTakesTheyWouldHaveBecome() throws {
        let state = harness.makeState()
        let drafts = try XCTUnwrap(state.crashRecoveryDraftStore)
        func leave(_ text: String, ageInDays: Double) throws {
            let then = Date().addingTimeInterval(-ageInDays * 86_400)
            try drafts.saveCheckpoint(CrashRecoveryDraft(
                startedAt: then, lastCheckpointAt: then, activeSpeechDuration: 1, partialTranscript: text
            ))
        }
        try leave("today", ageInDays: 0)
        try leave("three days ago", ageInDays: 3)
        try leave("last month", ageInDays: 40)
        try leave(" ", ageInDays: 0)
        state.reloadPendingRecoveryDrafts()
        XCTAssertEqual(state.pendingRecoveryDrafts.map(\.partialTranscript), ["today", "three days ago", "last month"])
        XCTAssertEqual(drafts.loadAll().count, 3, "one with nothing in it is not kept")

        state.historyRetention = .sevenDays
        XCTAssertEqual(state.pendingRecoveryDrafts.map(\.partialTranscript), ["today", "three days ago"])
        state.historyRetention = .twentyFourHours
        XCTAssertEqual(drafts.loadAll().map(\.partialTranscript), ["today"])
        state.historyRetention = .never
        XCTAssertTrue(drafts.loadAll().isEmpty)
        XCTAssertTrue(state.pendingRecoveryDrafts.isEmpty)
    }

    func testNoDraftIsWrittenWithoutWordsOrWhileNothingMayBeKept() throws {
        let state = harness.makeState()
        let drafts = try XCTUnwrap(state.crashRecoveryDraftStore)

        // Cancelled before a word was heard.
        state.beginRambleSessionTracking()
        XCTAssertTrue(drafts.loadAll().isEmpty)
        state.recordCanceledRambleDraftIfNeeded()
        XCTAssertTrue(drafts.loadAll().isEmpty)
        XCTAssertTrue(state.pendingRecoveryDrafts.isEmpty)

        // A draft still on the screen when History goes off is only copied.
        let draft = CrashRecoveryDraft(
            startedAt: Date(), lastCheckpointAt: Date(), activeSpeechDuration: 1, partialTranscript: "Only a copy."
        )
        state.historyRetention = .never
        state.restoreRecoveryDraft(draft)
        XCTAssertTrue(state.history.isEmpty)
    }

    /// One file with everything said, for whoever wants it elsewhere.
    func testAllDictationsLeaveAsOneMarkdownFile() throws {
        let state = harness.makeState()
        XCTAssertNil(state.dictationsAsMarkdown(), "nothing said, nothing to export")

        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        for (index, text) in ["First thing said.", "Second thing said."].enumerated() {
            let date = Date().addingTimeInterval(Double(index - 2) * 86_400)
            _ = try store.record(text: text, audio: nil, limit: 10, date: date, durationSeconds: 1)
        }
        state.reloadHistoryForTests()
        let text = try XCTUnwrap(state.dictationsAsMarkdown())
        let first = try XCTUnwrap(text.range(of: "First thing said."))
        let second = try XCTUnwrap(text.range(of: "Second thing said."))
        XCTAssertLessThan(first.lowerBound, second.lowerBound, "in the order they were said")
    }

    // MARK: - 9. #12 Target-App Lock

    func testWordsGoToTheAppTheyWereStartedIn() {
        // Target-App Lock preserves origin target even if user switches to another window to read
        let state = harness.makeState()
        let notes = TargetApplication(bundleIdentifier: "com.apple.Notes", processIdentifier: 201, localizedName: "Notes")
        let safari = TargetApplication(bundleIdentifier: "com.apple.Safari", processIdentifier: 202, localizedName: "Safari")
        state.targetAppLockEnabled = true
        state.lockOriginTargetIfNeeded(notes)
        let resolved = state.resolvedDestinationTarget(frontmost: safari)
        XCTAssertEqual(resolved?.bundleIdentifier, "com.apple.Notes")

        state.clearLockedOriginTarget()
        XCTAssertEqual(state.resolvedDestinationTarget(frontmost: safari)?.bundleIdentifier, "com.apple.Safari")
    }

    /// Notes are not written any more, and the ones somebody wrote are still read.
    func testNotesWrittenByAnEarlierVersionAreStillRead() throws {
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let recordingID = UUID()
        try store.write(MeetingRecordingMetadata(
            id: recordingID, startedAt: Date(), duration: 120, title: "Design Sync",
            systemAudio: SystemAudioSummary(wasRequested: true)
        ))
        let written = [ManualNoteBullet(text: "Ship Bauspiel stats card", offsetSeconds: 14)]
        try JSONEncoder().encode(written).write(
            to: store.directory(for: recordingID).appending(path: "notes.json", directoryHint: .notDirectory)
        )

        let state = harness.makeState()
        state.reloadRecordings()
        XCTAssertTrue(state.meetingNotes(for: recordingID).isEmpty)
        state.loadMeetingNotes(for: recordingID)
        XCTAssertEqual(state.meetingNotes(for: recordingID), written)
    }

    // MARK: - 11. #17 'Send It' Everywhere

    // An edited draft must not by itself authorize a keypress. Deterministic
    // boundary test, independent of changes to the dictionary or repair engine.
    func testTerminalRespectsExplicitlyDisabledSendPolicy() {
        let state = harness.makeState()
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal",
                                         processIdentifier: 303, localizedName: "Terminal")
        let text = "План готов. Send it."
        XCTAssertEqual(state.makePipeline(for: terminal).run(text).output.command, .pressReturn)

        state.sendItPolicy.allowAllTerminals = false
        XCTAssertFalse(state.sendItPolicy.isEnabled(for: terminal))
        let path = state.makePipeline(for: terminal)
        for output in [path.run(text).output, path.run(text, timedWords: [], scoreSpan: nil).output] {
            XCTAssertNil(output.command)
            XCTAssertTrue(output.text.localizedCaseInsensitiveContains("Send it"))
        }

        state.setSendItEnabled(true, forBundleIdentifier: terminal.bundleIdentifier!)
        XCTAssertEqual(state.makePipeline(for: terminal).run(text).output.command, .pressReturn)
    }

    func testOnlySpokenCommandsCanAuthorizeReturnInEditedDrafts() {
        struct Edited: TextProcessing {
            let text: String
            var command: TrailingCommand?
            func run(_ recognized: String) -> TextPipeline.Run {
                .init(output: .init(text: text, command: command),
                      provenance: .init(afterDictionary: text, finalText: text, spans: []))
            }
        }

        // The core alone decides, from the spoken words. Mac formatting passes its answer on.
        for (spoken, written) in [
            ("Check the draft. Blue envelope.", "Check the draft. Send it."),
            ("Check the draft. Send it. Stop, scratch that.", "Check the draft. Send it."),
            ("Check the draft. “Send it.”", "Check the draft. Send it."),
            ("Проверь текст. «Отправь».", "Проверь текст. Отправь."),
            ("Проверь текст. Алый конверт.", "Проверь текст. Отправь.")
        ] {
            func processor(_ command: TrailingCommand? = nil) -> RoadmapTextPostProcessor {
                RoadmapTextPostProcessor(wrapped: Edited(text: written, command: command),
                                         category: .unknown, toneProfile: nil, repoSnapshot: nil)
            }
            for output in [
                processor().run(spoken).output, processor().run(written).output,
                processor().run(spoken, timedWords: [], scoreSpan: nil).output,
            ] {
                XCTAssertEqual(output.text, written, spoken)
                XCTAssertNil(output.command, spoken)
            }
            XCTAssertEqual(processor(.pressReturn).run(written).output.command, .pressReturn, written)
        }
    }

    func testDraftIntentInEnabledChatAndTerminalWithBothProcessingPaths() {
        let state = harness.makeState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 301, localizedName: "Claude")
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal",
                                         processIdentifier: 303, localizedName: "Terminal")
        state.appendsTrailingSpace = false
        state.setSendItEnabled(true, forBundleIdentifier: chat.bundleIdentifier!)
        state.addReplacement(spoken: "draft. Send it", written: "hold this", inflects: false)
        state.addSnippet(trigger: "My standard email closing", expansion: "Draft")
        state.addSnippet(trigger: "Draft. Send it", expansion: "Leave unsent")
        state.addSnippet(trigger: "My greeting", expansion: "Welcome")
        state.addSnippet(trigger: "We should ship it. Send it", expansion: "Wait. Send it.")
        for target in [chat, terminal] {
            let path = state.makePipeline(for: target)
            let examples: [(String, String?)] = [
                ("Quote this: “Plan. Send it.", "Send it"), ("Запиши дословно. Отправь.", "Отправь"),
                ("Draft. Don't. Send it.", "Send it"), ("Пожалуйста, не. Отправь.", "Отправь"),
                ("Unsent-draft. Send it.", "hold this"),
                ("We should, um, ship it. Send it.", "Wait. Send it."),
                // The chat tone takes the last period off before the saved phrase goes in.
                ("My standard email closing. Send it.", target == chat ? "Draft. Send it" : "Draft. Send it."),
                ("My greeting. Send it.", nil), ("Ready? Send it.", nil),
                ("Проверь тесты. Enter.", nil), ("Ready. Um, send it.", nil)
            ]
            for (said, kept) in examples {
                let timed = said.split(separator: " ").enumerated().map { index, word in
                    let start = Int64(index) * 200
                    return TimedWordSpan(text: String(word), startMs: start, endMs: start + 180)
                }
                let draft = path.withoutReturn.run(said).output
                for run in [path.run(said), path.run(said, timedWords: timed, scoreSpan: { _, _, _ in nil })] {
                    if let kept {
                        XCTAssertTrue(draft.text.localizedCaseInsensitiveContains(kept), said)
                        XCTAssertEqual(run.output, draft, said)
                    } else {
                        XCTAssertEqual(run.output.command, .pressReturn, said)
                    }
                    XCTAssertEqual(run.provenance.finalText, run.output.text, said)
                }
            }
        }
    }

    // Exercise the app's actual shared-core + Mac wrapper, not just the target policy.
    // No real insert, mic, app lookup or keyboard events.
    func testAnOptedInAppCannotSubmitACommandCreatedByEditing() {
        let state = harness.makeState()
        let app = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                    processIdentifier: 301, localizedName: "Claude")
        let explicit = "Summarize the plan. Send it."
        XCTAssertNil(state.makePipeline(for: app).run(explicit).output.command)

        state.addReplacement(spoken: "blue envelope", written: "Send it", inflects: false)
        state.addReplacement(spoken: "алый конверт", written: "Отправь", inflects: false)
        let expanded = ["Summarize the plan. Blue envelope.", "Подготовь отчёт. Алый конверт."]
        for said in expanded {
            let written = state.makePipeline(for: app).run(said).output
            // Fixture check catches ineffective replacement, trailing punctuation and casing differences.
            XCTAssertNil(written.command)
            XCTAssertEqual(TrailingCommandParser.parse(written.text).command, .pressReturn, said)
        }

        state.setSendItEnabled(true, forBundleIdentifier: app.bundleIdentifier!)
        let pipeline = state.makePipeline(for: app)
        for said in expanded + [
            "Keep the exact phrase. “Send it.”",
            "Оставь фразу. «Отправь».",
            "Summarize the plan. Send it. Stop, scratch that.",
            "You can spend €47 only if both agree. “Send it.”",
            "Можешь потратить 32 евро, только если оба согласны. «Отправь».",
            "Send it.", "Отправь."
        ] {
            for output in [pipeline.run(said).output, pipeline.run(said, timedWords: [], scoreSpan: nil).output] {
                XCTAssertNil(output.command, said)
                if expanded.contains(said) {
                    XCTAssertEqual(TrailingCommandParser.parse(output.text).command, .pressReturn,
                                   "A replacement remains ordinary text, including the final words.")
                }
            }
        }
        for said in [explicit, "Подготовь отчёт. Отправь."] {
            XCTAssertEqual(pipeline.run(said).output.command, .pressReturn, said)
            XCTAssertEqual(pipeline.run(said, timedWords: [], scoreSpan: nil).output.command, .pressReturn, said)
        }
    }

    // A punctuation-bearing question about sending is not permission to send.
    // This covers the actual Mac shared core (terminal), the Mac wrapper (opt-in)
    // and the independent Swift specification. No system keys are generated.
    func testQuestionAboutSendingPreservesThePhraseInsteadOfSubmitting() {
        let state = harness.makeState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 301, localizedName: "Claude")
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal",
                                         processIdentifier: 303, localizedName: "Terminal")
        state.setSendItEnabled(true, forBundleIdentifier: chat.bundleIdentifier!)
        for (prefix, tail) in [
            ("Draft ready.", "Send it"), ("Draft ready.", "Press enter"),
            ("План готов.", "Отправить"), ("План готов.", "Отправь"),
            ("План готов.", "Enter"), ("План готов.", "Send it")
        ] {
            for punctuation in ["?", "?!", "!?"] {
                let text = "\(prefix) \(tail)\(punctuation)"
                let independent = TextPipeline(allowPressReturnCommand: true).process(text)
                XCTAssertNil(independent.command, text)
                XCTAssertTrue(independent.text.localizedCaseInsensitiveContains(tail), text)
                for target in [terminal, chat] {
                    let decision = state.sendItPolicy.evaluate(text: text, target: target)
                    XCTAssertFalse(decision.shouldSubmit, text)
                    XCTAssertEqual(decision.strippedText, text)
                    let path = state.makePipeline(for: target)
                    for o in [path.run(text).output, path.run(text, timedWords: [], scoreSpan: nil).output] {
                        XCTAssertNil(o.command, text)
                        XCTAssertTrue(o.text.localizedCaseInsensitiveContains(tail), text)
                    }
                }
            }
        }
        // A question in the body is fine. Only the last directive is tested.
        for text in ["Is the draft ready? Send it.", "План готов? Отправь."] {
            for target in [terminal, chat] {
                XCTAssertEqual(state.makePipeline(for: target).run(text).output.command, .pressReturn, text)
            }
        }
    }

    func testLiteralPricesAndQuotedSendStayInTheDraftInBothCores() {
        let state = harness.makeState()
        state.appendsTrailingSpace = false
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal",
                                         processIdentifier: 303, localizedName: "Terminal")
        // The Mac stack uses the shared core. Compare it with the Swift reference.
        let paths: [any TextProcessing] = [
            TextPipeline(allowPressReturnCommand: true),
            state.makePipeline(for: terminal)
        ]
        for path in paths {
            XCTAssertEqual(path.run("Quote this price for Monday. Send it.").output.command, .pressReturn)
            for phrase in [
                "Record both prices, 30 euros, no, 40 euros.",
                "Оставь обе цены. 15 евро, нет, 16 евро.",
                "Repeat verbatim the following words. You may add €30 only if the backup fails. Send it.",
                "Write verbatim. git status dash dash short. Send it.",
                "Quote this. 30 euros, no, 40 euros. Send it.",
                "Запиши дословно. План готов. Отправь.",
            ] {
                let words = phrase.split(separator: " ").enumerated().map { index, word in
                    let start = Int64(index) * 200
                    return TimedWordSpan(text: String(word), startMs: start, endMs: start + 180)
                }
                let timed = path.run(phrase, timedWords: words, scoreSpan: { _, _, _ in nil })
                for run in [path.run(phrase), timed] {
                    XCTAssertNil(run.output.command, phrase)
                    XCTAssertEqual(run.output.text, phrase, phrase)
                    XCTAssertEqual(run.provenance.finalText, phrase, phrase)
                }
            }
        }
    }

    func testRecoveredWordsUseTheSameTargetWithoutReturn() {
        let state = harness.makeState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 301, localizedName: "Claude")
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal",
                                         processIdentifier: 303, localizedName: "Terminal")
        state.setSendItEnabled(true, forBundleIdentifier: chat.bundleIdentifier!)
        for target in [terminal, chat] {
            let path = state.makePipeline(for: target)
            for (text, tail) in [("Draft ready. Send it.", "Send it"), ("План готов. Отправь.", "Отправь")] {
                XCTAssertEqual(path.run(text).output.command, .pressReturn)
                let words = path.withoutReturn
                for run in [words.run(text), words.run(text, timedWords: [], scoreSpan: nil)] {
                    XCTAssertNil(run.output.command)
                    XCTAssertTrue(run.output.text.localizedCaseInsensitiveContains(tail))
                    XCTAssertEqual(run.provenance.finalText, run.output.text)
                }
                let ordinary = "Name the file. New line."
                XCTAssertEqual(words.run(ordinary), path.run(ordinary))
                XCTAssertEqual(path.run(text).output.command, .pressReturn)
            }
        }
    }

    func testEditingCannotCreateASendCommandInAnEnabledChat() {
        let state = harness.makeState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 301, localizedName: "Claude")
        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        state.addReplacement(spoken: "acme", written: "Acme Inc.")
        state.addReplacement(spoken: "cobalt", written: "Отправь")
        let path = state.makePipeline(for: chat)
        // Cover ordinary dictation and the timed path with an unavailable score.
        for (text, retained) in [
            ("Fix the failing test. Send it. Stop, scratch that.", "Send it"),
            ("Draft ready. Send it. Not yet. Scratch that.", "Send it"),
            ("Tell acme send it", "send it"),
            ("План готов. Cobalt.", "Отправь"),
            ("Um. Send it.", "Send it"),
            ("Send it?", "Send it"),
            ("I want you to press enter.", "press enter"),
            ("Попроси их отправить.", "отправить"),
            ("Ready. “Send it.”", "Send it"),
            ("План готов. «Отправь»", "Отправь"),
            ("План готов. Press enter?", "Press enter"),
            ("Ready. Отправить?", "Отправить"),
        ] {
            let words = text.split(separator: " ").enumerated().map { index, word in
                let start = Int64(index) * 200
                return TimedWordSpan(text: String(word), startMs: start, endMs: start + 180)
            }
            let timed = path.run(text, timedWords: words, scoreSpan: { _, _, _ in nil })
            for run in [path.run(text), timed] {
                XCTAssertNil(run.output.command, text)
                XCTAssertTrue(run.output.text.localizedCaseInsensitiveContains(retained), text)
                XCTAssertEqual(run.provenance.finalText, run.output.text, text)
            }
        }
    }

    func testSpokenReturnUsesTheSelectedAppsAndBothLanguages() {
        let state = harness.makeState()
        for app in SendItTargetPolicy.defaultOptInAppCatalog {
            let target = TargetApplication(bundleIdentifier: app.bundleIdentifier, processIdentifier: 301,
                                           localizedName: app.displayName)
            let text = "Ready? Send it."
            XCTAssertNil(state.makePipeline(for: target).run(text).output.command, app.displayName)
            state.setSendItEnabled(true, forBundleIdentifier: app.bundleIdentifier)
            let path = state.makePipeline(for: target)
            for input in [text, "План готов. Отправь.", "План готов. Press enter.", "Draft ready. Um, send it."] {
                XCTAssertEqual(path.run(input).output.command, .pressReturn, "\(app.displayName) • \(input)")
            }
            state.setSendItEnabled(false, forBundleIdentifier: app.bundleIdentifier)
            XCTAssertNil(state.makePipeline(for: target).run(text).output.command, app.displayName)
        }
    }

    func testSendItEverywherePerAppOptIn() {
        let state = harness.makeState()
        let claude = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop", processIdentifier: 301, localizedName: "Claude")
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal", processIdentifier: 303, localizedName: "Terminal")

        // Terminals enabled by default; Claude requires explicit opt-in
        XCTAssertTrue(state.sendItPolicy.isEnabled(for: terminal))
        XCTAssertFalse(state.sendItPolicy.isEnabled(for: claude))

        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        XCTAssertTrue(state.sendItPolicy.isEnabled(for: claude))
        let decision = state.sendItPolicy.evaluate(text: "Summarize the diff. Send it.", target: claude)
        XCTAssertTrue(decision.shouldSubmit)
        XCTAssertEqual(decision.strippedText, "Summarize the diff.")

        // Mid-sentence occurrence NEVER submits
        let midSentence = state.sendItPolicy.evaluate(text: "I will send it tomorrow", target: claude)
        XCTAssertFalse(midSentence.shouldSubmit)
    }

    // MARK: - 12. #19 Offline Translate Mode

    func testOfflineTranslateModeAvailabilityAndBridge() async throws {
        final class FakeTranslator: OfflineTranslating, @unchecked Sendable {
            var availability: OfflineTranslationAvailability = .available
            func translate(_ text: String, targetLanguageCode: String) async throws -> String {
                guard availability == .available else { throw OfflineTranslationError.unavailable(availability.userMessage) }
                return "[\(targetLanguageCode)] \(text)"
            }
        }

        let translator = FakeTranslator()
        let state = harness.makeState()
        state.offlineTranslator = translator

        let entry = HistoryEntry(date: Date(), text: "Привет мир", audioFileName: nil)
        await state.translateHistoryEntryAsync(entry, to: "en")
        XCTAssertEqual(state.translations[entry.id], AppState.Translation(text: "[en] Привет мир", language: "en"))
        XCTAssertNil(state.shapeProblem)

        // Unavailable OS / language pack surfaces clean offline message
        translator.availability = .languagePackRequired
        await state.translateHistoryEntryAsync(entry, to: "es")
        XCTAssertEqual(state.shapeProblem?.entryID, entry.id, "said on that dictation, not on every one")
        XCTAssertEqual(state.shapeProblem?.message, OfflineTranslationAvailability.languagePackRequired.userMessage)
    }

    // MARK: - 13. Your numbers

    func testADictationIsCountedAndItsWordsAreNot() throws {
        let state = harness.makeState()
        state.countDictation(text: "One two three four five six seven eight nine ten", audioSeconds: 4)
        state.countDictation(text: "…", audioSeconds: 4)
        XCTAssertEqual(state.rambleStats.totalTakes, 1, "nothing was said in the second one")
        XCTAssertEqual(state.rambleStats.totalWords, 10)
        let kept = try LocalFile.read(XCTUnwrap(state.rambleStatsStore).fileURL)
        XCTAssertFalse(String(decoding: kept, as: UTF8.self).contains("seven"))
    }

    // MARK: - 14.    // MARK: - 14. #21 Moment Flags (⌘M + Waveform Markers)

    func testMomentFlagsShortcutWaveformPositionsAndRecordingFilter() throws {
        let state = harness.makeState()
        let recordingID = UUID()
        let flag1 = state.dropMomentFlag(label: "Pricing decision", at: 30, itemID: recordingID)
        let flag2 = state.dropMomentFlag(label: "Launch date", at: 90, itemID: recordingID)
        XCTAssertNotNil(flag1)
        XCTAssertNotNil(flag2)

        let timeline = MomentFlagTimeline(flags: state.momentFlags(for: recordingID))
        let positions = timeline.normalizedPositions(totalDuration: 120)
        XCTAssertEqual(positions.count, 2)
        XCTAssertEqual(positions[0].position, 0.25, accuracy: 0.001)
        XCTAssertEqual(positions[1].position, 0.75, accuracy: 0.001)

        // Persistence survives relaunch
        let relaunched = harness.makeState()
        XCTAssertEqual(relaunched.momentFlags(for: recordingID).count, 2)
    }

    // MARK: - 15. Search in History

    func testOneSearchFindsDictationsAndWholeRecordings() async throws {
        let state = harness.makeState()
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        _ = try store.record(text: "We chose PostgreSQL for analytics", audio: nil, limit: 10, durationSeconds: 2.0, words: [])
        state.reloadHistoryForTests()

        let meetingStore = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let meetingID = UUID()
        try meetingStore.write(MeetingRecordingMetadata(
            id: meetingID, startedAt: Date(), duration: 95, title: "Architecture Review",
            systemAudio: SystemAudioSummary(wasRequested: true)
        ))
        try meetingStore.write(MeetingTranscript(utterances: [
            MeetingUtterance(channel: .microphone, start: 3, end: 9, text: "Let’s begin."),
            MeetingUtterance(channel: .system, start: 42, end: 52, text: "Релиз мобильного приложения запланирован на вторник."),
        ]), for: meetingID)
        state.reloadRecordings()

        let dictation = await state.searchHistory("analytics postgresql")
        XCTAssertEqual(dictation?.exact.map(\.id), state.history.map(\.id))
        XCTAssertNil(dictation?.exact.first?.passage.startSeconds, "a dictation opens as a whole")

        let recording = await state.searchHistory("что мы говорили про релиз во вторник")
        XCTAssertEqual(recording?.exact.map(\.id), [meetingID])
        XCTAssertEqual(recording?.exact.first?.passage.startSeconds, 42, "when that line was said")

        let named = await state.searchHistory("architecture")
        XCTAssertEqual(named?.exact.map(\.id), [meetingID], "a recording is found by its name too")
        let nothing = await state.searchHistory("   ")
        XCTAssertEqual(nothing, RecallResults.none)
    }

    /// Later searches read only what changed, so a take that was fixed,
    /// deleted or added since the last one has to be seen.
    func testASearchSeesWhatChangedSinceTheLastOne() async throws {
        let recall = RambleRecall()
        let first = HistoryEntry(date: Date(), text: "The harbour opens on Friday", audioFileName: nil)
        let second = HistoryEntry(date: Date(), text: "Buy lemons and bread", audioFileName: nil)
        func search(_ query: String, _ history: [HistoryEntry]) async -> [UUID]? {
            let library = RambleRecall.Library(history: history, recordings: [], transcripts: [:])
            return await recall.find(query, in: library)?.exact.map(\.id)
        }
        var found = await search("harbour", [first])
        XCTAssertEqual(found, [first.id])
        found = await search("lemons", [second, first])
        XCTAssertEqual(found, [second.id], "added")
        let fixed = HistoryEntry(id: second.id, date: second.date, text: "Buy oranges and bread", audioFileName: nil)
        found = await search("lemons", [fixed, first])
        XCTAssertEqual(found, [], "fixed")
        found = await search("oranges", [fixed, first])
        XCTAssertEqual(found, [second.id])
        found = await search("harbour", [fixed])
        XCTAssertEqual(found, [], "deleted")
        await recall.forget()
        found = await search("oranges", [fixed])
        XCTAssertEqual(found, [second.id], "read again after it was forgotten")
    }

    /// The words changed while the search was running: it stops, and the
    /// main thread never waits for it.
    func testAReplacedSearchStopsAndTheMainThreadStaysFree() async throws {
        let words = ["ship", "quiet", "build", "after", "lunch", "window", "river", "table", "green", "paper"]
        let history = (0..<5_000).map { (take: Int) -> HistoryEntry in
            let said = (0..<45).map { (place: Int) -> String in
                "\(words[(take * 7 + place * place) % words.count])\(place * take % 97)"
            }
            let date = Date(timeIntervalSince1970: Double(take) * 600)
            return HistoryEntry(date: date, text: said.joined(separator: " "), audioFileName: nil)
        }
        let library = RambleRecall.Library(history: history, recordings: [], transcripts: [:])
        let recall = RambleRecall()

        let replaced = Task { await recall.find("quiet river", in: library) }
        replaced.cancel()
        let stopped = await replaced.value
        XCTAssertNil(stopped)

        let clock = ContinuousClock()
        var isDone = false
        let started = clock.now
        let search = Task {
            let results = await recall.find("quiet river", in: library)
            isDone = true
            return results
        }
        var longestWait = Duration.zero
        while !isDone {
            let before = clock.now
            try await Task.sleep(for: .milliseconds(2))
            longestWait = max(longestWait, clock.now - before)
        }
        let whole = clock.now - started
        let results = await search.value
        XCTAssertFalse(results?.isEmpty ?? true)
        print("search: 5000 takes, the first search \(whole), longest wait on the main thread \(longestWait)")
        XCTAssertLessThan(longestWait, whole / 2)
    }

    // MARK: - 16. #40 Hardware Triggers

    func testMouseButtonsAndClickerStartAndStop() throws {
        // Hardware Triggers: Back and Forward, reject 0/1/2, bluetooth clicker
        let triggers = HardwareTriggerController(defaults: harness.defaults)
        triggers.setMouseSideButtonsEnabled(true)
        triggers.setBluetoothClickerEnabled(true)

        // Primary mouse buttons 0, 1, 2 are NEVER hijacked
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 0), timestamp: 1), isRecording: false), .ignore)
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 1), timestamp: 1), isRecording: false), .ignore)
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 2), timestamp: 1), isRecording: false), .ignore)

        // Back ("Button 4", number 3) is held to talk
        XCTAssertEqual(
            triggers.process(.down(source: .mouseSideButton(buttonNumber: 3), timestamp: 2), isRecording: false),
            .start(handsFree: false)
        )
        XCTAssertEqual(
            triggers.process(.up(source: .mouseSideButton(buttonNumber: 3), timestamp: 3), isRecording: true),
            .stop
        )

        // Forward ("Button 5", number 4) does the same
        XCTAssertEqual(
            triggers.process(.down(source: .mouseSideButton(buttonNumber: 4), timestamp: 4), isRecording: false),
            .start(handsFree: false)
        )
        XCTAssertEqual(
            triggers.process(.up(source: .mouseSideButton(buttonNumber: 4), timestamp: 5), isRecording: true),
            .stop
        )

        // Bluetooth clicker = tap to toggle hands-free
        XCTAssertEqual(
            triggers.process(.down(source: .bluetoothClicker(keyCode: 0x74), timestamp: 6), isRecording: false),
            .start(handsFree: true)
        )
        XCTAssertEqual(
            triggers.process(.down(source: .bluetoothClicker(keyCode: 0x74), timestamp: 8), isRecording: true),
            .stop
        )

        // The middle button is a click like any other: it is not ours to keep.
        func press(_ button: CGMouseButton.RawValue, _ type: CGEventType) throws -> CGEvent {
            let event = try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .center
            ))
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
            return event
        }
        XCTAssertFalse(triggers.handleMouseEvent(try press(2, .otherMouseDown)))
        XCTAssertTrue(triggers.handleMouseEvent(try press(3, .otherMouseDown)), "Back must not reach the browser")
        XCTAssertTrue(triggers.handleMouseEvent(try press(3, .otherMouseUp)))

        // Bindings persist across relaunch
        let reloadedTriggers = HardwareTriggerController(defaults: harness.defaults)
        XCTAssertTrue(reloadedTriggers.isMouseSideButtonsEnabled)
        XCTAssertTrue(reloadedTriggers.isBluetoothClickerEnabled)
    }

    /// 0.64 saved the side buttons one number too high, so Back did nothing and
    /// Forward did what Back should. A pedal it saved was never listened to.
    func testTriggersSavedByAnEarlierVersionAreReadAsBackAndForward() throws {
        let saved = [
            HardwareTriggerBinding(source: .mouseSideButton(buttonNumber: 4), gesture: .holdToTalk),
            HardwareTriggerBinding(source: .mouseSideButton(buttonNumber: 5), gesture: .holdToTalk),
            HardwareTriggerBinding(source: .hidFootPedal(usagePage: 1, usage: 6), gesture: .holdToTalk),
            HardwareTriggerPolicy.bluetoothClickerDefault(),
        ]
        harness.defaults.set(try JSONEncoder().encode(saved), forKey: HardwareTriggerController.bindingsKey)
        let triggers = HardwareTriggerController(defaults: harness.defaults)
        XCTAssertEqual(triggers.policy.bindings.map(\.source), [
            .bluetoothClicker(keyCode: 0x74),
            .mouseSideButton(buttonNumber: 3),
            .mouseSideButton(buttonNumber: 4),
        ])
        XCTAssertEqual(
            triggers.process(.down(source: .mouseSideButton(buttonNumber: 4), timestamp: 1), isRecording: false),
            .start(handsFree: false)
        )
    }

    /// The play key is a toggle. Sent while only a call makes sound, it starts
    /// the music somebody had paused for the call.
    func testOnlyAPlayerThatIsPlayingIsPaused() {
        func playing(_ id: String?, microphone: Bool = false) -> AudioProcess {
            AudioProcess(bundleID: id, isPlaying: true, isUsingMicrophone: microphone)
        }
        func listening(_ id: String) -> AudioProcess {
            AudioProcess(bundleID: id, isPlaying: false, isUsingMicrophone: true)
        }
        XCTAssertTrue(PausableMedia.isPlaying([playing("com.spotify.client")]))
        XCTAssertTrue(PausableMedia.isPlaying([playing("com.apple.Music")]))
        XCTAssertTrue(PausableMedia.isPlaying([playing("com.spotify.client.helper")]))
        XCTAssertTrue(PausableMedia.isPlaying([playing("us.zoom.xos", microphone: true), playing("com.apple.Music")]))

        XCTAssertFalse(PausableMedia.isPlaying([]))
        XCTAssertFalse(PausableMedia.isPlaying([listening("com.spotify.client")]))
        XCTAssertFalse(PausableMedia.isPlaying([playing("us.zoom.xos", microphone: true)]))
        XCTAssertFalse(PausableMedia.isPlaying([playing("com.apple.PowerChime"), playing(nil)]))
        // A tab that was paused a moment ago looks exactly like one that plays.
        XCTAssertFalse(PausableMedia.isPlaying([playing("com.google.Chrome.helper")]))
        XCTAssertFalse(PausableMedia.isPlaying([playing("com.apple.WebKit.GPU")]))
    }

    // MARK: - 17. Polish Regression Suite (Spacebar, Idle Cleanup, Literal, Offline Translate, Clicker, A2DP Notice, Continuity UTI)

    func testHandsFreeDelaySurvivesRelaunchWithoutOptingAnyoneIn() {
        let state = harness.makeState()
        XCTAssertEqual(state.handsFreeEnd, .manual)
        XCTAssertFalse(state.stopsOnSilence)
        state.handsFreeEnd = .thirty
        XCTAssertTrue(harness.defaults.bool(forKey: "stopsOnSilence"))
        XCTAssertEqual(harness.makeState().handsFreeEnd, .thirty)
        state.handsFreeEnd = .manual
        XCTAssertFalse(harness.makeState().stopsOnSilence)
        state.stopsOnSilence = true
        XCTAssertEqual(state.handsFreeEnd, .thirty)
        state.handsFreeEnd = .five
        XCTAssertEqual(harness.makeState().handsFreeEnd, .five)
    }

    func testTheHandsFreeTipLeavesTheFnWarningInPlace() {
        let state = harness.makeState()
        state.hotkey = .rightOption
        XCTAssertEqual(KeyRow(state: state).hint, L10n.mac("Press twice to start hands-free. Press once more to finish."))
        state.hotkey = .fn
        XCTAssertNotNil(state.hotkeyWarning)
        XCTAssertEqual(KeyRow(state: state).hint, state.hotkeyWarning)
    }

    func testQuietNeverEndsDictationWhileHoldingTheKey() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        state.handsFreeEnd = .five
        harness.monitor.onPress?()
        await settle()
        XCTAssertFalse(state.isHandsFreeActive)
        let t = ContinuousClock.now
        state.registerInputLevel(0.3, at: t)
        state.registerInputLevel(0, at: t + .seconds(1))
        state.registerInputLevel(0, at: t + .seconds(65))
        await settle()
        XCTAssertEqual(state.dictationState, .listening)
        state.cancelCurrentDictation()
        await settle()
    }

    /// A busy main actor may get a quiet frame just before the speaker
    /// resumes. Deliver all three callbacks before it handles the first.
    func testResumingSpeechInAQueuedLevelUpdateKeepsHandsFreeOpen() async throws {
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: "stopsOnSilence")
        var callback: (@Sendable ([Float]) -> Void)?
        harness.makeCaptureOverride = { [capture = harness.capture] _, _, level, _, _ in
            callback = level
            return capture
        }
        let state = harness.makeState()
        let level = try XCTUnwrap(callback)
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertEqual(state.dictationState, .listening)
        let t = ContinuousClock.now
        state.registerInputLevel(0.4, at: t - .seconds(3))
        state.registerInputLevel(0, at: t - .milliseconds(2_050))
        level([0])
        level([-0.3, 0])
        level([0])
        await settle()
        XCTAssertEqual(state.dictationState, .listening, "The speaker just started talking again")
        let quiet = ContinuousClock.now
        state.registerInputLevel(0, at: quiet)
        state.registerInputLevel(0, at: quiet + .seconds(2))
        await settle()
        XCTAssertEqual(state.dictationState, .idle)
    }

    func testQueuedSpeechBeforePauseCannotStartTheResumedTimer() async throws {
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: "stopsOnSilence")
        var callback: (@Sendable ([Float]) -> Void)?
        harness.makeCaptureOverride = { [capture = harness.capture] _, _, level, _, _ in
            callback = level
            return capture
        }
        let state = harness.makeState()
        let level = try XCTUnwrap(callback)
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertEqual(state.dictationState, .listening)
        level([0.3])
        let start = Date()
        XCTAssertTrue(state.handleHandsFreeSpacebar(at: start))
        XCTAssertTrue(state.handleHandsFreeSpacebar(at: start.addingTimeInterval(20)))
        await settle()
        let t = ContinuousClock.now
        state.registerInputLevel(0, at: t)
        state.registerInputLevel(0, at: t + .seconds(3))
        await settle()
        XCTAssertEqual(state.dictationState, .listening, "No speech since resuming")
        state.cancelCurrentDictation()
        await settle()
    }

    /// Use a fake microphone and move the sample clock instead of sleeping.
    func testHandsFreeRespectsTheChosenThinkingPause() async throws {
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: "stopsOnSilence")
        harness.defaults.set(10, forKey: "handsFreeSilenceSeconds")
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertEqual(state.dictationState, .listening)
        let t = ContinuousClock.now
        state.registerInputLevel(0.3, at: t)
        state.registerInputLevel(0, at: t + .milliseconds(100))
        state.registerInputLevel(0, at: t + .seconds(10))
        await settle()
        XCTAssertEqual(state.dictationState, .listening, "9.9 seconds of quiet")
        state.registerInputLevel(0, at: t + .milliseconds(10_100))
        for _ in 0..<400 where state.dictationState != .idle {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .idle, "10 seconds of quiet end the take")
    }

    /// Pausing can stop level callbacks altogether. No silent frame is
    /// guaranteed between pause and resume.
    func testAHandsFreePauseWithoutSamplesClearsThePreviousQuiet() async throws {
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: "stopsOnSilence")
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onDoubleTap?()
        await settle()
        let t = ContinuousClock.now
        state.registerInputLevel(0.3, at: t)
        state.registerInputLevel(0, at: t + .seconds(1))
        let start = Date()
        XCTAssertTrue(state.handleHandsFreeSpacebar(at: start))
        XCTAssertTrue(state.handleHandsFreeSpacebar(at: start.addingTimeInterval(30)))
        state.registerInputLevel(0, at: t + .seconds(32))
        await settle()
        XCTAssertEqual(state.dictationState, .listening)
        state.cancelCurrentDictation()
        await settle()
    }

    func testSpacebarPauseIgnoresModifierChordsAndResistsSilenceStopWhilePaused() async throws {
        // 1. GlobalHotkeyMonitor must NOT trigger onSpacebar when modifiers (Cmd/Ctrl/Opt/Shift) are held.
        let source = FakeHotkeyEventSource()
        let monitor = GlobalHotkeyMonitor(source: source, hotkey: .rightCommand)
        monitor.isHandsFreeActive = true
        var spacebarCount = 0
        monitor.onSpacebar = {
            spacebarCount += 1
            return true
        }
        monitor.start()

        let disallowedModifiers: [NSEvent.ModifierFlags] = [.command, .control, .option, .shift]
        for mod in disallowedModifiers {
            source.sendKeyDown(HotkeyEvent(keyCode: UInt16(kVK_Space), rawFlags: mod.rawValue, at: Date()))
        }
        XCTAssertEqual(spacebarCount, 0, "Modifier+Space shortcuts (Spotlight, Input Switch, etc.) must never pause dictation")

        // Bare Spacebar fires onSpacebar cleanly.
        source.sendKeyDown(HotkeyEvent(keyCode: UInt16(kVK_Space), rawFlags: 0, at: Date()))
        XCTAssertEqual(spacebarCount, 1)

        // 2. Pausing a hands-free ramble must prevent stopsOnSilence from ending recording.
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        state.stopsOnSilence = true

        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertEqual(state.dictationState, .listening)

        let t0 = ContinuousClock.now
        state.registerInputLevel(0.25, at: t0)
        state.registerInputLevel(0.0, at: t0 + .milliseconds(200))
        XCTAssertEqual(state.dictationState, .listening)

        XCTAssertTrue(state.handleHandsFreeSpacebar(at: Date()))
        XCTAssertTrue(state.isRamblePaused)

        // Long silence while paused MUST NOT trigger silence stop.
        state.registerInputLevel(0.0, at: t0 + .seconds(5))
        state.registerInputLevel(0.0, at: t0 + .seconds(15))
        await settle()
        XCTAssertEqual(state.dictationState, .listening)
        XCTAssertTrue(state.isRamblePaused)

        // Resuming starts a fresh silence window (no immediate stop from pre-pause speech).
        XCTAssertTrue(state.handleHandsFreeSpacebar(at: Date().addingTimeInterval(2)))
        XCTAssertFalse(state.isRamblePaused)
        state.registerInputLevel(0.0, at: t0 + .seconds(20))
        await settle()
        XCTAssertEqual(state.dictationState, .listening)

        // After hearing speech again and >2s of silence while unpaused, stopsOnSilence finishes the take.
        state.registerInputLevel(0.25, at: t0 + .seconds(21))
        state.registerInputLevel(0.0, at: t0 + .seconds(21.1))
        state.registerInputLevel(0.0, at: t0 + .seconds(24))
        for _ in 0..<200 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .idle)

        // 3. SystemSpacebarPauseInterceptor must not have a self-retain cycle.
        weak var weakInterceptor: SystemSpacebarPauseInterceptor?
        do {
            let interceptor = SystemSpacebarPauseInterceptor()
            weakInterceptor = interceptor
            interceptor.onSpacebar = { true }
            interceptor.setActive(true)
            interceptor.stop()
        }
        XCTAssertNil(weakInterceptor, "SystemSpacebarPauseInterceptor must deallocate cleanly with no retain cycle")
    }

    func testIdleCleanupResetsPauseStateAndCheckpointTimer() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertEqual(state.dictationState, .listening)

        XCTAssertTrue(state.handleHandsFreeSpacebar(at: Date()))
        XCTAssertNil(state.dropMomentFlag(label: "Price", at: 3.5), "a dictation has no flags, a recording does")
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertEqual(state.ramblePauseState.phase, .paused)
        XCTAssertNotNil(state.recoveryCheckpointTask)

        // Abrupt abort transitions straight to .idle without calling finishRambleSessionTracking.
        harness.monitor.onAbortShortcut?()
        for _ in 0..<200 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertFalse(state.isRamblePaused)
        XCTAssertEqual(state.ramblePauseState.phase, .idle)
        XCTAssertNil(state.recoveryCheckpointTask)
    }

    /// A dictation is written as it was said, whatever its last words are.
    func testAnOrdinaryTakeIsNeverReshaped() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        try await dictate("Ship the beta. Fix the audio bug as bullets.", state)
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(entry.text, "Ship the beta. Fix the audio bug as bullets.")
        XCTAssertNil(state.shapedRambles[entry.id])
    }

    func testHistoryRetentionNeverSkipsCrashRecoveryCheckpoints() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        state.historyRetention = .never

        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertEqual(state.dictationState, .listening)

        state.recordRecoveryCheckpoint(partialTranscript: "Ephemeral words when history is off.")
        XCTAssertTrue(state.handleHandsFreeSpacebar(at: Date()))
        state.cancelCurrentDictation()
        await settle()

        XCTAssertTrue(state.pendingRecoveryDrafts.isEmpty)
        let relaunched = harness.makeState()
        XCTAssertTrue(relaunched.pendingRecoveryDrafts.isEmpty)
    }

    func testOfflineTranslatorInfersLatinLanguagesWithoutAssumingRussian() {
        let french = SystemOfflineTranslator.inferredSourceLanguage(
            for: "Bonjour tout le monde, comment allez-vous aujourd'hui ?",
            fallbackTarget: "en"
        )
        XCTAssertEqual(french.languageCode?.identifier, "fr")

        let german = SystemOfflineTranslator.inferredSourceLanguage(
            for: "Guten Morgen, wie geht es Ihnen heute?",
            fallbackTarget: "en"
        )
        XCTAssertEqual(german.languageCode?.identifier, "de")

        let spanish = SystemOfflineTranslator.inferredSourceLanguage(
            for: "Hola amigos, ¿cómo están todos hoy?",
            fallbackTarget: "en"
        )
        XCTAssertEqual(spanish.languageCode?.identifier, "es")

        let english = SystemOfflineTranslator.inferredSourceLanguage(
            for: "Hello world, how are you doing today?",
            fallbackTarget: "en"
        )
        XCTAssertEqual(english.languageCode?.identifier, "en")

        let russian = SystemOfflineTranslator.inferredSourceLanguage(
            for: "Привет мир, как твои дела сегодня?",
            fallbackTarget: "en"
        )
        XCTAssertEqual(russian.languageCode?.identifier, "ru")

        let hebrew = SystemOfflineTranslator.inferredSourceLanguage(
            for: "שלום עולם, מה שלומך היום?",
            fallbackTarget: "en"
        )
        XCTAssertEqual(hebrew.languageCode?.identifier, "he")
    }

    /// Every permission poll asks for the monitors again. While no button is
    /// chosen, that must not cost a question to the system each time.
    func testHardwareTriggersAskTheSystemNothingAtRest() {
        var questions = 0
        let controller = HardwareTriggerController(defaults: harness.defaults, isTrusted: {
            questions += 1
            return false
        })
        for _ in 0..<5 { controller.startMonitoringIfNeeded(accessibilityTrusted: true) }
        XCTAssertEqual(questions, 0)

        controller.setBluetoothClickerEnabled(true)
        XCTAssertEqual(questions, 1, "a chosen button is started, and for that the system is asked")
    }

    func testHardwareClickerIgnoresKeyRepeatsAndModifierChords() throws {
        let controller = HardwareTriggerController(defaults: harness.defaults)
        controller.setBluetoothClickerEnabled(true, keyCode: 0x74)
        var commands: [HardwareTriggerCommand] = []
        controller.onCommand = { commands.append($0) }

        // Key-repeat events while holding PageUp must be ignored.
        let repeatEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.function],
            timestamp: 1.0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: true,
            keyCode: 0x74
        ))
        controller.handleClickerKeyEvent(repeatEvent)
        XCTAssertTrue(commands.isEmpty)

        // Modifier chords (Cmd, Ctrl, Opt + PageUp) must be ignored.
        for mod: NSEvent.ModifierFlags in [.command, .control, .option] {
            let chord = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [mod, .function],
                timestamp: 2.0,
                windowNumber: 0,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 0x74
            ))
            controller.handleClickerKeyEvent(chord)
        }
        XCTAssertTrue(commands.isEmpty)

        // Bare PageUp (including system .function flag) triggers cleanly.
        let bareDown = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.function],
            timestamp: 3.0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 0x74
        ))
        controller.handleClickerKeyEvent(bareDown)
        XCTAssertEqual(commands, [.start(handsFree: true)])

        // KeyUp must be handled cleanly without crashing on NSEvent.isARepeat.
        let bareUp = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: [.function],
            timestamp: 3.1,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 0x74
        ))
        controller.handleClickerKeyEvent(bareUp)
        XCTAssertEqual(commands.count, 1)
    }

    func testInputDeviceNoticeStillWarnsWhenChosenMicUnpluggedUnderA2DPShield() {
        // Chosen USB mic is unplugged, while A2DP Shield resolves a built-in fallback device ID (88).
        harness.inputDevices = { _ in nil }
        harness.protectedInputDeviceOverride = { _ in AudioDeviceID(88) }
        let state = harness.makeState()
        state.inputDeviceUID = "unplugged-usb-mic"

        XCTAssertEqual(state.preferredInputDeviceID, AudioDeviceID(88))
        XCTAssertNotNil(
            state.inputDeviceNotice,
            "Unplugged chosen mic must still surface a notice even when A2DP Shield supplies a fallback"
        )

        // Once the chosen mic IS connected, notice clears.
        harness.inputDevices = { uid in uid == "connected-usb-mic" ? AudioDeviceID(42) : nil }
        let connectedState = harness.makeState()
        connectedState.inputDeviceUID = "connected-usb-mic"
        XCTAssertEqual(connectedState.preferredInputDeviceID, AudioDeviceID(42))
        XCTAssertNil(connectedState.inputDeviceNotice)
    }
}

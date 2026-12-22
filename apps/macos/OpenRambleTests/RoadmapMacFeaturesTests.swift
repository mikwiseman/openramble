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

    // MARK: - 2. #4 AirPods A2DP Shield, Auto-Pause Media & 400 ms Pre-Roll

    func testAirPodsA2DPShieldAutoPauseMediaAndPreRoll() {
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
        final class FakeMediaDriver: MediaTransportDriving, @unchecked Sendable {
            var playing = true
            var route: MediaOutputRoute = .bluetooth
            var pauseCount = 0
            var resumeCount = 0
            func isMediaActivelyPlaying() -> Bool { playing }
            func activeOutputRoute() -> MediaOutputRoute { route }
            func sendPause() { pauseCount += 1; playing = false }
            func sendResume() { resumeCount += 1; playing = true }
        }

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

        // 400 ms Pre-Roll ring buffer prepends audio cleanly
        let preRoll = PreRollAudioCoordinator()
        preRoll.isEnabled = true
        let leading = [Float](repeating: 0.25, count: 6_400)
        preRoll.ingest(leading)
        let body = [Float](repeating: 0.5, count: 1_600)
        let combined = preRoll.prependToTake(body)
        XCTAssertEqual(combined.count, 8_000)
        XCTAssertEqual(combined.first ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertEqual(combined.last ?? 0, 0.5, accuracy: 0.0001)

        // Disabled pre-roll leaves audio unchanged
        preRoll.isEnabled = false
        preRoll.ingest(leading)
        XCTAssertEqual(preRoll.prependToTake(body).count, 1_600)
    }

    // MARK: - 3. #5 True Whisper Mode

    func testWhisperModeAppliesGainProcessorAndOverlayBadge() {
        let state = harness.makeState()
        XCTAssertFalse(state.whisperModeEnabled)
        XCTAssertEqual(state.activeWhisperCalibration.mode, .standard)

        state.whisperModeEnabled = true
        XCTAssertTrue(harness.defaults.bool(forKey: "whisperModeEnabled"))
        XCTAssertEqual(state.activeWhisperCalibration.mode, .whisper)

        // Quiet whispered speech (~ -52 dBFS) in quiet room (~ -80 dBFS) gets lifted cleanly
        let sampleCount = 16_000
        var whispered = [Float](repeating: 0.0001, count: sampleCount)
        for i in 3_200..<12_800 {
            whispered[i] = 0.0025 * sin(Float(i) * 0.15)
        }
        let processed = state.preprocessAudioForRecognition(whispered)
        let peakBefore = whispered.map(abs).max() ?? 0
        let peakAfter = processed.map(abs).max() ?? 0
        XCTAssertGreaterThan(peakAfter, peakBefore * 2.0)
        XCTAssertLessThan(peakAfter, 0.99)
        XCTAssertEqual(state.lastWhisperReport?.calibrationMode, .whisper)

        // Overlay shows subtle Whisper badge when active
        let overlay = OverlayContent.make(state: .listening, notice: nil, elapsed: 2, isWhisperMode: true)
        XCTAssertTrue(overlay.isWhisperMode)
    }

    // MARK: - 4. #6 Zero-Config Git Repo Context (@file + Spoken Shell Idioms)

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
        let notes = TargetApplication(bundleIdentifier: "com.apple.Notes", processIdentifier: 102, localizedName: "Notes")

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

        // Post-processing applies @file + shell idioms ONLY in Terminal/IDE
        let terminalResult = state.applyRoadmapPostProcessing(
            to: "open KestrelRouter.swift and run git push force with lease dash dash dry run",
            target: terminal
        )
        XCTAssertTrue(terminalResult.contains("@Sources/Engine/KestrelRouter.swift"), "got: \(terminalResult)")
        XCTAssertTrue(terminalResult.contains("git push --force-with-lease"), "got: \(terminalResult)")
        XCTAssertTrue(terminalResult.contains("--dry-run"), "got: \(terminalResult)")

        // Non-coding app skips @file and shell idioms
        let notesResult = state.applyRoadmapPostProcessing(
            to: "open KestrelRouter.swift and run git push force with lease",
            target: notes
        )
        XCTAssertFalse(notesResult.contains("@Sources/Engine/KestrelRouter.swift"))
        XCTAssertFalse(notesResult.contains("--force-with-lease"))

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

    // MARK: - 7. #10 Zero-Cloud Continuity Pack (.ramblepack)

    func testContinuityBundleExportAndImportRoundTrip() throws {
        let exporter = harness.makeState()
        exporter.addDictionaryWord(written: "Bauspiel", heardAs: "bow speel")
        exporter.addSnippet(trigger: "my site", expansion: "https://openramble.org")
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        let entries = try store.record(text: "Continuity pack keeps Mac and iPhone aligned offline.", audio: nil, limit: 10)
        exporter.reloadHistoryForTests()
        let entry = try XCTUnwrap(entries.first)
        _ = exporter.dropMomentFlag(label: "Key decision", at: 4.2, itemID: entry.id)

        let packURL = harness.root.appending(path: "transfer.ramblepack")
        let sha = try exporter.exportContinuityBundle(to: packURL)
        XCTAssertEqual(sha.count, 64)
        XCTAssertTrue(FileManager.default.fileExists(atPath: packURL.path))

        // Import into a brand new clean harness/AppState
        let secondHarness = try AppHarness()
        defer { secondHarness.tearDown() }
        let importer = secondHarness.makeState()
        let summary = try importer.importContinuityBundle(from: packURL)
        XCTAssertEqual(summary.importedTakes, 1)
        XCTAssertGreaterThanOrEqual(summary.importedDictionaryEntries, 1)
        XCTAssertEqual(summary.importedSnippets, 1)
        XCTAssertTrue(importer.replacements.contains { $0.written == "Bauspiel" })
        XCTAssertTrue(importer.snippets.contains { $0.trigger == "my site" })
        XCTAssertTrue(importer.history.contains { $0.text == "Continuity pack keeps Mac and iPhone aligned offline." })
        XCTAssertEqual(importer.momentFlags(for: entry.id).first?.label, "Key decision")

        // Second import does not duplicate existing takes or words
        let secondSummary = try importer.importContinuityBundle(from: packURL)
        XCTAssertEqual(secondSummary.importedTakes, 0)
        XCTAssertEqual(secondSummary.importedFlags, 0)
    }

    /// A pack went in one take at a time at the top of the list, so under a
    /// limit old takes from a phone pushed out the person's own, sound and all.
    func testAPackNeverPushesOutThePersonsOwnTakes() throws {
        let now = Date()
        func item(_ text: String, _ age: TimeInterval) -> ContinuityBundle.TakeItem {
            ContinuityBundle.TakeItem(id: UUID(), createdAt: now.addingTimeInterval(-age), duration: 1, text: text)
        }
        let pack = harness.root.appending(path: "phone.ramblepack")
        let day: TimeInterval = 86_400
        try ContinuityBundle.write(ContinuityBundle.Payload(
            sourcePlatform: "iOS",
            takes: [item("phone, now", 0), item("phone, yesterday", day), item("phone, last month", 30 * day)],
            dictionaryEntries: [], snippets: []
        ), to: pack)

        let state = harness.makeState()
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        for (text, age) in [("own, two days ago", 2 * day), ("own, an hour ago", 3_600)] {
            _ = try store.record(text: text, audio: nil, limit: 0, date: now.addingTimeInterval(-age))
        }
        state.reloadHistoryForTests()

        state.historyLimit = 3
        XCTAssertEqual(try state.importContinuityBundle(from: pack).importedTakes, 1, "one place was free")
        XCTAssertEqual(state.history.map(\.text), ["phone, now", "own, an hour ago", "own, two days ago"])

        // A time limit speaks for imported takes too.
        state.historyLimit = 0
        state.historyRetention = .sevenDays
        XCTAssertEqual(try state.importContinuityBundle(from: pack).importedTakes, 1)
        XCTAssertEqual(
            state.history.map(\.text), ["phone, now", "own, an hour ago", "phone, yesterday", "own, two days ago"]
        )
        XCTAssertEqual(store.load(), state.history)

        // Off is off, and the person hears it.
        state.historyRetention = .never
        let off = try state.importContinuityBundle(from: pack)
        XCTAssertEqual(off.importedTakes, 0)
        XCTAssertTrue(off.historyIsOff)
        XCTAssertTrue(off.message.hasSuffix("History is off, so no takes were added."))
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertTrue(store.load().isEmpty)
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

        // Ghost Mode in the middle of a take takes back what was saved of it.
        state.beginRambleSessionTracking()
        state.recordRecoveryCheckpoint(partialTranscript: "Said before Ghost Mode.")
        XCTAssertEqual(drafts.loadAll().count, 1)
        state.ghostModeEnabled = true
        XCTAssertTrue(drafts.loadAll().isEmpty)
        state.recordRecoveryCheckpoint(partialTranscript: "Said after it.")
        XCTAssertTrue(drafts.loadAll().isEmpty)
        state.recordCanceledRambleDraftIfNeeded()
        state.ghostModeEnabled = false

        // A draft still on the screen when History goes off is only copied.
        let draft = CrashRecoveryDraft(
            startedAt: Date(), lastCheckpointAt: Date(), activeSpeechDuration: 1, partialTranscript: "Only a copy."
        )
        state.historyRetention = .never
        state.restoreRecoveryDraft(draft)
        XCTAssertTrue(state.history.isEmpty)
    }

    // MARK: - 8. #11 Local Markdown / Obsidian Vault Auto-Drop

    func testMarkdownVaultAutoDropOneFileAndDailyLogSkippedInGhostMode() throws {
        let vaultDir = harness.root.appending(path: "ObsidianVault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        let state = harness.makeState()
        state.chooseMarkdownVaultDirectory(vaultDir)
        state.markdownVaultEnabled = true
        state.markdownVaultConfig.layout = .oneFilePerTake

        let entry = HistoryEntry(date: Date(), text: "Vault auto drop works offline.", audioFileName: nil, durationSeconds: 5)
        let singleURL = state.autoDropToMarkdownVault(entry: entry)
        XCTAssertNotNil(singleURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: singleURL!.path))

        // Daily Voice Log appends to YYYY-MM-DD.md
        state.markdownVaultConfig.layout = .dailyVoiceLog
        let daily1 = state.autoDropToMarkdownVault(entry: entry)
        let entry2 = HistoryEntry(date: entry.date.addingTimeInterval(60), text: "Second entry same day.", audioFileName: nil, durationSeconds: 4)
        let daily2 = state.autoDropToMarkdownVault(entry: entry2)
        XCTAssertEqual(daily1?.path, daily2?.path)
        let dailyContent = String(decoding: FileManager.default.contents(atPath: daily2!.path) ?? Data(), as: UTF8.self)
        XCTAssertTrue(dailyContent.contains("Vault auto drop works offline."))
        XCTAssertTrue(dailyContent.contains("Second entry same day."))

        // Ghost Mode skips vault writes completely
        state.ghostModeEnabled = true
        let ghostResult = state.autoDropToMarkdownVault(entry: HistoryEntry(date: Date(), text: "Secret ghost take.", audioFileName: nil))
        XCTAssertNil(ghostResult)
        let updatedDaily = String(decoding: FileManager.default.contents(atPath: daily2!.path) ?? Data(), as: UTF8.self)
        XCTAssertFalse(updatedDaily.contains("Secret ghost take."))
    }

    // MARK: - 9. #12 Cursor Landing Dot & Target-App Lock

    func testCursorLandingGeometryAndTargetAppLock() {
        let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // AX coordinates use top-left origin: caret at (300, 200), height 20 -> AppKit bottom-left Y = 900 - 200 - 20 = 680
        let axCaret = CGRect(x: 300, y: 200, width: 2, height: 20)
        let origin = CursorLandingGeometry.dotOrigin(
            axCaretBounds: axCaret,
            primaryScreenHeight: 900,
            visibleScreenFrame: screenFrame,
            dotSize: 10
        )
        XCTAssertNotNil(origin)
        XCTAssertEqual(origin!.x, 306, accuracy: 2)
        XCTAssertEqual(origin!.y, 685, accuracy: 2)

        // Invalid/zero caret falls back cleanly to nil
        XCTAssertNil(
            CursorLandingGeometry.dotOrigin(
                axCaretBounds: .zero,
                primaryScreenHeight: 900,
                visibleScreenFrame: screenFrame,
                dotSize: 10
            )
        )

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

    // MARK: - 10. #14 Live Hybrid Meeting Notepad

    func testHybridMeetingNotepadAndBlendWithFlags() throws {
        let state = harness.makeState()
        let meetingStore = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let recordingID = UUID()
        let meta = MeetingRecordingMetadata(
            id: recordingID,
            startedAt: Date(),
            duration: 120,
            title: "Design Sync",
            systemAudio: SystemAudioSummary(wasRequested: true)
        )
        let utterances = [
            MeetingUtterance(channel: .microphone, start: 10, end: 25, text: "We should ship the Bauspiel stats card next week."),
            MeetingUtterance(channel: .system, start: 60, end: 75, text: "Agreed, let's verify zero network calls first."),
        ]
        try meetingStore.write(meta)
        try meetingStore.write(MeetingTranscript(utterances: utterances), for: recordingID)
        state.reloadRecordings()
        state.loadTranscript(recordingID)

        state.addManualNoteBullet("Ship Bauspiel stats card", for: recordingID, offsetSeconds: 14)
        _ = state.dropMomentFlag(label: "Zero network gate", at: 64, itemID: recordingID)

        let blended = state.blendMeetingNotes(for: recordingID)
        XCTAssertEqual(blended.anchoredSections.count, 1)
        XCTAssertEqual(blended.anchoredSections.first?.anchorNote, "Ship Bauspiel stats card")
        XCTAssertTrue(blended.markdown.contains("Ship Bauspiel stats card"))
        XCTAssertTrue(blended.markdown.contains("Zero network gate"))

        // Manual bullets persist on disk for the recording
        let relaunched = harness.makeState()
        relaunched.loadMeetingNotes(for: recordingID)
        XCTAssertEqual(relaunched.meetingNotes(for: recordingID).first?.text, "Ship Bauspiel stats card")
    }

    /// A pinned app is found as it runs now: by its own process first, and by
    /// its id after a restart, whatever case an older version saved it in.
    func testAPinFollowsItsAppAcrossARestart() {
        let safari = TargetApplication(bundleIdentifier: "com.apple.Safari", processIdentifier: 5, localizedName: "Safari")
        let notes = TargetApplication(bundleIdentifier: "com.apple.Notes", processIdentifier: 9, localizedName: "Notes")
        let saved = PinnedTargetApp(bundleIdentifier: "com.apple.notes", displayName: "Notes", processIdentifier: 7)

        XCTAssertEqual(PinnedTargetResolver.resolve(pinned: saved, frontmost: safari) { _ in notes }, notes)
        XCTAssertEqual(PinnedTargetResolver.resolve(pinned: saved, frontmost: safari) { _ in nil }, safari)
        XCTAssertEqual(PinnedTargetResolver.resolve(pinned: saved, frontmost: notes) { _ in nil }, notes)
        XCTAssertEqual(PinnedTargetResolver.resolve(pinned: nil, frontmost: safari) { _ in notes }, safari)

        // Against the Mac itself: an app that runs now, under its id in lower
        // case and with a process number that is not its own.
        guard let id = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
            .first(where: { $0 != $0.lowercased() }) else { return }
        let live = PinnedTargetResolver.running(PinnedTargetApp(
            bundleIdentifier: id.lowercased(), displayName: "", processIdentifier: 1
        ))
        XCTAssertEqual(live?.bundleIdentifier, id)
    }

    // MARK: - 11. #17 'Send It' Everywhere + Pin Background Target

    func testSendItEverywherePerAppOptInAndPinnedBackgroundTarget() {
        let state = harness.makeState()
        let claude = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop", processIdentifier: 301, localizedName: "Claude")
        let safari = TargetApplication(bundleIdentifier: "com.apple.Safari", processIdentifier: 302, localizedName: "Safari")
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

        // Pin background target routes dictation to pinned app while looking at Safari
        state.pinTargetApplication(claude)
        let routed = state.resolvedDestinationTarget(frontmost: safari, isPinnedRunning: true)
        XCTAssertEqual(routed?.bundleIdentifier, "com.anthropic.claudefordesktop")

        state.unpinTargetApplication()
        XCTAssertEqual(state.resolvedDestinationTarget(frontmost: safari)?.bundleIdentifier, "com.apple.Safari")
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
        XCTAssertEqual(state.translatedTexts[entry.id], "[en] Привет мир")
        XCTAssertNil(state.translationStatusMessage)

        // Unavailable OS / language pack surfaces clean offline message
        translator.availability = .languagePackRequired
        await state.translateHistoryEntryAsync(entry, to: "es")
        XCTAssertNotNil(state.translationStatusMessage)
    }

    // MARK: - 13. #20 Local Ramble Telemetry & Shareable Bauspiel Stats Card

    func testRambleStatsStoreSculptureLayoutAndHostOnlyCardCopy() throws {
        let state = harness.makeState()
        state.recordRambleStats(text: "One two three four five six seven eight nine ten", audioSeconds: 4.0, wasNoisyVoiceLockRescue: true)
        XCTAssertEqual(state.rambleStats.totalTakes, 1)
        XCTAssertEqual(state.rambleStats.totalWords, 10)
        XCTAssertEqual(state.rambleStats.noisyVoiceLockRescues, 1)
        XCTAssertGreaterThan(state.rambleStats.averageWPM, 100)

        let blocks = BauspielSculptureLayout.generate(from: state.rambleStats)
        XCTAssertFalse(blocks.isEmpty)

        // Render Bauspiel PNG card offline
        let pngData = BauspielStatsCardExporter.renderPNG(stats: state.rambleStats)
        XCTAssertNotNil(pngData)
        XCTAssertGreaterThan(pngData?.count ?? 0, 100)
    }

    // MARK: - 14. #21 Moment Flags (⌘M + Waveform Markers)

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

        // Waveform layout helper converts positions cleanly
        let xs = RecordingWaveformLayout.markerXPositions(normalizedPositions: positions.map(\.position), width: 200)
        XCTAssertEqual(xs[0], 50, accuracy: 0.5)
        XCTAssertEqual(xs[1], 150, accuracy: 0.5)

        // Persistence survives relaunch
        let relaunched = harness.makeState()
        XCTAssertEqual(relaunched.momentFlags(for: recordingID).count, 2)
    }

    // MARK: - 15. #22 'Ask My Rambles' Local Semantic Recall

    func testAskMyRamblesLocalSemanticRecallAcrossHistoryAndMeetings() async throws {
        let state = harness.makeState()
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        let words = [
            WordTimestamp(text: "We", start: 0.0, end: 0.2),
            WordTimestamp(text: "chose", start: 0.2, end: 0.5),
            WordTimestamp(text: "PostgreSQL", start: 0.5, end: 1.1),
            WordTimestamp(text: "for", start: 1.1, end: 1.3),
            WordTimestamp(text: "analytics", start: 1.3, end: 1.9),
        ]
        _ = try store.record(text: "We chose PostgreSQL for analytics", audio: nil, limit: 10, durationSeconds: 2.0, words: words)
        state.reloadHistoryForTests()

        let meetingStore = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let meetingID = UUID()
        let meta = MeetingRecordingMetadata(
            id: meetingID,
            startedAt: Date(),
            duration: 95,
            title: "Architecture Review",
            systemAudio: SystemAudioSummary(wasRequested: true)
        )
        let utterances = [
            MeetingUtterance(channel: .system, start: 42.0, end: 52.0, text: "Релиз мобильного приложения запланирован на вторник."),
        ]
        try meetingStore.write(meta)
        try meetingStore.write(MeetingTranscript(utterances: utterances), for: meetingID)
        state.reloadRecordings()

        let english = await state.askMyRambles("PostgreSQL analytics")
        XCTAssertEqual(english?.first?.citations.first?.formattedTimestamp, "[00:00]")

        let russian = await state.askMyRambles("релиз вторник")
        XCTAssertEqual(russian?.first?.documentID, meetingID)
        XCTAssertEqual(russian?.first?.citations.first?.formattedTimestamp, "[00:42]")

        let nothing = await state.askMyRambles("   ")
        XCTAssertEqual(nothing, [])
    }

    /// Later questions read only what changed, so a take that was fixed,
    /// deleted or added since the last one has to be seen.
    func testAskMyRamblesSeesWhatChangedSinceTheLastQuestion() async throws {
        let recall = RambleRecall()
        let first = HistoryEntry(date: Date(), text: "The harbour opens on Friday", audioFileName: nil)
        let second = HistoryEntry(date: Date(), text: "Buy lemons and bread", audioFileName: nil)
        func ask(_ question: String, _ history: [HistoryEntry]) async -> [UUID]? {
            let library = RambleRecall.Library(history: history, recordings: [], transcripts: [:])
            return await recall.hits(for: question, in: library, limit: 8)?.map(\.documentID)
        }
        var found = await ask("harbour", [first])
        XCTAssertEqual(found, [first.id])
        found = await ask("lemons", [second, first])
        XCTAssertEqual(found, [second.id], "added")
        let fixed = HistoryEntry(id: second.id, date: second.date, text: "Buy oranges and bread", audioFileName: nil)
        found = await ask("lemons", [fixed, first])
        XCTAssertEqual(found, [], "fixed")
        found = await ask("oranges", [fixed, first])
        XCTAssertEqual(found, [second.id])
        found = await ask("harbour", [fixed])
        XCTAssertEqual(found, [], "deleted")
        await recall.forget()
        found = await ask("oranges", [fixed])
        XCTAssertEqual(found, [second.id], "read again after it was forgotten")
    }

    /// The question changed while the search was running: it stops, and the
    /// main thread never waits for it.
    func testAReplacedQuestionStopsAndTheMainThreadStaysFree() async throws {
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

        let replaced = Task { await recall.hits(for: "quiet river", in: library, limit: 8) }
        replaced.cancel()
        let stopped = await replaced.value
        XCTAssertNil(stopped)

        let clock = ContinuousClock()
        var isDone = false
        let started = clock.now
        let search = Task {
            let hits = await recall.hits(for: "quiet river", in: library, limit: 8)
            isDone = true
            return hits
        }
        var longestWait = Duration.zero
        while !isDone {
            let before = clock.now
            try await Task.sleep(for: .milliseconds(2))
            longestWait = max(longestWait, clock.now - before)
        }
        let whole = clock.now - started
        let hits = await search.value
        XCTAssertEqual(hits?.count, 8)
        print("ask: 5000 takes, first question \(whole), longest wait on the main thread \(longestWait)")
        XCTAssertLessThan(longestWait, whole / 2)
    }

    // MARK: - 16. #23 Ghost Mode & #40 Hardware Triggers

    func testGhostModeZeroTraceAndHardwareTriggerPolicy() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        // Enable Ghost Mode -> 0 bytes persisted anywhere
        state.ghostModeEnabled = true
        let initialHistoryCount = state.history.count
        let initialTakesCount = state.rambleStats.totalTakes

        try await dictate("Strictly confidential ephemeral phrase.", state)

        XCTAssertEqual(state.history.count, initialHistoryCount)
        XCTAssertEqual(state.rambleStats.totalTakes, initialTakesCount)
        XCTAssertTrue(state.pendingRecoveryDrafts.isEmpty)
        XCTAssertTrue(state.ghostModeAuditStatus.isZeroTraceVerified)

        let ghostOverlay = OverlayContent.make(state: .listening, notice: nil, elapsed: 2, isGhostMode: true)
        XCTAssertTrue(ghostOverlay.isGhostMode)

        // Hardware Triggers: Back and Forward, reject 0/1/2, bluetooth clicker
        let triggers = HardwareTriggerController(defaults: harness.defaults)
        triggers.setMouseSideButtonsEnabled(true)
        triggers.setBluetoothClickerEnabled(true)

        // Primary mouse buttons 0, 1, 2 are NEVER hijacked
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 0), timestamp: 1), isRecording: false), .ignore)
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 1), timestamp: 1), isRecording: false), .ignore)
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 2), timestamp: 1), isRecording: false), .ignore)

        // Back ("Button 4", number 3) = hold Clean Verbatim
        XCTAssertEqual(
            triggers.process(.down(source: .mouseSideButton(buttonNumber: 3), timestamp: 2), isRecording: false),
            .start(mode: .cleanVerbatim, handsFree: false)
        )
        XCTAssertEqual(
            triggers.process(.up(source: .mouseSideButton(buttonNumber: 3), timestamp: 3), isRecording: true),
            .stop
        )

        // Forward ("Button 5", number 4) = hold Shape/Command
        XCTAssertEqual(
            triggers.process(.down(source: .mouseSideButton(buttonNumber: 4), timestamp: 4), isRecording: false),
            .start(mode: .shapeOrCommand, handsFree: false)
        )
        XCTAssertEqual(
            triggers.process(.up(source: .mouseSideButton(buttonNumber: 4), timestamp: 5), isRecording: true),
            .stop
        )

        // Bluetooth clicker = tap to toggle hands-free
        XCTAssertEqual(
            triggers.process(.down(source: .bluetoothClicker(keyCode: 0x74), timestamp: 6), isRecording: false),
            .start(mode: .cleanVerbatim, handsFree: true)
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
            HardwareTriggerBinding(source: .mouseSideButton(buttonNumber: 4), gesture: .holdToTalk, actionMode: .cleanVerbatim),
            HardwareTriggerBinding(source: .mouseSideButton(buttonNumber: 5), gesture: .holdToTalk, actionMode: .shapeOrCommand),
            HardwareTriggerBinding(source: .hidFootPedal(usagePage: 1, usage: 6), gesture: .holdToTalk, actionMode: .cleanVerbatim),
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
            .start(mode: .shapeOrCommand, handsFree: false)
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

    // MARK: - 17. Polish Regression Suite (Spacebar, Idle Cleanup, Shape Sync, Literal, Ghost, Offline Translate, Clicker, A2DP Notice, Continuity UTI)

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

    func testIdleCleanupResetsPauseStateMomentFlagsAndCheckpointTimer() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        harness.monitor.onDoubleTap?()
        await settle()
        XCTAssertEqual(state.dictationState, .listening)

        XCTAssertTrue(state.handleHandsFreeSpacebar(at: Date()))
        _ = state.dropMomentFlag(label: "Aborted marker", at: 3.5)
        XCTAssertTrue(state.isRamblePaused)
        XCTAssertEqual(state.ramblePauseState.phase, .paused)
        XCTAssertEqual(state.activeMomentFlags.flags.count, 1)
        XCTAssertNotNil(state.recoveryCheckpointTask)

        // Abrupt abort transitions straight to .idle without calling finishRambleSessionTracking.
        harness.monitor.onAbortShortcut?()
        for _ in 0..<200 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertFalse(state.isRamblePaused)
        XCTAssertEqual(state.ramblePauseState.phase, .idle)
        XCTAssertTrue(state.activeMomentFlags.flags.isEmpty)
        XCTAssertNil(state.recoveryCheckpointTask)
    }

    func testShapeActionModePopulatesShapedRamblesSynchronously() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        // 1. An ordinary take is never reshaped, whatever its last words are.
        try await dictate("Ship the beta. Fix the audio bug as bullets.", state)
        let firstEntry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(firstEntry.text, "Ship the beta. Fix the audio bug as bullets.")
        XCTAssertNil(state.shapedRambles[firstEntry.id])

        // 2. Triggering Shape action mode (shortcut or side button 5) shapes with default .bullets
        // while keeping the untouched verbatim original in History.
        harness.transcription.text = "Review the plan. Publish the release."
        state.handleShapeDictationShortcut()
        await settle()
        XCTAssertEqual(state.activeActionMode, .shapeOrCommand)
        XCTAssertEqual(state.dictationState, .listening)

        state.handleShapeDictationShortcut() // stops hands-free take
        for _ in 0..<400 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(state.activeActionMode, .cleanVerbatim)
        let secondEntry = try XCTUnwrap(state.history.first)
        XCTAssertEqual(secondEntry.text, "Review the plan. Publish the release.")
        let secondShaped = try XCTUnwrap(state.shapedRambles[secondEntry.id])
        XCTAssertEqual(secondShaped.original, "Review the plan. Publish the release.")
        XCTAssertEqual(secondShaped.recipe, .bullets)
        XCTAssertTrue(secondShaped.activeText.contains("- Review the plan"))
        let insertedAfterShapeShortcut = await harness.inserter.insertedTexts.last
        XCTAssertEqual(insertedAfterShapeShortcut, secondShaped.activeText)
    }

    func testLiteralToneProfileBypassesAllRoadmapPostProcessing() async throws {
        try harness.installModelMarker()
        let repoDir = harness.root.appending(path: "literal-repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repoDir.appending(path: ".git", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoDir.appending(path: "Sources", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("struct KestrelRouter {}\n".utf8).write(to: repoDir.appending(path: "Sources/KestrelRouter.swift"))

        let state = harness.makeState()
        await state.refreshModelState()

        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal", processIdentifier: 401, localizedName: "Terminal")
        let claude = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop", processIdentifier: 402, localizedName: "Claude")
        await state.refreshRepoContext(for: terminal, workingDirectory: repoDir.appending(path: "Sources"))?.value
        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        state.setAppToneProfile(.literal, for: "com.apple.Terminal")
        state.setAppToneProfile(.literal, for: "com.anthropic.claudefordesktop")

        // Direct post-processing helper respects .literal
        let directLiteral = state.applyRoadmapPostProcessing(
            to: "open KestrelRouter.swift and run git push force with lease",
            target: terminal
        )
        XCTAssertFalse(directLiteral.contains("@Sources/KestrelRouter.swift"))
        XCTAssertFalse(directLiteral.contains("--force-with-lease"))

        // Full dictation pipeline into Terminal with .literal skips SpokenShellIdioms + RepoAtFileFormatter + ShapeSuffixDetector
        harness.inserter.frontmost = terminal
        harness.transcription.text = "open KestrelRouter.swift and run git push force with lease as bullets"
        harness.monitor.onPress?()
        await settle()
        // Re-populate ephemeral repo snapshot while listening (fake PID 401 has no AX window).
        await state.refreshRepoContext(for: terminal, workingDirectory: repoDir.appending(path: "Sources"))?.value
        harness.monitor.onRelease?()
        for _ in 0..<400 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        let lastTerminalText = await harness.inserter.insertedTexts.last
        let terminalInserted = try XCTUnwrap(lastTerminalText)
        XCTAssertFalse(terminalInserted.contains("@Sources/KestrelRouter.swift"), "got: \(terminalInserted)")
        XCTAssertFalse(terminalInserted.contains("--force-with-lease"), "got: \(terminalInserted)")
        XCTAssertFalse(terminalInserted.hasPrefix("- "), "got: \(terminalInserted)")
        XCTAssertTrue(terminalInserted.lowercased().contains("as bullets"), "got: \(terminalInserted)")
        if let entry = state.history.first {
            XCTAssertNil(state.shapedRambles[entry.id])
        }

        // Full dictation pipeline into opt-in Send It app with .literal skips SendItTargetPolicy + ShapeSuffixDetector
        harness.inserter.frontmost = claude
        let returnsBefore = await harness.inserter.returnPresses
        try await dictate("Summarize the diff. Send it.", state)
        let returnsAfter = await harness.inserter.returnPresses
        XCTAssertEqual(returnsAfter, returnsBefore, "Literal profile must never trigger SendItTargetPolicy submit")
        let lastClaudeText = await harness.inserter.insertedTexts.last
        let claudeInserted = try XCTUnwrap(lastClaudeText)
        XCTAssertTrue(claudeInserted.lowercased().contains("send it"), "got: \(claudeInserted)")
    }

    func testGhostModeBlocksEditWatcherLastDictationEarlierTakesAndVoiceLockEnrollment() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        // Establish a pre-ghost dictation so we can prove Ghost Mode leaves lastDictation & earlierTakes untouched.
        try await dictate("Public baseline take.", state)
        XCTAssertEqual(state.lastDictation?.insertedText, "Public baseline take.")
        XCTAssertTrue(state.earlierTakes.isEmpty)

        state.learnFromEdits = true
        state.voiceLockEnabled = true
        state.ghostModeEnabled = true

        let capturedBefore = harness.focusedField.captured
        try await dictate("Strictly confidential ghost dictation.", state)

        XCTAssertEqual(harness.focusedField.captured, capturedBefore, "Ghost Mode must never start editWatcher")
        XCTAssertEqual(state.lastDictation?.insertedText, "Public baseline take.", "Ghost Mode must never overwrite lastDictation")
        XCTAssertFalse(
            state.earlierTakes.contains { $0.insertedText.contains("confidential ghost") },
            "Ghost Mode must never retain ghost takes in earlierTakes"
        )

        // Background Voice Lock enrollment must be completely blocked in Ghost Mode.
        let stats = VoiceLockAudioStats(rmsDBFS: -20, voicingRatio: 0.8, spectralFlatness: 0.1, voicedSeconds: 4.0)
        state.scheduleBackgroundVoiceLockEnrollment(
            audio: [Float](repeating: 0.1, count: 16_000),
            stats: stats,
            deviceUID: "test-mic",
            modelDirectory: harness.root,
            generation: 0
        )
        XCTAssertNil(state.voiceLockEnrollmentTask, "Ghost Mode must block background Voice Lock enrollment")
        XCTAssertNil(state.voiceLockProfile)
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
        XCTAssertEqual(commands, [.start(mode: .cleanVerbatim, handsFree: true)])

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

    func testReceiveOpenedFilesImportsCrossPlatformRamblepackWithoutQueueingAsAudio() throws {
        let state = harness.makeState()
        let compactPayload =
            #"{"exported_at_unix_secs":1797863405,"source_device_label":"Android","takes":[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","date":800000000.0,"text":"Imported from cross-platform pack."}],"moment_flags":[],"wordbook":[{"id":"wb-1","spoken":"баушпиль","written":"Bauspiel","inflects":true,"no_acoustic_boost":false,"allows_phonetic_matching":true}]}"#
        let payloadData = Data(compactPayload.utf8)
        let sha = ContinuityBundle.sha256Hex(of: payloadData)
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in payloadData {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(0) &- (crc & 1)
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        crc = ~crc
        let bundleJSON = """
        {
          "format": "openramble.ramblepack.v1",
          "schema_version": 1,
          "payload_crc32": \(crc),
          "payload_sha256": "\(sha)",
          "payload": \(compactPayload)
        }
        """
        let packURL = harness.root.appending(path: "cross-platform.ramblepack")
        try Data(bundleJSON.utf8).write(to: packURL)

        state.receiveOpenedFiles([packURL])
        XCTAssertTrue(state.takePendingOpenedFiles().isEmpty, ".ramblepack must not be queued as an audio recording")
        XCTAssertTrue(state.history.contains { $0.text == "Imported from cross-platform pack." })
        XCTAssertTrue(state.replacements.contains { $0.written == "Bauspiel" })
    }
}

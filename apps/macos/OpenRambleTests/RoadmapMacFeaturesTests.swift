import AppKit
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

        // Simulate partial transcript and Esc cancel -> saves recoverable draft
        state.recordRecoveryCheckpoint(partialTranscript: "We must keep every long ramble safe.")
        state.cancelCurrentDictation()
        await settle()

        XCTAssertFalse(state.pendingRecoveryDrafts.isEmpty)
        XCTAssertEqual(state.pendingRecoveryDrafts.first?.status, .canceledRecoverable)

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

    func testRepoContextScannerDynamicVocabAtFileAndShellIdioms() throws {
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

        state.refreshRepoContext(for: terminal, workingDirectory: repoDir.appending(path: "Sources/Engine"))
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

    func testAskMyRamblesLocalSemanticRecallAcrossHistoryAndMeetings() throws {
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

        let englishRecall = state.askMyRambles("PostgreSQL analytics")
        XCTAssertFalse(englishRecall.hits.isEmpty)
        XCTAssertFalse(englishRecall.summary.isEmpty)
        XCTAssertEqual(englishRecall.hits.first?.citations.first?.formattedTimestamp, "[00:00]")

        let russianRecall = state.askMyRambles("релиз вторник")
        XCTAssertEqual(russianRecall.hits.first?.documentID, meetingID)
        XCTAssertEqual(russianRecall.hits.first?.citations.first?.formattedTimestamp, "[00:42]")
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

        // Hardware Triggers: mouse side buttons 4 & 5, reject 0/1/2, foot pedal, bluetooth clicker
        let triggers = HardwareTriggerController(defaults: harness.defaults)
        triggers.setMouseSideButtonsEnabled(true)
        triggers.setFootPedalEnabled(true)
        triggers.setBluetoothClickerEnabled(true)

        // Primary mouse buttons 0, 1, 2 are NEVER hijacked
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 0), timestamp: 1), isRecording: false), .ignore)
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 1), timestamp: 1), isRecording: false), .ignore)
        XCTAssertEqual(triggers.process(.down(source: .mouseSideButton(buttonNumber: 2), timestamp: 1), isRecording: false), .ignore)

        // Side button 4 = hold Clean Verbatim
        XCTAssertEqual(
            triggers.process(.down(source: .mouseSideButton(buttonNumber: 4), timestamp: 2), isRecording: false),
            .start(mode: .cleanVerbatim, handsFree: false)
        )
        XCTAssertEqual(
            triggers.process(.up(source: .mouseSideButton(buttonNumber: 4), timestamp: 3), isRecording: true),
            .stop
        )

        // Side button 5 = hold Shape/Command
        XCTAssertEqual(
            triggers.process(.down(source: .mouseSideButton(buttonNumber: 5), timestamp: 4), isRecording: false),
            .start(mode: .shapeOrCommand, handsFree: false)
        )
        XCTAssertEqual(
            triggers.process(.up(source: .mouseSideButton(buttonNumber: 5), timestamp: 5), isRecording: true),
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

        // Bindings persist across relaunch
        let reloadedTriggers = HardwareTriggerController(defaults: harness.defaults)
        XCTAssertTrue(reloadedTriggers.isMouseSideButtonsEnabled)
        XCTAssertTrue(reloadedTriggers.isFootPedalEnabled)
        XCTAssertTrue(reloadedTriggers.isBluetoothClickerEnabled)
    }
}

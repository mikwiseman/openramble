import AVFoundation
import DictationCore
import LocalASR
import OpenRambleKit
import UIKit
import XCTest
@testable import OpenRamble

@MainActor
final class RoadmapiOSFeaturesTests: XCTestCase {

    // MARK: - #2 Infinite Unkillable Ramble (Pause + Crash Recovery + 60-min Stress Test)

    func testPauseAndResumeMidTakeTracksActiveSpeechDurationAndPausesRecorder() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.watchesQuietWhileRecording = false
        await rig.engine.say("first part before pause and second part after resume")

        await rig.dictation.start()
        XCTAssertTrue(rig.dictation.isRecording)
        XCTAssertFalse(rig.dictation.isPaused)
        XCTAssertFalse(rig.recorder.isPaused)

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        rig.dictation.pauseRecording(at: t0)
        XCTAssertTrue(rig.dictation.isPaused)
        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertTrue(rig.recorder.isPaused)
        XCTAssertEqual(rig.dictation.pauseCount, 1)

        // Quiet watch must not trigger "Still recording?" while explicitly paused.
        await rig.dictation.observeQuiet(at: 200, heard: false)
        XCTAssertNotEqual(rig.dictation.notice, .stillRecording)

        rig.dictation.resumeRecording(at: t0.addingTimeInterval(35))
        XCTAssertFalse(rig.dictation.isPaused)
        XCTAssertTrue(rig.dictation.isRecording)
        XCTAssertFalse(rig.recorder.isPaused)

        await rig.dictation.finish()
        XCTAssertEqual(rig.dictation.phase, .idle)
        XCTAssertEqual(rig.store.takes.last?.state, .written)
        XCTAssertTrue(rig.dictation.crashRecoveryStore.pendingRecoveryDrafts().isEmpty)
    }

    func testCrashRecoveryDraftPersistsAndSurfacesOnRelaunch() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }

        let draftID = UUID()
        let audioName = "\(draftID.uuidString).wav"
        try writeTone(to: rig.store.audioFolder.appending(path: audioName), seconds: 3)
        let draft = CrashRecoveryDraft(
            id: draftID,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            lastCheckpointAt: Date(timeIntervalSince1970: 1_800_000_120),
            activeSpeechDuration: 120,
            audioRelativePath: audioName,
            partialTranscript: "We were half way through the quarterly product walk",
            status: .interrupted
        )
        try rig.dictation.crashRecoveryStore.saveCheckpoint(draft)

        // Fresh Dictation instance simulates relaunch after crash.
        let relaunched = Dictation(
            store: rig.store,
            writer: Writer(transcriber: LocalTranscriber(engine: rig.engine)),
            recorder: FakeRecorder(),
            liveActivity: nil,
            defaults: rig.defaults,
            keyboardContainer: rig.group,
            autoCopy: { _ in }
        )
        XCTAssertEqual(relaunched.interruptedToOpen, draftID)
        await relaunched.modelBecameReady(at: rig.root)

        // Written by itself: nobody has to ask for it.
        XCTAssertTrue(relaunched.crashRecoveryStore.loadAll().isEmpty)
        XCTAssertNotNil(rig.store.take(draftID))
        XCTAssertEqual(rig.store.take(draftID)?.state, .written)
    }

    func testSixtyMinuteInfiniteRambleSegmentChainStress() throws {
        let tempRoot = URL.temporaryDirectory.appending(path: "stress-60m-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let recoveryStore = CrashRecoveryDraftStore(
            indexURL: tempRoot.appending(path: "crash-recovery.json")
        )
        let policy = RollingRamblePolicy(continuationWindow: RollingRamblePolicy.defaultContinuationWindow, joinStyle: .paragraph)
        var pauseState = RamblePauseState()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let rambleID = UUID()
        pauseState.start(sessionID: rambleID, at: start)

        // Simulate 60 minutes (3,600s) of active speech across 120 x 30s segments,
        // interspersed with 6 pause spans of 50s each (300s total paused time).
        var clock = start
        var chain: RollingRambleChain?
        var liveTake = LiveTake()
        var keptPieces = 0

        for segIndex in 0..<120 {
            if segIndex > 0 && segIndex % 20 == 0 {
                XCTAssertTrue(pauseState.pause(at: clock))
                clock = clock.addingTimeInterval(50)
                XCTAssertTrue(pauseState.resume(at: clock))
            }

            // Feed 16s speech + 1s quiet pause frames through LiveTake to verify bounded buffering.
            for _ in 0..<160 {
                if case .keep = liveTake.hear(peak: 0.25, count: 1_600, looks: true) {
                    keptPieces += 1
                }
            }
            for _ in 0..<10 {
                if case .keep = liveTake.hear(peak: 0.0, count: 1_600, looks: true) {
                    keptPieces += 1
                }
            }

            let result = policy.continueOrStart(
                existing: chain,
                createdAt: clock,
                duration: 30,
                transcript: "Segment \(segIndex + 1) thoughts recorded cleanly.",
                audioRelativePath: "seg-\(segIndex).wav",
                forceContinue: true
            )
            chain = result.chain
            clock = clock.addingTimeInterval(30)

            if segIndex % 10 == 9 {
                let checkpoint = CrashRecoveryDraft(
                    id: rambleID,
                    rambleID: chain?.rambleID,
                    startedAt: start,
                    lastCheckpointAt: clock,
                    activeSpeechDuration: pauseState.activeSpeechDuration(asOf: clock),
                    pauseSpans: pauseState.pauseSpans,
                    partialTranscript: "Up to segment \(segIndex + 1)",
                    status: .inProgress
                )
                try recoveryStore.saveCheckpoint(checkpoint)
            }
        }

        let finalActive = pauseState.finish(at: clock)
        XCTAssertEqual(finalActive, 3_600, accuracy: 0.001, "exact 60 min active speech excluding 5 x 50s pauses")
        XCTAssertEqual(pauseState.pauseSpans.count, 5)
        XCTAssertEqual(pauseState.totalPausedDuration(asOf: clock), 250, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(keptPieces, 100, "LiveTake must continuously settle pieces across 60 minutes")

        let finalChain = try XCTUnwrap(chain)
        XCTAssertEqual(finalChain.segments.count, 120)
        XCTAssertEqual(finalChain.combinedDuration, 3_600, accuracy: 0.001)

        // Verify O(N) timeline resolution across minute 0, 15, 30, 45, and 59.5.
        for (minuteOffset, expectedIndex) in [(0.0, 0), (900.0, 30), (1_800.0, 60), (2_700.0, 90), (3_575.0, 119)] {
            let hit = try XCTUnwrap(finalChain.segment(atCombinedOffset: minuteOffset))
            XCTAssertEqual(hit.segment.index, expectedIndex)
        }

        try recoveryStore.markCleanFinish(id: rambleID)
        XCTAssertTrue(recoveryStore.pendingRecoveryDrafts().isEmpty)
    }

    // MARK: - #3 Zero-Jump iPhone Keyboard Polish

    func testKeyboardSessionPolicyHandlesIdleTrimSleepAndLowMemory() {
        XCTAssertEqual(
            KeyboardSessionPolicy.decision(idleSeconds: 10, headroomBytes: 140 * KeyboardMemory.megabyte, isModelOpen: true),
            .stayWarm
        )
        XCTAssertEqual(
            KeyboardSessionPolicy.decision(idleSeconds: 50, headroomBytes: 140 * KeyboardMemory.megabyte, isModelOpen: true),
            .trimScratch
        )
        XCTAssertEqual(
            KeyboardSessionPolicy.decision(idleSeconds: 190, headroomBytes: 140 * KeyboardMemory.megabyte, isModelOpen: true),
            .sleepEngine
        )
        XCTAssertEqual(
            KeyboardSessionPolicy.decision(idleSeconds: 5, headroomBytes: 70 * KeyboardMemory.megabyte, isModelOpen: true),
            .trimScratch,
            "tight memory headroom triggers immediate ore_session_trim readiness"
        )
        XCTAssertEqual(
            KeyboardSessionPolicy.decision(idleSeconds: 200, headroomBytes: 140 * KeyboardMemory.megabyte, isModelOpen: false),
            .stayWarm
        )
    }

    // MARK: - #4 AirPods Built-In Mic Override & Music Ducking

    func testAirPodsBuiltInMicOverrideAndMusicDuckingPolicy() {
        let builtIn = AudioDeviceDescriptor(id: "built-in-mic", transport: .builtIn, isDefault: false, isBuiltIn: true, hasInput: true)
        let airPodsHFP = AudioDeviceDescriptor(id: "airpods-hfp", transport: .bluetoothHFP, isDefault: true, isBuiltIn: false, hasInput: true)
        let airPodsOut = AudioDeviceDescriptor(id: "airpods-a2dp", transport: .bluetoothA2DP, isDefault: true, isBuiltIn: false, hasInput: false, hasOutput: true)

        let overridePlan = IOSAudioRoutePlanner.plan(
            preferBuiltInMicOverAirPods: true,
            duckBackgroundAudio: true,
            availableInputs: [airPodsHFP, builtIn],
            activeOutput: airPodsOut
        )
        XCTAssertEqual(overridePlan.routingDecision.selectedInputID, "built-in-mic")
        XCTAssertTrue(overridePlan.routingDecision.preservesA2DP)
        XCTAssertFalse(overridePlan.sessionOptions.contains(.allowBluetoothHFP))
        XCTAssertTrue(overridePlan.sessionOptions.contains(.allowBluetoothA2DP))
        XCTAssertTrue(overridePlan.sessionOptions.contains(.duckOthers))

        let headsetPlan = IOSAudioRoutePlanner.plan(
            preferBuiltInMicOverAirPods: false,
            duckBackgroundAudio: false,
            availableInputs: [airPodsHFP, builtIn],
            activeOutput: airPodsOut
        )
        XCTAssertTrue(headsetPlan.sessionOptions.contains(.allowBluetoothHFP))
        XCTAssertFalse(headsetPlan.sessionOptions.contains(.duckOthers))

        // Verify MediaAutoPausePolicy pairs cleanly with session start/end.
        var mediaPolicy = MediaAutoPausePolicy()
        XCTAssertEqual(mediaPolicy.onDictationStarted(isMediaActivelyPlaying: true, outputRoute: .bluetooth), .pauseMedia)
        XCTAssertEqual(mediaPolicy.onDictationEnded(isMediaCurrentlyPlaying: false), .resumeMedia)
    }

    func testAPluggedInMicrophoneWinsOverThePhones() {
        let builtIn = AudioDeviceDescriptor(id: "built-in-mic", transport: .builtIn, isBuiltIn: true, hasInput: true)
        let airPods = AudioDeviceDescriptor(id: "airpods-hfp", transport: .bluetoothHFP, isDefault: true, hasInput: true)
        let lavalier = AudioDeviceDescriptor(id: "lavalier", transport: .usb, hasInput: true)
        let headset = AudioDeviceDescriptor(id: "headset", transport: .wiredJack, hasInput: true)
        func usesPhone(_ inputs: [AudioDeviceDescriptor]) -> Bool {
            IOSAudioRoutePlanner.usesPhoneMicrophone(preferBuiltInMicOverAirPods: true, inputs: inputs)
        }
        XCTAssertTrue(usesPhone([airPods, builtIn]))
        XCTAssertFalse(usesPhone([airPods, builtIn, lavalier]))
        XCTAssertFalse(usesPhone([builtIn, headset]))
        XCTAssertFalse(IOSAudioRoutePlanner.usesPhoneMicrophone(preferBuiltInMicOverAirPods: false, inputs: [builtIn]))
    }

    func testDictationPersistsAirPodsOverrideAndDuckingSettings() async {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }

        rig.dictation.preferBuiltInMicOverAirPods = true
        rig.dictation.duckBackgroundAudio = true
        XCTAssertTrue(rig.defaults.bool(forKey: Dictation.preferBuiltInMicKey))
        XCTAssertTrue(rig.defaults.bool(forKey: Dictation.duckBackgroundAudioKey))
        XCTAssertTrue(rig.recorder.preferBuiltInMicOverAirPods)
        XCTAssertTrue(rig.recorder.duckBackgroundAudio)

        rig.dictation.preferBuiltInMicOverAirPods = false
        XCTAssertFalse(rig.recorder.preferBuiltInMicOverAirPods)
    }

    // MARK: - #5 True Whisper Mode

    func testWhisperModeLowersVADFloorAndBoostsQuietSpeechSafely() async {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }

        XCTAssertLessThan(LiveTake.Parameters.whisper.pieces.speechPeak, LiveTake.Parameters().pieces.speechPeak)
        XCTAssertLessThan(Dictation.whisperQuietThreshold, Dictation.quietThreshold)

        // Quiet whisper signal (~ -48 dBFS) surrounded by near-silence (-78 dBFS floor).
        var quietWhisper = [Float](repeating: 0.00012, count: 16_000)
        for i in 3_200..<12_800 {
            quietWhisper[i] = 0.004 * sin(Float(i) * 0.08)
        }
        let processed = WhisperAudioPreprocessor.apply(quietWhisper, enabled: true)
        XCTAssertGreaterThan(processed.report.decision.gainDB, 6.0)
        XCTAssertGreaterThan(processed.report.peakAfter, processed.report.peakBefore)
        XCTAssertLessThanOrEqual(processed.report.peakAfter, WhisperCalibration.whisper.softLimiterCeilingLinear + 0.01)

        // Disabled passes through untouched.
        let untouched = WhisperAudioPreprocessor.apply(quietWhisper, enabled: false)
        XCTAssertEqual(untouched.samples, quietWhisper)

        rig.dictation.whisperModeEnabled = true
        XCTAssertTrue(rig.defaults.bool(forKey: Dictation.whisperModeKey))
    }

    // MARK: - #8 Rolling Ramble ('Continue / Append to Last Take')

    func testRollingRamble45MinuteWindowAndAppendToLastTakeIntent() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("Initial walking thought.")
        await rig.dictation.start()
        await rig.dictation.finish()

        let first = try XCTUnwrap(rig.store.takes.last)
        let now = first.recordedAt.addingTimeInterval(20 * 60)
        XCTAssertEqual(rig.dictation.latestContinuableTake(at: now)?.id, first.id)
        XCTAssertTrue(rig.dictation.canContinueRolling(first, at: now))

        let expired = first.recordedAt.addingTimeInterval(46 * 60)
        XCTAssertNil(rig.dictation.latestContinuableTake(at: expired))
        XCTAssertFalse(rig.dictation.canContinueRolling(first, at: expired))

        // Continuing via continueLastTake appends onto the existing take and records rolling segments.
        await rig.engine.say("Second walking thought.")
        await rig.dictation.continueLastTake(at: now)
        XCTAssertEqual(rig.dictation.continuingID, first.id)
        await rig.dictation.finish()

        let merged = try XCTUnwrap(rig.store.take(first.id))
        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertNotNil(merged.rambleID)
        XCTAssertEqual(merged.segments?.count, 2)
        XCTAssertNotNil(merged.lastAppendedAt)
        XCTAssertTrue(merged.text.contains("Initial walking thought"))
        XCTAssertTrue(merged.text.contains("Second walking thought"))

        // Verify AppendToLastTakeIntent dispatches through IntentActions.
        var intentInvoked = false
        let previousAction = IntentActions.appendToLastTake
        defer { IntentActions.appendToLastTake = previousAction }
        IntentActions.appendToLastTake = { intentInvoked = true }
        _ = try await AppendToLastTakeIntent().perform()
        XCTAssertTrue(intentInvoked)
    }

    // MARK: - #9 Two-Layer Ramble: Clean Verbatim + Local 'Shape It' Drawer

    func testShapeItDrawerPreservesUntouchedCleanVerbatimAndReverts() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let verbatim = "First we need to ship the iOS update on Friday. Also send the design spec to Elena. Let's review the release notes tomorrow."
        let take = Take(duration: 12, text: verbatim, state: .written)
        rig.store.insert(take)

        for recipe in ShapeRecipe.offered(withLanguageModel: false) {
            let shaped = await rig.dictation.shapeTake(take.id, recipe: recipe, intelligence: nil)
            XCTAssertNotNil(shaped)
            XCTAssertEqual(shaped?.original, verbatim, "Clean Verbatim original must never be overwritten")
            XCTAssertFalse(shaped?.shaped?.isEmpty ?? true)
            let stored = try XCTUnwrap(rig.store.take(take.id))
            XCTAssertEqual(stored.text, verbatim, "Take.text stays untouched Clean Verbatim")
            XCTAssertEqual(stored.shapeRecipeID, recipe.recipeID)
            XCTAssertEqual(stored.shapedText, shaped?.shaped)
        }

        rig.dictation.revertShape(take.id)
        let reverted = try XCTUnwrap(rig.store.take(take.id))
        XCTAssertEqual(reverted.text, verbatim)
        XCTAssertNil(reverted.shapedText)
        XCTAssertNil(reverted.shapeRecipeID)
    }

    // MARK: - #10 Zero-Cloud Continuity Pack (.ramblepack)

    func testContinuityPackExportAndImportRoundTripsTakesFlagsWordsAndVoiceLock() throws {
        let rootA = URL.temporaryDirectory.appending(path: "pack-a-\(UUID().uuidString)", directoryHint: .isDirectory)
        let rootB = URL.temporaryDirectory.appending(path: "pack-b-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)

        let storeA = TakeStore(root: rootA.appending(path: "Takes"))
        let wordsA = WordBook(fileURL: rootA.appending(path: "words.json"))
        wordsA.add(spoken: "open ramble", written: "OpenRamble")
        wordsA.addSnippet(trigger: "my link", expansion: "https://openramble.org")

        var take = Take(duration: 8, text: "Deploy OpenRamble offline.", state: .written)
        take.momentFlags = [MomentFlag(offsetSeconds: 3.5, label: "Key decision")]
        take.shapedText = "- Deploy OpenRamble offline."
        take.shapeRecipeID = ShapeRecipe.bullets.recipeID
        storeA.insert(take)

        let packURL = rootA.appending(path: "sync.ramblepack")
        let sha = try ContinuityPackService.exportPack(
            to: packURL,
            store: storeA,
            words: wordsA,
            voiceLockProfile: nil
        )
        XCTAssertEqual(sha.count, 64)

        let storeB = TakeStore(root: rootB.appending(path: "Takes"))
        let wordsB = WordBook(fileURL: rootB.appending(path: "words.json"))
        let report = try ContinuityPackService.importPack(from: packURL, into: storeB, words: wordsB)
        XCTAssertEqual(report.takesAdded, 1)
        XCTAssertEqual(report.wordsAdded, 2)

        let imported = try XCTUnwrap(storeB.take(take.id))
        XCTAssertEqual(imported.text, take.text)
        XCTAssertEqual(imported.momentFlags?.count, 1)
        XCTAssertEqual(imported.shapedText, take.shapedText)
        XCTAssertEqual(wordsB.entries.map(\.written), ["OpenRamble"])
        XCTAssertEqual(wordsB.snippets.map(\.trigger), ["my link"])

        // Second import deduplicates takes cleanly.
        let secondReport = try ContinuityPackService.importPack(from: packURL, into: storeB, words: wordsB)
        XCTAssertEqual(secondReport.takesAdded, 0)
        XCTAssertEqual(storeB.takes.count, 1)
    }

    // MARK: - #11 Local Markdown Vault Auto-Export

    func testMarkdownVaultExportsOneFilePerTakeAndDailyLogAndSkipsGhostMode() throws {
        let vaultDir = URL.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: vaultDir) }
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)

        var take = Take(
            recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
            duration: 42,
            text: "Ship the offline markdown vault exporter.",
            state: .written
        )
        take.momentFlags = [MomentFlag(offsetSeconds: 12, label: "Launch gate")]
        take.shapedText = "- Ship the offline markdown vault exporter."
        take.shapeRecipeID = ShapeRecipe.bullets.recipeID

        let singleURL = try XCTUnwrap(MarkdownVaultExporter.export(
            take: take,
            to: vaultDir,
            config: MarkdownVaultConfig(layout: .oneFilePerTake),
            ghostMode: .inactive
        ))
        let singleData = try LocalFile.read(singleURL)
        let singleMarkdown = String(decoding: singleData, as: UTF8.self)
        XCTAssertTrue(singleMarkdown.contains("Ship the offline markdown vault exporter."))
        XCTAssertTrue(singleMarkdown.contains("Launch gate"))

        let dailyURL = try XCTUnwrap(MarkdownVaultExporter.export(
            take: take,
            to: vaultDir,
            config: MarkdownVaultConfig(layout: .dailyVoiceLog),
            ghostMode: .inactive
        ))
        XCTAssertTrue(dailyURL.lastPathComponent.hasSuffix(".md"))

        // Ghost mode strictly writes nothing.
        let ghostResult = try MarkdownVaultExporter.export(
            take: take,
            to: vaultDir,
            config: MarkdownVaultConfig(layout: .oneFilePerTake),
            ghostMode: .active
        )
        XCTAssertNil(ghostResult)
    }

    // MARK: - #14 In-Person Hybrid Meeting Notepad

    func testHybridMeetingNotepadBlendsManualBulletsAndFlagsWithTranscript() {
        var take = Take(
            duration: 60,
            text: "We agreed to ship beta next Tuesday. Elena will verify the iOS keyboard tests.",
            state: .written
        )
        take.manualNotes = [
            ManualNoteBullet(text: "Beta launch date", offsetSeconds: 5),
            ManualNoteBullet(text: "Keyboard verification owner", offsetSeconds: 30),
        ]
        take.momentFlags = [
            MomentFlag(offsetSeconds: 6, label: "Tuesday confirmed"),
        ]
        let words = [
            TimedWord(text: "We", start: 1, end: 1.5),
            TimedWord(text: "agreed", start: 1.6, end: 2.2),
            TimedWord(text: "to", start: 2.3, end: 2.6),
            TimedWord(text: "ship", start: 2.7, end: 3.1),
            TimedWord(text: "beta", start: 3.2, end: 3.8),
            TimedWord(text: "next", start: 3.9, end: 4.3),
            TimedWord(text: "Tuesday.", start: 4.4, end: 5.1),
        ]

        let blended = HybridTakeBlender.blend(take: take, timedWords: words)
        XCTAssertEqual(blended.anchoredSections.count, 2)
        XCTAssertTrue(blended.markdown.contains("Beta launch date"))
        XCTAssertTrue(blended.markdown.contains("Tuesday confirmed"))
        XCTAssertTrue(blended.markdown.contains("Keyboard verification owner"))
    }

    // MARK: - #18 Apple Watch Standalone Capture & CarPlay 2-Block Hands-Free

    func testWatchClipIntakeQueuesAndImportsOfflineWatchAudio() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let inbox = rig.root.appending(path: "WatchInbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)

        let clipURL = inbox.appending(path: "watch-clip.wav")
        try writeTone(to: clipURL, seconds: 2.5)
        let clipID = UUID()
        let metadata = WatchTransferMetadata(
            clipID: clipID,
            recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
            durationSeconds: 2.5,
            flaggedOffsets: [1.2]
        )

        let imported = await rig.dictation.importWatchClip(at: clipURL, metadata: metadata)
        XCTAssertNotNil(imported)
        XCTAssertEqual(imported?.state, .written)
        XCTAssertEqual(imported?.momentFlags?.count, 1)
        XCTAssertEqual(imported?.momentFlags?.first?.offsetSeconds ?? 0, 1.2, accuracy: 0.01)
    }

    func testWatchIntakeReceiverRemovesTemporaryFileAfterDelivery() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let inbox = rig.root.appending(path: "WatchSource", directoryHint: .isDirectory)
        let watchTmp = rig.root.appending(path: "WatchTemp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watchTmp, withIntermediateDirectories: true)

        let sourceURL = inbox.appending(path: "incoming.wav")
        try writeTone(to: sourceURL, seconds: 2.0)
        let metadata = WatchTransferMetadata(
            clipID: UUID(),
            recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
            durationSeconds: 2.0,
            flaggedOffsets: [0.8]
        )

        let receiver = WatchIntakeReceiver()
        var deliveredURL: URL?
        var existedDuringDelivery = false
        receiver.start { url, meta in
            deliveredURL = url
            existedDuringDelivery = FileManager.default.fileExists(atPath: url.path)
            _ = await rig.dictation.importWatchClip(at: url, metadata: meta)
        }

        let stagedResult = await receiver.ingestReceivedFile(
            at: sourceURL,
            metadata: metadata,
            temporaryDirectory: watchTmp
        )
        let staged = try XCTUnwrap(stagedResult)
        XCTAssertEqual(deliveredURL, staged)
        XCTAssertTrue(existedDuringDelivery, "temporary staged copy must exist while onClip imports it")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: staged.path),
            "WatchIntakeReceiver must delete its temporary copy after onClip finishes"
        )
        XCTAssertEqual(rig.store.takes.count, 1)
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: watchTmp.path)) ?? []
        XCTAssertTrue(remaining.isEmpty, "no temporary Watch files may accumulate")

        // Even with no onClip handler installed, temp file must still be cleaned up.
        let unstarted = WatchIntakeReceiver()
        let orphanMeta = WatchTransferMetadata(clipID: UUID(), durationSeconds: 1.5)
        let orphanStagedResult = await unstarted.ingestReceivedFile(
            at: sourceURL,
            metadata: orphanMeta,
            temporaryDirectory: watchTmp
        )
        let orphanStaged = try XCTUnwrap(orphanStagedResult)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanStaged.path))
    }

    func testCarPlayTwoBlockControllerReflectsRollingWindowAndActions() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }

        let controller = CarPlayController(dictation: rig.dictation)
        let initialItems = controller.templateItems(now: .now)
        XCTAssertEqual(initialItems.count, 2)
        XCTAssertEqual(initialItems[0].action, .newRamble)
        XCTAssertEqual(initialItems[1].action, .continueLastRamble)
        XCTAssertFalse(initialItems[1].isEnabled, "no recent take exists yet")

        await rig.engine.say("Driving note one")
        await controller.perform(.newRamble)
        XCTAssertTrue(rig.dictation.isRecording)
        await controller.perform(.newRamble)
        XCTAssertEqual(rig.dictation.phase, .idle)

        let take = try XCTUnwrap(rig.store.takes.last)
        let afterTakeItems = controller.templateItems(now: take.recordedAt.addingTimeInterval(600))
        XCTAssertTrue(afterTakeItems[1].isEnabled, "within 45-min Rolling Ramble window")

        let expiredItems = controller.templateItems(now: take.recordedAt.addingTimeInterval(50 * 60))
        XCTAssertFalse(expiredItems[1].isEnabled, "past 45-min window")
    }

    // MARK: - #19 Inline Voice-Note Reader (Share Extension) + Offline Translate

    func testShareExtensionInlinePolicyAndOfflineTranslationSupport() {
        XCTAssertTrue(ShareTranscriptionPolicy.isSupportedAudioExtension("ogg"))
        XCTAssertTrue(ShareTranscriptionPolicy.isSupportedAudioExtension("opus"))
        XCTAssertTrue(ShareTranscriptionPolicy.isSupportedAudioExtension("m4a"))
        XCTAssertTrue(ShareTranscriptionPolicy.isSupportedAudioExtension("wav"))
        XCTAssertFalse(ShareTranscriptionPolicy.isSupportedAudioExtension("pdf"))

        XCTAssertEqual(
            ShareTranscriptionPolicy.route(modelReady: true, headroomBytes: 120 * KeyboardMemory.megabyte),
            .transcribeInline(maxSegmentSeconds: 20)
        )
        XCTAssertEqual(
            ShareTranscriptionPolicy.route(modelReady: true, headroomBytes: 62 * KeyboardMemory.megabyte),
            .transcribeInline(maxSegmentSeconds: 8)
        )
        XCTAssertEqual(
            ShareTranscriptionPolicy.route(modelReady: false, headroomBytes: 120 * KeyboardMemory.megabyte),
            .openContainingApp
        )
        XCTAssertEqual(
            ShareTranscriptionPolicy.route(modelReady: true, headroomBytes: 20 * KeyboardMemory.megabyte),
            .openContainingApp
        )
    }

    func testShareExtensionInlineSegmentCapEnforcesEightSecondBudget() async throws {
        let tempDir = URL.temporaryDirectory.appending(path: "share-cap-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let audioURL = tempDir.appending(path: "voice-note-20s.wav")
        try writePCM((0..<5).flatMap { _ in speech(seconds: 3.4) + quiet(seconds: 0.6) }, to: audioURL)

        // Tight memory headroom routes to an 8-second segment cap.
        let tightRoute = ShareTranscriptionPolicy.route(
            modelReady: true,
            headroomBytes: 62 * KeyboardMemory.megabyte
        )
        guard case let .transcribeInline(tightCap) = tightRoute else {
            return XCTFail("expected inline route with 8s cap, got \(tightRoute)")
        }
        XCTAssertEqual(tightCap, 8)

        let tightEngine = SegmentRecordingEngine()
        let tightWriter = Writer(transcriber: LocalTranscriber(engine: tightEngine))
        try await tightWriter.prepare(modelDirectory: tempDir)
        let tightWords = try await tightWriter.write(
            fileURL: audioURL,
            polish: Polish(),
            maxSegmentSeconds: tightCap
        )
        let tightSampleCounts = await tightEngine.recordedSegmentSampleCounts
        let tightTrims = await tightEngine.trimCount
        XCTAssertEqual(tightSampleCounts.count, 4, "20s of talk under an 8s cap is cut in three of its pauses")
        for count in tightSampleCounts {
            XCTAssertLessThanOrEqual(
                count,
                tightCap * Int(AudioFileReader.targetSampleRate),
                "every segment must stay within the 8-second Share Extension budget"
            )
        }
        XCTAssertGreaterThanOrEqual(tightTrims, 4, "short 8s segments must trim scratch memory between chunks")
        XCTAssertFalse(tightWords.text.isEmpty)
        XCTAssertEqual(tightWords.heard.count, 8)
        // Verify timestamps advance monotonically across the pieces.
        for pair in zip(tightWords.heard, tightWords.heard.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.0.start, pair.1.start)
        }
        XCTAssertGreaterThanOrEqual(tightWords.heard.last?.start ?? 0, 12.0)

        // Healthy headroom routes to a 20-second cap -> single segment for 20s audio.
        let healthyRoute = ShareTranscriptionPolicy.route(
            modelReady: true,
            headroomBytes: 120 * KeyboardMemory.megabyte
        )
        guard case let .transcribeInline(healthyCap) = healthyRoute else {
            return XCTFail("expected inline route with 20s cap, got \(healthyRoute)")
        }
        XCTAssertEqual(healthyCap, 20)
        let healthyEngine = SegmentRecordingEngine()
        let healthyWriter = Writer(transcriber: LocalTranscriber(engine: healthyEngine))
        try await healthyWriter.prepare(modelDirectory: tempDir)
        _ = try await healthyWriter.write(
            fileURL: audioURL,
            polish: Polish(),
            maxSegmentSeconds: healthyCap
        )
        let healthySampleCounts = await healthyEngine.recordedSegmentSampleCounts
        XCTAssertEqual(healthySampleCounts.count, 1)
        XCTAssertLessThanOrEqual(healthySampleCounts[0], healthyCap * Int(AudioFileReader.targetSampleRate))
    }

    func testShareExtensionSwipeDismissCleansUpUnsavedFilesAndUnloadsWriter() async throws {
        let container = URL.temporaryDirectory.appending(path: "share-cleanup-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: container) }
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)

        let sourceURL = container.appending(path: "note.wav")
        try writeTone(to: sourceURL, seconds: 2.0)

        // 1. Swipe-dismiss without Save removes staged file, cancels in-flight task, and unloads writer.
        let engine = SegmentRecordingEngine()
        let writer = Writer(transcriber: LocalTranscriber(engine: engine))
        try await writer.prepare(modelDirectory: container)
        let unloadExpectation = expectation(description: "writer unloaded on swipe-dismiss")
        let cleanup = ShareSessionCleanup(onReleaseResources: {
            Task {
                await writer.unload()
                unloadExpectation.fulfill()
            }
        })
        let stagedUnsaved = try SharedImports.stage(from: sourceURL, suggestedExtension: "wav", container: container)
        XCTAssertTrue(cleanup.registerStagedURL(stagedUnsaved))
        XCTAssertEqual(SharedImports.listPending(container: container).count, 1)

        let longTask = Task<Void, Never> {
            _ = try? await Task.sleep(for: .seconds(60))
        }
        cleanup.setActiveTask(longTask)

        cleanup.cleanupOnDismiss()
        await fulfillment(of: [unloadExpectation], timeout: 2.0)

        XCTAssertTrue(longTask.isCancelled, "in-flight transcription task must be cancelled on swipe-dismiss")
        XCTAssertTrue(
            SharedImports.listPending(container: container).isEmpty,
            "unsaved staged file must be deleted from SharedImports on swipe-dismiss"
        )
        let unloadCount = await engine.unloadCount
        XCTAssertEqual(unloadCount, 1)
        let readyAfterUnload = await writer.isReady
        XCTAssertFalse(readyAfterUnload)

        // Late-arriving staged file after dismiss must be removed immediately.
        let lateStaged = try SharedImports.stage(from: sourceURL, suggestedExtension: "wav", container: container)
        XCTAssertFalse(cleanup.registerStagedURL(lateStaged))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lateStaged.path))

        // 2. Saving to Library preserves the staged file while still unloading writer on dismiss.
        let savedEngine = SegmentRecordingEngine()
        let savedWriter = Writer(transcriber: LocalTranscriber(engine: savedEngine))
        try await savedWriter.prepare(modelDirectory: container)
        let savedUnloadExpectation = expectation(description: "writer unloaded after saved dismiss")
        let savedCleanup = ShareSessionCleanup(onReleaseResources: {
            Task {
                await savedWriter.unload()
                savedUnloadExpectation.fulfill()
            }
        })
        let stagedSaved = try SharedImports.stage(from: sourceURL, suggestedExtension: "wav", container: container)
        XCTAssertTrue(savedCleanup.registerStagedURL(stagedSaved))
        savedCleanup.markSavedToLibrary()
        savedCleanup.cleanupOnDismiss()
        await fulfillment(of: [savedUnloadExpectation], timeout: 2.0)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: stagedSaved.path),
            "saved staged file must remain in SharedImports for the main app"
        )
        try? FileManager.default.removeItem(at: stagedSaved)

        // 3. Dropping the coordinator (deinit) cleans up unsaved files even without viewDidDisappear.
        let deinitUnloadExpectation = expectation(description: "deinit releases resources")
        let deinitStaged = try SharedImports.stage(from: sourceURL, suggestedExtension: "wav", container: container)
        do {
            let scopedCleanup = ShareSessionCleanup(onReleaseResources: {
                deinitUnloadExpectation.fulfill()
            })
            XCTAssertTrue(scopedCleanup.registerStagedURL(deinitStaged))
            XCTAssertTrue(FileManager.default.fileExists(atPath: deinitStaged.path))
        }
        await fulfillment(of: [deinitUnloadExpectation], timeout: 2.0)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: deinitStaged.path),
            "deinit must remove unsaved staged files from SharedImports"
        )
    }

    // MARK: - #20 Local Ramble Telemetry & Shareable Bauspiel Stats Card

    func testRambleStatsRecordsNumericMetricsOnlyAndRendersBauspielShareCardPNG() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("secret unicorn passphrase alpha beta gamma")

        await rig.dictation.start()
        await rig.dictation.finish()

        XCTAssertEqual(rig.dictation.statsSnapshot.totalTakes, 1)
        XCTAssertGreaterThanOrEqual(rig.dictation.statsSnapshot.totalWords, 5)
        XCTAssertGreaterThan(rig.dictation.statsSnapshot.totalAudioSeconds, 0)

        // Verify zero words are persisted in the stats JSON file on disk.
        let statsData = try LocalFile.read(rig.dictation.statsStore.fileURL)
        let rawJSON = String(decoding: statsData, as: UTF8.self)
        XCTAssertFalse(rawJSON.contains("unicorn"))
        XCTAssertFalse(rawJSON.contains("passphrase"))

        // Verify deterministic Bauspiel sculpture + rendered PNG export.
        let blocks = BauspielSculptureLayout.generate(from: rig.dictation.statsSnapshot)
        XCTAssertGreaterThanOrEqual(blocks.count, 4)

        let pngData = BauspielStatsCardRenderer.renderPNG(snapshot: rig.dictation.statsSnapshot, scale: 2)
        XCTAssertNotNil(pngData)
        XCTAssertGreaterThan(pngData?.count ?? 0, 512)
    }

    // MARK: - #21 Moment Flags + Eyes-Free Pocket Walk Mode

    func testMomentFlagsDropDuringRecordingPersistAndFilterFlaggedTakes() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("Walking thoughts with important insight.")

        await rig.dictation.start()
        let flag = rig.dictation.dropMomentFlag(label: "Insight")
        XCTAssertNotNil(flag)
        XCTAssertEqual(rig.dictation.activeMomentFlags.count, 1)
        XCTAssertEqual(rig.dictation.flagDroppedCount, 1)

        await rig.dictation.finish()
        let flaggedTake = try XCTUnwrap(rig.store.takes.last)
        XCTAssertEqual(flaggedTake.momentFlags?.count, 1)
        XCTAssertEqual(flaggedTake.momentFlags?.first?.label, "Insight")

        let plainTake = Take(duration: 3, text: "Unflagged take.", state: .written)
        rig.store.insert(plainTake)
        XCTAssertEqual(TakeList.flagged(rig.store.takes).map(\.id), [flaggedTake.id])
    }

    // MARK: - #22 'Ask My Rambles' Local Semantic Recall

    func testAskMyRamblesReturnsRankedAnswersWithAudioCitationChips() throws {
        let root = URL.temporaryDirectory.appending(path: "recall-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TakeStore(root: root)

        let k8sTake = Take(
            duration: 30,
            text: "We decided to deploy the Kubernetes cluster on Monday morning with zero downtime.",
            state: .written
        )
        let groceryTake = Take(
            duration: 10,
            text: "Buy coffee beans and oat milk on the way home.",
            state: .written
        )
        store.insert(k8sTake)
        store.insert(groceryTake)
        store.setTimes([
            TimedWord(text: "We", start: 0.5, end: 0.8),
            TimedWord(text: "decided", start: 1.0, end: 1.5),
            TimedWord(text: "to", start: 1.6, end: 1.8),
            TimedWord(text: "deploy", start: 2.0, end: 2.6),
            TimedWord(text: "the", start: 2.7, end: 2.9),
            TimedWord(text: "Kubernetes", start: 12.2, end: 13.0),
            TimedWord(text: "cluster", start: 13.1, end: 13.8),
            TimedWord(text: "Monday", start: 14.0, end: 14.6),
        ], for: k8sTake.id)

        let response = RambleRecallService.ask(query: "Kubernetes deployment Monday", in: store)
        XCTAssertFalse(response.hits.isEmpty)
        XCTAssertEqual(response.hits.first?.documentID, k8sTake.id)
        let citation = try XCTUnwrap(response.hits.first?.citations.first)
        XCTAssertEqual(citation.formattedTimestamp, "[00:12]")
        XCTAssertEqual(citation.startSeconds, 12.2, accuracy: 0.1)
        XCTAssertFalse(response.answerSummary.isEmpty)
    }

    // MARK: - #23 Ghost Mode & #26 Spoken Action Reminder Pin

    func testGhostModeWritesZeroBytesToTakeStoreCrashStoreAndStats() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.ghostModeEnabled = true
        await rig.engine.say("Confidential board note never written to disk.")

        await rig.dictation.start()
        XCTAssertTrue(rig.dictation.isRecording)
        XCTAssertTrue(rig.store.takes.isEmpty, "Ghost mode must never insert into TakeStore")
        XCTAssertTrue(rig.dictation.crashRecoveryStore.loadAll().isEmpty)

        await rig.dictation.finish()
        XCTAssertTrue(rig.store.takes.isEmpty, "Ghost mode leaves TakeStore completely empty")
        let audioFiles = (try? FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)) ?? []
        XCTAssertTrue(audioFiles.isEmpty, "Ghost mode leaves zero audio files in TakeStore")
        XCTAssertEqual(rig.dictation.statsSnapshot.totalTakes, 0, "Ghost mode skips stats store")
        XCTAssertTrue(rig.dictation.stageResult?.text.contains("Confidential board note") == true)
        XCTAssertTrue(rig.dictation.ghostPersistenceAudit().isZeroTraceVerified)
    }

    func testKeepDictationsNeverWritesZeroCrashRecoveryCheckpoints() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.watchesQuietWhileRecording = false
        rig.dictation.keepDictations = .never
        await rig.engine.say("Ephemeral secret dictation under keep never.")

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        await rig.dictation.start()
        XCTAssertTrue(rig.dictation.isRecording)
        XCTAssertTrue(
            rig.dictation.crashRecoveryStore.loadAll().isEmpty,
            "keepDictations == .never must never write crash-recovery checkpoints on start"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: rig.dictation.crashRecoveryStore.indexURL.path),
            "crash-recovery.json must not be created when keepDictations == .never"
        )

        rig.dictation.pauseRecording(at: t0)
        XCTAssertTrue(rig.dictation.crashRecoveryStore.loadAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.dictation.crashRecoveryStore.indexURL.path))

        rig.dictation.resumeRecording(at: t0.addingTimeInterval(5))
        XCTAssertTrue(rig.dictation.crashRecoveryStore.loadAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.dictation.crashRecoveryStore.indexURL.path))

        await rig.dictation.finish()
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertTrue(rig.dictation.crashRecoveryStore.loadAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.dictation.crashRecoveryStore.indexURL.path))
    }

    func testGhostModeBlocksPersistentContinuationAndWatchImport() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.watchesQuietWhileRecording = false

        // Record one normal take before turning Ghost Mode on.
        await rig.engine.say("Baseline persisted note.")
        await rig.dictation.start()
        await rig.dictation.finish()
        let original = try XCTUnwrap(rig.store.takes.last)
        let beforeAudioFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)) ?? [])
        XCTAssertEqual(rig.store.takes.count, 1)

        // Enable Ghost Mode: continuation and Watch import must not persist takes or audio segments.
        rig.dictation.ghostModeEnabled = true
        let withinWindow = original.recordedAt.addingTimeInterval(60)
        XCTAssertFalse(rig.dictation.canContinue(original), "Ghost Mode must disallow continuing a persisted take")
        XCTAssertNil(rig.dictation.latestContinuableTake(at: withinWindow))

        await rig.engine.say("Sensitive ghost continuation never saved.")
        await rig.dictation.continueRecording(original.id)
        XCTAssertEqual(rig.dictation.phase, .idle)
        XCTAssertNil(rig.dictation.continuingID)
        XCTAssertNil(rig.store.take(original.id)?.pendingContinuation)
        XCTAssertEqual(rig.store.take(original.id)?.text, original.text)
        let afterContinueFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)) ?? [])
        XCTAssertEqual(afterContinueFiles, beforeAudioFiles, "Ghost Mode must write zero continuation audio files")

        // Watch clip intake while Ghost Mode is enabled must not insert into TakeStore or copy audio.
        let inbox = rig.root.appending(path: "WatchGhostInbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let clipURL = inbox.appending(path: "watch-ghost.wav")
        try writeTone(to: clipURL, seconds: 2.0)
        let metadata = WatchTransferMetadata(
            clipID: UUID(),
            recordedAt: Date(timeIntervalSince1970: 1_800_000_500),
            durationSeconds: 2.0,
            flaggedOffsets: [0.5]
        )
        let imported = await rig.dictation.importWatchClip(at: clipURL, metadata: metadata)
        XCTAssertNil(imported, "Ghost Mode must not import persistent Watch takes")
        XCTAssertEqual(rig.store.takes.count, 1)
        let afterWatchFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)) ?? [])
        XCTAssertEqual(afterWatchFiles, beforeAudioFiles, "Ghost Mode must copy zero Watch audio into TakeStore")
        XCTAssertTrue(rig.dictation.ghostPersistenceAudit().isZeroTraceVerified)

        // continueLastTake in Ghost Mode starts a fresh RAM-only ghost recording rather than appending.
        await rig.engine.say("Fresh ghost ramble from CarPlay or intent.")
        await rig.dictation.continueLastTake(at: withinWindow)
        XCTAssertTrue(rig.dictation.isRecording)
        XCTAssertNil(rig.dictation.continuingID)
        await rig.dictation.finish()
        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertEqual(rig.store.take(original.id)?.text, original.text)
        let afterRollingFiles = Set((try? FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path)) ?? [])
        XCTAssertEqual(afterRollingFiles, beforeAudioFiles)
        XCTAssertTrue(rig.dictation.stageResult?.text.contains("Fresh ghost ramble") == true)
    }

    func testSpokenReminderExtractorDetectsEnglishAndRussianActionReminders() throws {
        let english = SpokenReminderExtractor.extract(
            from: "Great meeting today. Remind me to send the revised contract tomorrow at 3 pm. Also don't forget to call Alex tonight."
        )
        XCTAssertEqual(english.count, 2)
        XCTAssertTrue(english[0].title.lowercased().contains("send the revised contract"))
        XCTAssertNotNil(english[0].timeHint)
        XCTAssertTrue(english[1].title.lowercased().contains("call alex"))

        let russian = SpokenReminderExtractor.extract(
            from: "Обсудили релиз. Напомни мне отправить презентацию завтра в 11:00."
        )
        XCTAssertEqual(russian.count, 1)
        XCTAssertTrue(russian[0].title.lowercased().contains("отправить презентацию"))
        XCTAssertNotNil(russian[0].timeHint)
    }
}

private actor SegmentRecordingEngine: BatchASREngineAdapting {
    private(set) var recordedSegmentSampleCounts: [Int] = []
    private(set) var trimCount = 0
    private(set) var unloadCount = 0

    func loadModels(from directory: URL) async throws {}

    func unload() async {
        unloadCount += 1
    }

    func trimMemory() async {
        trimCount += 1
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        recordedSegmentSampleCounts.append(samples.count)
        return ASRResult(
            text: "segment note",
            audioDuration: Double(samples.count) / AudioFileReader.targetSampleRate,
            processingDuration: 0.01
        )
    }

    func transcribe(
        batch: [[Float]],
        timestamps: Bool,
        shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        batch.map { samples in
            recordedSegmentSampleCounts.append(samples.count)
            let words = timestamps
                ? [
                    ASRResult.Word(text: "segment", start: 0.1, end: 0.4),
                    ASRResult.Word(text: "note", start: 0.5, end: 0.8),
                ]
                : []
            return .success(ASRResult(
                text: "segment note",
                words: words,
                audioDuration: Double(samples.count) / AudioFileReader.targetSampleRate,
                processingDuration: 0.01
            ))
        }
    }
}

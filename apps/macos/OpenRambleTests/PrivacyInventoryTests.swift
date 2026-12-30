import DictationCore
import Foundation
import LocalASR
import os
import VoiceLessons
import XCTest

/// Full-life storage inventory and deletion audit for the Mac app:
/// 1. Simulates a full made-up life (legacy migration, lessons, dictations,
///    game, lips + `.e1` caches, offers, loudness, voiceprints, speaker ducking,
///    manual model folders, support logs, stats, dictionary).
/// 2. Walks the entire Application Support folder and `UserDefaults` suite and
///    fails for any file or key lacking an entry in `StorageInventory.macCatalog`
///    (name, what it is, which button deletes it, mode, backup exclusion).
/// 3. Exercises every deletion button ("Delete my voice", lips "Forget",
///    "Delete all") and verifies its exact scope. What a deletion that failed
///    may do later is in `KeptAfterADeletionTests`.
@MainActor
final class PrivacyInventoryTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func basis(_ index: Int, jitter: Float = 0) -> [Float] {
        var vector = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        vector[index] = 1
        if jitter != 0 {
            vector[(index + 1) % vector.count] = jitter
        }
        return SpeakerClustering.l2Normalize(vector) ?? vector
    }

    private func posixMode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let num = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        return num.intValue & 0o777
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        var copy = url
        copy.removeAllCachedResourceValues()
        return try copy.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    /// Populates a realistic full made-up life across every Mac store and
    /// asserts every single file and `UserDefaults` key is accounted for in
    /// `StorageInventory.macCatalog` with the right mode and backup flag.
    func testFullMadeUpLifeMatchesStorageInventoryCatalog() async throws {
        let support = try AppPaths(root: harness.root).support()
        let models = try AppPaths(root: harness.root).models()
        let fm = FileManager.default

        // 1. Seed legacy UserDefaults keys to verify one-time migration and removal.
        let sampleDate = Date(timeIntervalSince1970: 1_750_000_000)
        var legacyUsual = UsualVoice(of: sampleDate)
        let lockRow = Array(repeating: [Float(0.6), Float(0.75), Float(-12), Float(1)], count: 20).flatMap { $0 }
        for _ in 0..<3 { legacyUsual.hear(LeadingEarSource.Voice(mark: [], lock: lockRow), of: sampleDate) }
        harness.defaults.set(try JSONEncoder().encode(["mic-desk": legacyUsual]), forKey: UsualVoiceStore.olderKey)

        var legacyOffers = VoiceOfferState()
        legacyOffers.recordShown(.voice, at: sampleDate)
        harness.defaults.set(try JSONEncoder().encode(legacyOffers), forKey: VoiceOfferStateStore.olderKey)

        let legacyLesson = LessonRecord(base: "deadbeef", ended: sampleDate)
        harness.defaults.set(try JSONEncoder().encode(legacyLesson), forKey: LessonCenter.recordKey)

        // 2. Seed manual model folders and a Personal model tree BEFORE launch so startup hardens them.
        for name in ManualModelFolders.names {
            let dir = models.appending(path: name, directoryHint: .isDirectory)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("weights".utf8).write(to: dir.appending(path: "placeholder.bin", directoryHint: .notDirectory))
        }
        let manualMouthE1 = models.appending(path: "Eyes/mouth.eyes.e1", directoryHint: .notDirectory)
        try LocalFile.writeOutOfBackup(Data("EYEC0001".utf8), to: manualMouthE1)

        let personalRoot = models.appending(path: "Personal", directoryHint: .isDirectory)
        let personalVer = personalRoot.appending(path: "abcdef123456", directoryHint: .isDirectory)
        let personalUnfinished = personalRoot.appending(path: "unfinished", directoryHint: .isDirectory)
        try fm.createDirectory(at: personalVer, withIntermediateDirectories: true)
        try fm.createDirectory(at: personalUnfinished, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: personalRoot.appending(path: "voice.json", directoryHint: .notDirectory))
        try Data("gguf".utf8).write(to: personalVer.appending(path: "voice.gguf", directoryHint: .notDirectory))
        try Data("{}".utf8).write(to: personalVer.appending(path: ".checked.json", directoryHint: .notDirectory))
        try Data("wip".utf8).write(to: personalUnfinished.appending(path: "voice.gguf", directoryHint: .notDirectory))

        // A lesson of the lips that Ramble was quit in the middle of, and what an earlier one had learned.
        let lipLesson = try LipLessonDesk(in: PersonalLips(inModels: models).root)
        let personalLips = models.appending(path: "PersonalLips", directoryHint: .isDirectory)
        try lipLesson.lay(
            EyeNumbers(reader: 1, width: 1, words: [], numbers: [1]), said: "a line", onlyTests: false, at: sampleDate
        )
        try PersonalFilePrivacy.writeOutOfBackup(Data("{}".utf8), to: personalLips.appending(path: "lips.json"))
        try PersonalFilePrivacy.writeOutOfBackup(Data("gguf".utf8), to: personalLips.appending(path: "abcdef123456/lips.gguf"))

        // 2b. Seed History and Voiceprints BEFORE launch so AppState loads them into memory too.
        let spoken = basis(0)
        let whispered = basis(1)
        let colleague = basis(2)
        let vpStore = VoiceprintStore(fileURL: support.appending(path: "voiceprints.json", directoryHint: .notDirectory))
        try vpStore.upsert(name: "Sister", embedding: basis(0, jitter: 0.04))
        try vpStore.upsert(name: "Colleague", embedding: colleague)

        let historyStore = DictationHistoryStore(directory: support.appending(path: "History", directoryHint: .isDirectory))
        _ = try historyStore.record(
            text: "Made up dictation.",
            audio: nil,
            limit: DictationHistoryStore.keepAll,
            date: sampleDate,
            appCategory: .notes
        )
        // It waits for the next lesson of the lips.
        let waits = try XCTUnwrap(historyStore.load().first?.id)
        try LipLessonShelf(in: personalLips).lay(EyeNumbers(reader: 1, width: 1, words: [], numbers: [1]), of: waits)
        harness.defaults.set(true, forKey: AppState.learnsFromDictationsKey)

        // 3. Launch AppState — migrates legacy keys, hardens Personal & manual folders.
        let state = harness.makeState()
        XCTAssertEqual(state.history.count, 1)
        XCTAssertEqual(state.voiceprints.count, 2)

        // Legacy UserDefaults keys must be gone after migration.
        XCTAssertNil(harness.defaults.object(forKey: UsualVoiceStore.olderKey))
        XCTAssertNil(harness.defaults.object(forKey: VoiceOfferStateStore.olderKey))
        XCTAssertNil(harness.defaults.object(forKey: LessonCenter.recordKey))

        // 4. Voice Lock profile (spoken + whispered + loudness) and cleaner owner.
        var profile = VoiceLockProfile(
            embedding: spoken,
            enrolledSeconds: 15,
            sampleCount: 1,
            enrolledDeviceUID: "mic-desk",
            updatedAt: sampleDate,
            prototypes: [
                VoiceLockPrototype(
                    slot: .anchorClean,
                    embedding: spoken,
                    voicedSeconds: 15,
                    rmsDBFS: -20.5,
                    inputDecibels: -3.0,
                    snrDB: 24,
                    immutable: true,
                    updatedAt: sampleDate
                ),
                VoiceLockPrototype(
                    slot: .whispered,
                    embedding: whispered,
                    voicedSeconds: 8,
                    rmsDBFS: -38.0,
                    snrDB: 14,
                    immutable: false,
                    updatedAt: sampleDate
                ),
            ]
        )
        profile.keepInputLevel(-3.0)
        try XCTUnwrap(state.voiceLockStore).replaceAll(with: profile)
        state.voiceLockProfiles = ["mic-desk": profile]
        state.voiceLockProfile = profile
        state.voiceLockEnabled = true
        XCTAssertNotNil(state.ownLoudness(on: "mic-desk", level: -3.0))

        let cleanerOwner = try XCTUnwrap(VoiceCleanerOwner(
            embedding: [Float](repeating: 0.1, count: VoiceCleanerOwner.dimension),
            of: profile,
            updatedAt: sampleDate
        ))
        try XCTUnwrap(state.voiceCleanerOwnerStore).save(cleanerOwner)

        // 4b. Built-in three-mic owner direction prior (~51 KB POD, 0600, excluded from backups)
        //     and whisper-owner mouth place (64 KB POD, 0600, excluded from backups).
        let directionURL = support.appending(path: ThreeMicSettings.directionPriorFileName, directoryHint: .notDirectory)
        try LocalFile.writeOutOfBackup(Data(repeating: 0x42, count: 51_200), to: directionURL)
        XCTAssertTrue(try XCTUnwrap(state.threeMicDirectionStore).hasStoredPrior)
        let placeURL = support.appending(path: ThreeMicSettings.whisperOwnerPlaceFileName, directoryHint: .notDirectory)
        try LocalFile.writeOutOfBackup(Data(repeating: 0x43, count: 65_536), to: placeURL)
        XCTAssertTrue(try XCTUnwrap(state.whisperOwnerPlaceStore).hasStoredPlace)

        // 5. Crash draft, stats, support log, transient volume.json, game story, lip sums.
        let draftStore = try XCTUnwrap(state.crashRecoveryDraftStore)
        try draftStore.saveCheckpoint(CrashRecoveryDraft(
            id: UUID(),
            startedAt: sampleDate,
            lastCheckpointAt: sampleDate,
            activeSpeechDuration: 1.5,
            partialTranscript: "Draft text",
            status: .interrupted
        ))
        _ = try XCTUnwrap(state.rambleStatsStore).record(
            RambleTakeMetrics(wordCount: 3, audioSeconds: 1.5, recordedAt: sampleDate)
        )
        state.countSigns(
            TakeSigns(session: DictationSessionID(), text: "Made up", sawLips: true, isWhispered: true), id: nil, at: sampleDate
        )
        await state.signsCounting?.value
        state.diagnostics.record(.dictationCompleted)
        state.diagnostics.flush()

        let volumeURL = try AppPaths(root: harness.root).volumeNote()
        try LocalFile.writeOutOfBackup(
            try JSONEncoder().encode(TurnedDownVolume(device: "BuiltInSpeaker", before: 0.7, during: 0.2)),
            to: volumeURL
        )

        harness.defaults.set(2, forKey: GameRunner.nextStoryPreferenceKey)
        harness.defaults.set(true, forKey: AppState.historyWasDamagedKey)
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        harness.defaults.set(true, forKey: AppState.learnsYourLipsKey)

        let lipSums = try AppPaths(root: harness.root).lipSums()
        try LocalFile.ensurePrivateDirectory(at: lipSums)
        for fileName in [
            "cam-0123456789abcdef-normal.ormsum",
            "cam-0123456789abcdef-normal.eyes",
            "cam-0123456789abcdef-normal.eyes.e1",
            "own-abcdef123456.eyes",
            "own-abcdef123456.eyes.e1",
            OreCameraOffsetTracker.storeFilename,
        ] {
            try LocalFile.writeOutOfBackup(Data("lip".utf8), to: lipSums.appending(path: fileName, directoryHint: .notDirectory))
        }
        state.refreshLipLearningSummaryFromDiskIfNeeded()

        // 6. Audit EVERY file in support and EVERY key in UserDefaults against StorageInventory.macCatalog.
        let violations = try StorageInventory.audit(
            supportDirectory: support,
            defaults: harness.defaults,
            suiteName: harness.suiteName,
            catalog: StorageInventory.macCatalog,
            checkBackupExclusion: true
        )
        XCTAssertEqual(violations, [], "Unexpected or improperly protected store found: \(violations)")

        // Verify an unlisted file or unlisted defaults key fails the audit immediately.
        let rogueFile = support.appending(path: "rogue-undecided.json", directoryHint: .notDirectory)
        try Data("x".utf8).write(to: rogueFile)
        harness.defaults.set("x", forKey: "rogueUndecidedKey")
        let rogueViolations = try StorageInventory.audit(
            supportDirectory: support,
            defaults: harness.defaults,
            suiteName: harness.suiteName,
            catalog: StorageInventory.macCatalog,
            checkBackupExclusion: true
        )
        XCTAssertTrue(rogueViolations.contains { $0.contains("rogue-undecided.json") })
        XCTAssertTrue(rogueViolations.contains { $0.contains("rogueUndecidedKey") })
        try fm.removeItem(at: rogueFile)
        harness.defaults.removeObject(forKey: "rogueUndecidedKey")

        // 7. "Delete my voice" removes profile + loudness, cleaner sample, usual voices,
        //    lesson numbers, and offer counts. Voices named in recordings stay, however
        //    alike they sound, and so do LipSums, History, Personal model, stats, and dictionary.
        XCTAssertTrue(state.resetVoiceLockProfile())
        XCTAssertNil(state.problem(of: .forgetMyVoice))
        XCTAssertNil(state.ownLoudness(on: "mic-desk", level: -3.0))
        XCTAssertFalse(fm.fileExists(atPath: support.appending(path: "voice-lock-profile.json").path))
        XCTAssertFalse(fm.fileExists(atPath: support.appending(path: "voice-cleaner-owner.json").path))
        XCTAssertFalse(fm.fileExists(atPath: support.appending(path: UsualVoiceStore.fileName).path))
        XCTAssertFalse(fm.fileExists(atPath: support.appending(path: "last-voice-lesson.json").path))
        XCTAssertFalse(fm.fileExists(atPath: support.appending(path: VoiceOfferStateStore.fileName).path))
        XCTAssertFalse(fm.fileExists(atPath: directionURL.path))
        XCTAssertFalse(fm.fileExists(atPath: placeURL.path))
        XCTAssertEqual(state.voiceprints.map(\.name), ["Colleague", "Sister"])
        XCTAssertTrue(fm.fileExists(atPath: lipSums.path), "Delete my voice leaves LipSums to the lips’ own Delete button")
        XCTAssertTrue(fm.fileExists(atPath: personalLips.appending(path: "lips.json").path))
        XCTAssertFalse(fm.fileExists(atPath: personalLips.appending(path: LipLessonDesk.name).path), "gone since the start")
        XCTAssertTrue(fm.fileExists(atPath: personalLips.appending(path: LipLessonShelf.name).path))
        XCTAssertTrue(fm.fileExists(atPath: personalRoot.path), "Delete my voice leaves the personal model to its own delete button")
        XCTAssertTrue(fm.fileExists(atPath: support.appending(path: "ramble-stats.json").path))
        XCTAssertTrue(fm.fileExists(atPath: support.appending(path: WhispersAndLipsStore.fileName).path))

        // 8. Lips "Forget" removes LipSums. The compiled copy of the shipped mouth.eyes holds nothing of the person.
        XCTAssertTrue(state.forgetLearnedLips())
        XCTAssertNil(state.problem(of: .forgetLips))
        XCTAssertFalse(fm.fileExists(atPath: lipSums.path))
        XCTAssertFalse(fm.fileExists(atPath: personalLips.path))
        XCTAssertTrue(fm.fileExists(atPath: manualMouthE1.path))

        // 9. "Delete all" removes dictations, drafts, LipSums, offer counts, three-mic direction prior, and game's next story,
        //    while leaving personal model, colleague voiceprint, stats, and dictionary intact.
        state.voiceOfferState.recordShown(.voice, at: sampleDate)
        try LocalFile.writeOutOfBackup(Data(repeating: 0x42, count: 51_200), to: directionURL)
        try LocalFile.writeOutOfBackup(Data(repeating: 0x43, count: 65_536), to: placeURL)
        try LocalFile.ensurePrivateDirectory(at: lipSums)
        try LocalFile.writeOutOfBackup(Data("sum".utf8), to: lipSums.appending(path: "cam-0123456789abcdef-normal.ormsum"))
        state.refreshLipLearningSummaryFromDiskIfNeeded()
        XCTAssertTrue(state.canClearHistory)

        state.clearHistory()
        XCTAssertFalse(state.historyClearFailed)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: lipSums.path))
        XCTAssertFalse(fm.fileExists(atPath: support.appending(path: VoiceOfferStateStore.fileName).path))
        XCTAssertFalse(fm.fileExists(atPath: directionURL.path))
        XCTAssertFalse(fm.fileExists(atPath: placeURL.path))
        XCTAssertEqual(state.voiceOfferState, VoiceOfferState())
        XCTAssertNil(harness.defaults.object(forKey: GameRunner.nextStoryPreferenceKey))
        XCTAssertNil(harness.defaults.object(forKey: AppState.historyWasDamagedKey))
        XCTAssertTrue(fm.fileExists(atPath: personalRoot.path))
        XCTAssertTrue(fm.fileExists(atPath: support.appending(path: "ramble-stats.json").path))
        XCTAssertTrue(fm.fileExists(atPath: support.appending(path: WhispersAndLipsStore.fileName).path))
        XCTAssertEqual(vpStore.load().map(\.name), ["Colleague", "Sister"])
    }

    func testQueuedThreeMicDirectionEnrollmentCannotWriteBackAfterDeleteAllOrForgetVoice() async throws {
        let quiet = Self.synthesizeQuietThreeChannelScene(sampleRate: 16_000, seconds: 3.0)
        for eraseAll in [true, false] {
            let localHarness = try AppHarness()
            defer { localHarness.tearDown() }
            let state = localHarness.makeState()
            let store = try XCTUnwrap(state.threeMicDirectionStore)
            XCTAssertTrue(store.enroll(planar: quiet, sampleRate: 16_000))
            XCTAssertTrue(store.hasStoredPrior)
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))

            let provider = OreThreeMicProvider(isEnabled: { true }, directionStore: store)
            state.voiceLockEnabled = true
            state.threeMicProvider = provider
            provider.knowsVoice = true

            let session = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
            _ = try XCTUnwrap(session.processPlanar(quiet))
            _ = try XCTUnwrap(session.flush())

            let started = OSAllocatedUnfairLock(initialState: false)
            let done = OSAllocatedUnfairLock(initialState: false)
            let proceed = DispatchSemaphore(value: 0)
            var signaledProceed = false
            defer { if !signaledProceed { proceed.signal() } }
            let enrolled = OSAllocatedUnfairLock<Bool?>(initialState: nil)
            let enroller = ThreeMicQuietDirectionEnroller(generationChecked: { generation in
                started.withLock { $0 = true }
                _ = proceed.wait(timeout: .now() + 5)
                let wrote = session.enrollQuietOwnerDirection(expectedGeneration: generation)
                enrolled.withLock { $0 = wrote }
                done.withLock { $0 = true }
                return wrote
            })

            state.enrollQuietThreeMicDirection(enroller)
            for _ in 0..<12_000 where !started.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(started.withLock { $0 })

            if eraseAll {
                state.clearHistory()
                for _ in 0..<12_000 where state.isClearingHistory {
                    try await Task.sleep(for: .milliseconds(5))
                }
            } else {
                XCTAssertTrue(state.resetVoiceLockProfile())
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))

            signaledProceed = true
            proceed.signal()
            for _ in 0..<12_000 where !done.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(done.withLock { $0 })
            XCTAssertEqual(enrolled.withLock { $0 }, false, "queued enrollment must not commit after deletion")
            XCTAssertFalse(store.hasStoredPrior)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
        }
    }

    private static func synthesizeQuietThreeChannelScene(sampleRate: Int, seconds: Double) -> [[Float]] {
        let count = Int(Double(sampleRate) * seconds)
        let sr = Double(sampleRate)
        var owner = [Float](repeating: 0, count: count)
        var rng: UInt64 = 0xCAFE_BABE_0000_0001
        func nextUniform() -> Float {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(rng >> 33) / Double(1 << 31)) - 1.0
        }
        var phase = 0.0
        var lp: Float = 0
        for i in 0..<count {
            let t = Double(i) / sr
            if (t >= 0.4 && t < 1.4) || (t >= 1.9 && t < 2.8) {
                let f0 = 130.0 * (1.0 + 0.10 * sin(2 * .pi * 1.5 * t))
                phase += f0 / sr
                if phase >= 1.0 { phase -= 1.0 }
                let exc: Float = (phase < 0.08 ? 1.0 : -0.087) + 0.25 * nextUniform()
                lp = 0.55 * lp + 0.45 * exc
                let env = Float(0.45 + 0.55 * (0.5 - 0.5 * cos(2 * .pi * 3.5 * t)))
                owner[i] = 0.14 * env * lp
            }
        }
        return (0..<3).map { _ in
            (0..<count).map { owner[$0] + 0.0003 * nextUniform() }
        }
    }
}

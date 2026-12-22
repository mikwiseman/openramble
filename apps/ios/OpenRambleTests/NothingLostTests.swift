import AVFoundation
import DictationCore
import LocalASR
import XCTest
@testable import OpenRamble

/// What a person said is never lost, never kept past its welcome, and never
/// counted twice.
@MainActor
final class NothingLostTests: XCTestCase {

    // MARK: - A shared voice note

    /// Phrases with a pause after each, short enough that the planner has a
    /// pause within reach of every cut, and out of step with whole seconds.
    private func talk(phrases: Int, quietAfter: Int? = nil, quietSeconds: TimeInterval = 0) -> [Float] {
        (0..<phrases).flatMap { index in
            speech(seconds: 1.1) + quiet(seconds: 0.41)
                + (index == quietAfter ? quiet(seconds: quietSeconds) : [])
        }
    }

    private func write(_ samples: [Float], cap: Int) async throws -> (Writer.Words, [[Float]]) {
        let folder = URL.temporaryDirectory.appending(path: "shared-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appending(path: "note.wav")
        try writePCM(samples, to: note)
        let engine = KeepingEngine()
        let writer = Writer(transcriber: LocalTranscriber(engine: engine))
        try await writer.prepare(modelDirectory: folder)
        let words = try await writer.write(fileURL: note, polish: Polish(), maxSegmentSeconds: cap)
        return (words, await engine.pieces)
    }

    private func loud(_ samples: some Sequence<Float>) -> Int {
        samples.reduce(0) { $0 + (abs($1) > 0.05 ? 1 : 0) }
    }

    func testASharedNoteIsCutInItsPausesAndNoneOfItsSpeechIsLost() async throws {
        let notes = [
            talk(phrases: 17),
            talk(phrases: 98),
            // Someone puts the phone down for over a minute and goes on.
            talk(phrases: 58, quietAfter: 22, quietSeconds: 75),
        ]
        for cap in [8, 20] {
            for note in notes {
                let (words, pieces) = try await write(note, cap: cap)
                XCTAssertGreaterThan(pieces.count, 1)
                for piece in pieces {
                    XCTAssertLessThanOrEqual(piece.count, cap * 16_000, "the share sheet has room for no more")
                    // Close inside each end: a pause, not a word.
                    XCTAssertEqual(loud(piece.suffix(1_200)), 0, "a piece ends in a pause")
                    if piece != pieces.first {
                        XCTAssertEqual(loud(piece.prefix(1_200)), 0, "a piece begins in a pause")
                    }
                }
                XCTAssertEqual(pieces.reduce(0) { $0 + loud($1) }, loud(note), "all the speech, once")
                XCTAssertEqual(words.audioDuration, Double(note.count) / 16_000, accuracy: 0.05)
                for (one, next) in zip(words.heard, words.heard.dropFirst()) {
                    XCTAssertLessThanOrEqual(one.start, next.start)
                }
            }
        }
    }

    // MARK: - A shaped text

    func testNewWordsAreNotHiddenBehindAnOldShape() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await rig.engine.say("we ship on friday")
        await app.start()
        await app.finish()
        let id = try XCTUnwrap(rig.store.takes.last?.id)

        // Continued.
        await app.shapeTake(id, recipe: .bullets, intelligence: nil)
        XCTAssertNotNil(rig.store.take(id)?.shapedText)
        await rig.engine.say("and tell the team")
        await app.continueRecording(id)
        await app.finish()
        XCTAssert(try XCTUnwrap(rig.store.take(id)).text.contains("team"))
        XCTAssertNil(rig.store.take(id)?.shapedText)
        XCTAssertNil(rig.store.take(id)?.shapeRecipeID)

        // Written again.
        await app.shapeTake(id, recipe: .email, intelligence: nil)
        await rig.engine.say("we ship on monday")
        await app.writeAgain(id)
        XCTAssertNil(rig.store.take(id)?.shapedText)

        // Edited by hand.
        await app.shapeTake(id, recipe: .bullets, intelligence: nil)
        var edited = try XCTUnwrap(rig.store.take(id))
        edited.text = "We ship on Tuesday"
        rig.store.update(edited)
        XCTAssertNil(rig.store.take(id)?.shapedText)

        // Anything else about the take leaves the shape alone.
        await app.shapeTake(id, recipe: .bullets, intelligence: nil)
        app.addMomentFlag(to: id, at: 0.5)
        XCTAssertNotNil(rig.store.take(id)?.shapedText)
        XCTAssertEqual(rig.store.take(id)?.shapeRecipeID, "bullets")
    }

    // MARK: - Drafts of takes that were cut off

    private func cutOff(_ rig: Rig, words: String, recordedAt: Date = .now) throws -> Take {
        let id = UUID()
        let name = "\(id.uuidString).wav"
        try writeTone(to: rig.store.audioFolder.appending(path: name), seconds: 2)
        let take = Take(id: id, recordedAt: recordedAt, duration: 0, state: .writing, audioFileName: name)
        rig.store.insert(take)
        try rig.dictation.crashRecoveryStore.saveCheckpoint(CrashRecoveryDraft(
            id: id, startedAt: recordedAt, lastCheckpointAt: recordedAt, activeSpeechDuration: 2,
            audioRelativePath: name, partialTranscript: words
        ))
        rig.dictation.refreshPendingRecoveryDrafts()
        return take
    }

    func testADraftGoesWhenItsTakeIsWritten() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let take = try cutOff(rig, words: "half a secret")
        XCTAssertEqual(rig.dictation.pendingRecoveryDrafts.map(\.id), [take.id])
        await rig.dictation.modelBecameReady(at: rig.root)
        XCTAssertEqual(rig.store.take(take.id)?.state, .written)
        XCTAssert(rig.dictation.crashRecoveryStore.loadAll().isEmpty)
        XCTAssert(rig.dictation.pendingRecoveryDrafts.isEmpty)
    }

    func testADraftGoesWhenItsTakeIsDeleted() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let take = try cutOff(rig, words: "half a secret")
        let other = try cutOff(rig, words: "another one")
        rig.dictation.delete(take.id)
        XCTAssertEqual(rig.dictation.crashRecoveryStore.loadAll().map(\.id), [other.id])
        XCTAssertEqual(rig.dictation.pendingRecoveryDrafts.map(\.id), [other.id])
    }

    func testADraftGoesWhenItsTakeExpires() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let long = Date.now.addingTimeInterval(-400 * 86_400)
        var old = try cutOff(rig, words: "a year old", recordedAt: long)
        old.state = .written
        old.text = "A year old."
        rig.store.update(old)
        let fresh = try cutOff(rig, words: "just now")
        rig.dictation.keepDictations = .thirtyDays
        XCTAssertNil(rig.store.take(old.id))
        XCTAssertEqual(rig.dictation.crashRecoveryStore.loadAll().map(\.id), [fresh.id])

        rig.dictation.keepDictations = .never
        XCTAssert(rig.dictation.crashRecoveryStore.loadAll().isEmpty, "nothing is kept, drafts included")
    }

    // MARK: - The Markdown vault

    func testNothingIsExportedUntilAFolderIsChosen() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.markdownVaultAutoExportEnabled = true
        await app.start()
        await app.finish()
        XCTAssertEqual(app.exportAllTakesToMarkdownVault(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.oldVault.path), "no copies where nobody can look")

        let vault = rig.root.appending(path: "Vault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        try app.setMarkdownVaultFolder(vault)
        XCTAssertEqual(app.markdownVaultFolderName, "Vault")
        XCTAssertEqual(app.exportAllTakesToMarkdownVault(), 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.path).count, 1)
    }

    private func leaveOldNotes(_ notes: [String: String], in rig: Rig) throws {
        for (name, text) in notes {
            let note = rig.oldVault.appending(path: name)
            try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: note)
        }
    }

    private func notes(in folder: URL) throws -> [String: String] {
        let paths = FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []
        return Dictionary(uniqueKeysWithValues: paths.filter { $0.hasSuffix(".md") }.map { path in
            (path, String(decoding: FileManager.default.contents(atPath: folder.appending(path: path).path) ?? Data(), as: UTF8.self))
        })
    }

    func testOldCopiesMoveToTheFolderThePersonChooses() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        try leaveOldNotes(["a.md": "old a", "b.md": "old b", "c.md": "the same", "2025/d.md": "old d"], in: rig)
        let folder = rig.root.appending(path: "Vault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in ["b.md": "mine", "b-2.md": "mine too", "c.md": "the same"] {
            try Data(text.utf8).write(to: folder.appending(path: name))
        }
        try rig.dictation.setMarkdownVaultFolder(folder)
        XCTAssertEqual(try notes(in: folder), [
            "a.md": "old a", "b.md": "mine", "b-2.md": "mine too", "b-3.md": "old b", "c.md": "the same", "2025/d.md": "old d",
        ])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.oldVault.path))
        XCTAssertNil(rig.dictation.notice)
    }

    func testAnOldCopyStaysWhenItCannotBeMoved() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        try leaveOldNotes(["a.md": "old a"], in: rig)
        let folder = rig.root.appending(path: "Vault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertFalse(try rig.dictation.setMarkdownVaultFolder(folder), "Settings says that some stayed")
        XCTAssertEqual(try notes(in: rig.oldVault), ["a.md": "old a"])

        // Another folder, another try.
        let other = rig.root.appending(path: "Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssert(try rig.dictation.setMarkdownVaultFolder(other))
        XCTAssertEqual(try notes(in: other), ["a.md": "old a"])
    }

    func testDeleteAllDeletesTheOldCopiesAndNotTheChosenFolder() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let folder = rig.root.appending(path: "Vault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try rig.dictation.setMarkdownVaultFolder(folder)
        try Data("mine".utf8).write(to: folder.appending(path: "mine.md"))
        try leaveOldNotes(["a.md": "old a"], in: rig)
        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssertEqual(try notes(in: rig.oldVault).count, 1, "they stay until then")
        rig.dictation.deleteAllTakes()
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.oldVault.path))
        XCTAssertEqual(try notes(in: folder), ["mine.md": "mine"])
    }

    // MARK: - Spotlight

    func testSpotlightShowsWhatHistoryHasAndNothingElse() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let old = Take(recordedAt: .now.addingTimeInterval(-20 * 86_400), duration: 2, text: "Three weeks old", state: .written)
        rig.store.insert(old)
        XCTAssert(rig.spotlight.texts.isEmpty, "only when asked for")
        app.spotlightIndexingEnabled = true
        await app.spotlightSettled()
        XCTAssertEqual(rig.spotlight.texts, [old.id: "Three weeks old"])

        await rig.engine.say("we ship on friday")
        await app.start()
        await app.finish()
        let id = try XCTUnwrap(rig.store.takes.last?.id)
        XCTAssertEqual(rig.spotlight.texts.count, 2)

        // Edited.
        var edited = try XCTUnwrap(rig.store.take(id))
        edited.text = "We ship on Monday"
        rig.store.update(edited)
        XCTAssertEqual(rig.spotlight.texts[id], "We ship on Monday")

        // Expired.
        app.keepDictations = .sevenDays
        XCTAssertEqual(Array(rig.spotlight.texts.keys), [id])

        // Deleted.
        app.delete(id)
        XCTAssert(rig.spotlight.texts.isEmpty)

        // Kept nowhere: Spotlight never hears of it.
        app.keepDictations = .never
        await rig.engine.say("a passing thought")
        await app.start()
        await app.finish()
        XCTAssertEqual(app.stageResult?.hasWords, true)
        XCTAssertFalse(rig.spotlight.given.contains { $0.localizedCaseInsensitiveContains("passing") })

        // Turned off.
        app.keepDictations = .forever
        await app.start()
        await app.finish()
        XCTAssertEqual(rig.spotlight.texts.count, 1)
        app.spotlightIndexingEnabled = false
        await app.spotlightSettled()
        XCTAssert(rig.spotlight.texts.isEmpty)
    }

    func testATakeThatExpiresWhileTheAppIsAwayGoesWhenItIsOpenedAgain() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.keepDictations = .sevenDays
        app.spotlightIndexingEnabled = true
        await app.spotlightSettled()
        rig.store.insert(Take(recordedAt: .now.addingTimeInterval(-8 * 86_400), duration: 2, text: "Last week", state: .written))
        XCTAssertEqual(rig.spotlight.texts.count, 1)
        app.handleApplicationState(active: false)
        XCTAssertEqual(rig.store.takes.count, 1)
        app.handleApplicationState(active: true)
        XCTAssert(rig.store.takes.isEmpty)
        XCTAssert(rig.spotlight.texts.isEmpty)
    }

    func testAtLaunchSpotlightLosesWhatAnEarlierVersionLeft() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let takes = (0..<45).map { Take(recordedAt: .now.addingTimeInterval(Double($0)), duration: 1, text: "Take \($0)", state: .written) }
        for take in takes { rig.store.insert(take) }
        rig.defaults.set(true, forKey: Dictation.spotlightKey)
        let spotlight = FakeSpotlight(left: [UUID(): "deleted long ago", takes[0].id: "Take zero, before it was edited"])
        let next = Dictation(
            store: rig.store, writer: Writer(transcriber: LocalTranscriber(engine: FakeEngine())), recorder: FakeRecorder(),
            liveActivity: nil, defaults: rig.defaults, keyboardContainer: rig.group,
            spotlight: spotlight.shelf, oldVault: rig.oldVault, autoCopy: { _ in }
        )
        // Deleted while the rest is still going in: it must not come back.
        next.delete(takes[1].id)
        await next.spotlightSettled()
        let left = takes.filter { $0.id != takes[1].id }
        XCTAssertEqual(spotlight.texts, Dictionary(uniqueKeysWithValues: left.map { ($0.id, $0.text) }))
    }

    // MARK: - Ghost Mode

    private func ghostSounds() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("ghost-") }
    }

    func testAGhostTakeThatCouldNotBeWrittenWaitsForAnotherTry() async throws {
        Dictation.removeLeftSound()
        var copies: [String] = []
        let rig = await Rig(autoCopy: { copies.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.ghostModeEnabled = true
        await rig.engine.fail(.inferenceFailed("no room"))
        await app.start()
        await app.finish()

        let failed = try XCTUnwrap(app.stageResult)
        XCTAssertEqual(failed.state, .failed(Dictation.describe(ASREngineError.inferenceFailed("no room"))))
        XCTAssertNotEqual(app.notice, .message(String(localized: "No words were heard in this recording.")))
        XCTAssertEqual(try ghostSounds().count, 1, "the sound waits")

        // Still no luck: it goes on waiting, with the reason.
        await app.retryGhost()
        XCTAssertEqual(app.stageResult?.state, failed.state)
        XCTAssertEqual(try ghostSounds().count, 1)

        await rig.engine.fail(nil)
        await rig.engine.say("only for me")
        await app.retryGhost()
        XCTAssertEqual(app.stageResult?.id, failed.id)
        XCTAssertEqual(app.stageResult?.state, .written)
        XCTAssertEqual(copies, [try XCTUnwrap(app.stageResult?.text)])
        XCTAssert(try ghostSounds().isEmpty, "written, so the sound is gone")
        XCTAssert(rig.store.takes.isEmpty)
        XCTAssertEqual(app.statsSnapshot.totalTakes, 0)
    }

    func testTheSoundOfAFailedGhostTakeGoesWhenItIsClearedOrTheNextOneStarts() async throws {
        Dictation.removeLeftSound()
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.ghostModeEnabled = true
        await rig.engine.fail(.inferenceFailed("no room"))
        await app.start()
        await app.finish()
        XCTAssertEqual(try ghostSounds().count, 1)
        app.clearStageResult()
        XCTAssertNil(app.stageResult)
        XCTAssert(try ghostSounds().isEmpty)

        await app.start()
        await app.finish()
        let first = try ghostSounds()
        await app.start()
        XCTAssertNil(app.stageResult)
        XCTAssert(try Set(ghostSounds()).isDisjoint(with: first))
        app.discard()
        XCTAssert(try ghostSounds().isEmpty)
    }

    func testAGhostTakeSaysNothingWasHeardOnlyWhenNothingWas() async throws {
        Dictation.removeLeftSound()
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.ghostModeEnabled = true
        await rig.engine.say("")
        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssertEqual(rig.dictation.notice, .message(String(localized: "No words were heard in this recording.")))
        XCTAssertNil(rig.dictation.stageResult)
        XCTAssert(try ghostSounds().isEmpty)
    }

    func testAGhostTakeRecordedBeforeTheModelIsOpenIsNotLost() async throws {
        Dictation.removeLeftSound()
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.ghostModeEnabled = true
        await app.start()
        await app.finish()
        XCTAssertEqual(app.stageResult?.state, .failed(Dictation.describe(Writer.Failure.notReady)))
        await app.modelBecameReady(at: rig.root)
        await app.retryGhost()
        XCTAssertEqual(app.stageResult?.hasWords, true)
        XCTAssert(try ghostSounds().isEmpty)
    }

    func testOnlyWordsKeptNowhereElseAreOnTheStage() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.ghostModeEnabled = true
        await rig.engine.say("only for me")
        await app.start()
        await app.finish()
        let ghost = try XCTUnwrap(app.stageResult)
        XCTAssertTrue(app.stageIsGhost)

        // Turning Ghost Mode off does not take the words away, and neither
        // does a file that is written meanwhile: that one is in History.
        app.ghostModeEnabled = false
        let file = rig.root.appending(path: "voice note.wav")
        try writeTone(to: file, seconds: 2)
        await app.open(file: file)
        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertEqual(app.stageResult, ghost)

        app.keepDictations = .never
        await app.start()
        XCTAssertNil(app.stageResult, "the next take clears it")
        await app.finish()
        XCTAssertEqual(app.stageResult?.hasWords, true)
        XCTAssertFalse(app.stageIsGhost)
    }

    func testSoundLeftByAClosedAppIsRemovedAtLaunch() throws {
        let folder = URL.temporaryDirectory.appending(path: "launch-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID().uuidString
        for name in ["ghost-\(id).wav", "ramble-discard-\(id).wav", "openramble-teach-\(id).wav", "something else.wav"] {
            try writeTone(to: folder.appending(path: name), seconds: 0.1)
        }
        Dictation.removeLeftSound(in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["something else.wav"])
    }

    // MARK: - Whisper Mode

    func testSilenceIsNotAWhisper() throws {
        let file = URL.temporaryDirectory.appending(path: "whisper-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let (_, continuation) = AsyncStream<[Float]>.makeStream()
        let sink = try AudioSink(url: file, continuation: continuation)
        defer { _ = sink.close() }
        func hears(_ peak: Float, whispering: Bool) throws -> Bool {
            try sink.receive((0..<16_000).map { peak * sin(Float($0) * 0.08) }, rate: 16_000)
            return Dictation.hears(sink.decibels, whispering: whispering)
        }
        XCTAssertFalse(try hears(0, whispering: true))
        XCTAssertFalse(try hears(0.0005, whispering: true), "the hiss of a microphone")
        XCTAssertTrue(try hears(0.003, whispering: true), "a whisper")
        XCTAssertFalse(try hears(0.003, whispering: false))
        XCTAssertTrue(try hears(0.1, whispering: false))
        sink.isPaused = true
        XCTAssertFalse(Dictation.hears(sink.decibels, whispering: true))
    }

    // MARK: - The Lock Screen

    func testTheLockScreenClockStandsStillWhilePaused() async throws {
        let card = LiveActivityController()
        let rig = await Rig(liveActivity: card, autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await app.start()
        let began = try XCTUnwrap(card.state?.startedAt)
        XCTAssertEqual(card.state?.stage, .listening)

        app.pauseRecording(at: began.addingTimeInterval(12))
        XCTAssertEqual(card.state?.stage, .paused)
        XCTAssertEqual(try XCTUnwrap(card.state?.duration), 12, accuracy: 0.1)

        // Half a minute later it goes on from twelve seconds.
        app.resumeRecording(at: began.addingTimeInterval(42))
        XCTAssertEqual(card.state?.stage, .listening)
        XCTAssertEqual(try XCTUnwrap(card.state?.startedAt).timeIntervalSince(began), 30, accuracy: 0.1)
        await app.finish()
        XCTAssertEqual(card.state?.stage, .written)
    }

    // MARK: - Fixing a word

    func testOnlyAWordThatIsNoWordOfTheLanguageTeachesByItself() {
        let english = "I think there is a meeting on Friday with everyone from the team"
        for word in ["there", "There", "meeting", "Friday"] {
            XCTAssertTrue(OrdinaryWords.contains(word, in: english, keyboards: ["en-US"]), word)
        }
        for word in ["superbase", "kubernetis", "Wizeman"] {
            XCTAssertFalse(OrdinaryWords.contains(word, in: english, keyboards: ["en-US"]), word)
        }
        // A Russian word is ordinary in Russian, whatever the keyboard.
        let russian = "Завтра утром мы встречаемся с командой и обсуждаем план"
        XCTAssertTrue(OrdinaryWords.contains("утром", in: russian, keyboards: ["en-US"]))
        XCTAssertFalse(OrdinaryWords.contains("кубернетис", in: russian, keyboards: ["en-US", "ru-RU"]))
        // Letters no dictionary at hand knows: nobody asked for a rule.
        XCTAssertTrue(OrdinaryWords.contains("кубернетис", in: "", keyboards: ["en-US"]))
        XCTAssertTrue(OrdinaryWords.contains("anything", in: "", keyboards: []))
    }

    // MARK: - The numbers

    func testATakeIsCountedOnceHoweverOftenItIsWrittenOrContinued() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await rig.engine.say("one two three four")
        await app.start()
        await app.finish()
        let id = try XCTUnwrap(rig.store.takes.last?.id)
        XCTAssertEqual(app.statsSnapshot.totalWords, 4)
        XCTAssertEqual(app.statsSnapshot.totalAudioSeconds, 2, accuracy: 0.1)

        await app.writeAgain(id)
        XCTAssertEqual(app.statsSnapshot.totalWords, 4)
        XCTAssertEqual(app.statsSnapshot.totalTakes, 1)

        await rig.engine.say("five six")
        await app.continueRecording(id)
        await app.finish()
        XCTAssertEqual(app.statsSnapshot.totalWords, 6, "only the words that were added")
        XCTAssertEqual(app.statsSnapshot.totalAudioSeconds, 4, accuracy: 0.2)
    }
}

/// An engine that keeps the sound it was given.
private actor KeepingEngine: BatchASREngineAdapting {
    private(set) var pieces: [[Float]] = []

    func loadModels(from directory: URL) async throws {}
    func unload() async {}

    func transcribe(samples: [Float]) async throws -> ASRResult {
        pieces.append(samples)
        return ASRResult(text: "a piece", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
    }

    func transcribe(
        batch: [[Float]], timestamps: Bool, shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        batch.map { samples in
            pieces.append(samples)
            return .success(ASRResult(
                text: "a piece",
                words: [ASRResult.Word(text: "a", start: 0.1, end: 0.2), ASRResult.Word(text: "piece", start: 0.3, end: 0.8)],
                audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01
            ))
        }
    }
}

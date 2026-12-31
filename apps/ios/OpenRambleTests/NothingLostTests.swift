import AVFoundation
import DictationCore
import LocalASR
import OpenRambleKit
import os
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
        return take
    }

    func testADraftGoesWhenItsTakeIsWritten() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let take = try cutOff(rig, words: "half a secret")
        XCTAssertEqual(rig.dictation.crashRecoveryStore.loadAll().map(\.id), [take.id])
        await rig.dictation.modelBecameReady(at: rig.root)
        XCTAssertEqual(rig.store.take(take.id)?.state, .written)
        XCTAssert(rig.dictation.crashRecoveryStore.loadAll().isEmpty)
    }

    func testADraftGoesWhenItsTakeIsDeleted() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let take = try cutOff(rig, words: "half a secret")
        let other = try cutOff(rig, words: "another one")
        rig.dictation.delete(take.id)
        XCTAssertEqual(rig.dictation.crashRecoveryStore.loadAll().map(\.id), [other.id])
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
        // Settings asks before a choice that deletes something.
        XCTAssertTrue(rig.dictation.deletesDictations(keeping: .thirtyDays))
        XCTAssertFalse(rig.dictation.deletesDictations(keeping: .forever))
        rig.dictation.keepDictations = .thirtyDays
        XCTAssertFalse(rig.dictation.deletesDictations(keeping: .sevenDays), "the other one is not a day old")
        XCTAssertNil(rig.store.take(old.id))
        XCTAssertEqual(rig.dictation.crashRecoveryStore.loadAll().map(\.id), [fresh.id])

        rig.dictation.keepDictations = .never
        XCTAssert(rig.dictation.crashRecoveryStore.loadAll().isEmpty, "nothing is kept, drafts included")
    }

    // MARK: - Keep dictations

    /// A dictation of two days ago, being continued when the app was closed.
    private func oldTakeWithAnAddition(in rig: Rig) throws -> Take {
        var old = Take(
            recordedAt: .now.addingTimeInterval(-2 * 86_400), duration: 2, text: "Two days ago", state: .written,
            audioFileName: "old.wav"
        )
        old.pendingContinuation = Take.PendingContinuation(
            audioFileName: "part.wav", baseText: old.text, baseDuration: 2, voiceLockDeviceKey: nil
        )
        for name in ["old.wav", "part.wav"] { try writeTone(to: rig.store.audioFolder.appending(path: name), seconds: 2) }
        rig.store.insert(old)
        return old
    }

    func testAnAdditionNotWrittenYetOutlivesKeepDictations() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let old = try oldTakeWithAnAddition(in: rig)
        rig.dictation.keepDictations = .twentyFourHours
        XCTAssertNotNil(rig.store.take(old.id))
        XCTAssertNotNil(rig.store.pendingAudioURL(for: old))

        await rig.engine.say("and one more thing")
        await rig.dictation.modelBecameReady(at: rig.root)
        XCTAssertEqual(rig.store.take(old.id)?.text.contains("one more thing"), true)
    }

    func testWhatWasAddedTodayDoesNotGoWithTheAgeOfItsDictation() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        let take = Take(
            recordedAt: .now.addingTimeInterval(-86_000), duration: 2, text: "The plan", state: .written,
            audioFileName: "plan.wav"
        )
        try writeTone(to: rig.store.audioFolder.appending(path: "plan.wav"), seconds: 2)
        rig.store.insert(take)
        app.keepDictations = .twentyFourHours
        await rig.engine.say("and a change to it")
        await app.continueRecording(take.id)
        await app.finish()

        app.applyRetention(now: .now.addingTimeInterval(3_600))
        XCTAssertEqual(rig.store.take(take.id)?.text.contains("change to it"), true)
        app.applyRetention(now: .now.addingTimeInterval(90_000))
        XCTAssertNil(rig.store.take(take.id), "and then its day is over")
    }

    func testUnderNeverARecordingThatCouldNotBeWrittenIsThereAfterARestart() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.keepDictations = .never
        await rig.engine.fail(.inferenceFailed("boom"))
        await rig.dictation.start()
        await rig.dictation.finish()
        let failed = try XCTUnwrap(rig.store.takes.last)

        let store = TakeStore(root: rig.root)
        let next = Dictation(
            store: store, writer: Writer(transcriber: LocalTranscriber(engine: FakeEngine())), recorder: FakeRecorder(),
            liveActivity: nil, defaults: rig.defaults, keyboardContainer: rig.group,
            spotlight: rig.spotlight.shelf, oldVault: rig.oldVault, autoCopy: { _ in }
        )
        XCTAssertNotNil(store.audioURL(for: failed))
        await next.modelBecameReady(at: rig.root)
        await next.write(failed.id)
        XCTAssertEqual(next.stageResult?.hasWords, true)
        XCTAssertTrue(store.takes.isEmpty, "written, it is not kept")
    }

    // MARK: - Export

    func testAllDictationsLeaveAsOneFileInTheOrderTheyWereSaid() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        XCTAssertNil(rig.dictation.dictationsAsMarkdown(), "nothing said, nothing to export")

        let morning = Date(timeIntervalSince1970: 1_800_000_000)
        var shaped = Take(recordedAt: morning.addingTimeInterval(3_600), duration: 2, text: "Milk and bread.", state: .written)
        shaped.shapedText = "- Milk\n- Bread"
        rig.store.insert(shaped)
        rig.store.insert(Take(recordedAt: morning, duration: 2, text: "Call Elena.", state: .written))
        rig.store.insert(Take(recordedAt: morning, duration: 2, text: "", state: .silent))

        let file = try XCTUnwrap(rig.dictation.dictationsAsMarkdown())
        let text = String(decoding: try LocalFile.read(file), as: UTF8.self)
        let first = try XCTUnwrap(text.range(of: "Call Elena."))
        let second = try XCTUnwrap(text.range(of: "- Milk\n- Bread"))
        XCTAssertLessThan(first.lowerBound, second.lowerBound)
        XCTAssert(text.contains("> Milk and bread."), "what was really said goes too")
        XCTAssertEqual(text.components(separatedBy: "## ").count - 1, 2, "one with no words is left out")

        // The next file replaces it: it may hold words that are deleted by then.
        rig.store.delete(shaped.id)
        let next = try XCTUnwrap(rig.dictation.dictationsAsMarkdown())
        XCTAssertFalse(String(decoding: try LocalFile.read(next), as: UTF8.self).contains("Milk"))
        let folder = next.deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [next.lastPathComponent])
    }

    /// An earlier version put copies inside the app, where nobody can open them.
    func testDeleteAllDeletesTheCopiesAnEarlierVersionLeft() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let note = rig.oldVault.appending(path: "2025/a.md")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old a".utf8).write(to: note)
        await rig.dictation.start()
        await rig.dictation.finish()
        XCTAssert(FileManager.default.fileExists(atPath: note.path), "they stay until then")
        rig.dictation.deleteAllTakes()
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.oldVault.path))
    }

    /// Sound and word times that no list names, and a recording held behind
    /// Undo, are the person's words too.
    func testDeleteAllLeavesNothingAndUndoBringsNothingBack() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation, store = rig.store
        await app.start()
        await app.finish()
        for folder in [store.audioFolder, store.timesFolder] {
            try Data([1]).write(to: folder.appending(path: UUID().uuidString))
        }
        await app.start()
        app.discard()
        app.deleteAllTakes()
        XCTAssertNil(app.notice, "there is nothing to undo")
        app.undoDiscard()

        XCTAssertTrue(store.takes.isEmpty)
        for folder in [store.audioFolder, store.timesFolder] {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)
        XCTAssertFalse(app.hasSomethingToDelete)
    }

    /// "Delete all" can be pressed while anything the person said is here,
    /// also when History shows nothing.
    func testDeleteAllIsOfferedForWhatHistoryDoesNotShow() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        XCTAssertFalse(app.hasSomethingToDelete)
        let hidden: [() throws -> Void] = [
            { try Data("words".utf8).write(to: rig.root.appending(path: "takes-unreadable-1.json")) },
            { try Data([1]).write(to: rig.store.audioFolder.appending(path: "nobody.wav")) },
            {
                try app.crashRecoveryStore.saveCheckpoint(CrashRecoveryDraft(
                    startedAt: .now, lastCheckpointAt: .now, activeSpeechDuration: 2, partialTranscript: "half a thought"
                ))
            },
        ]
        for leave in hidden {
            try leave()
            XCTAssertTrue(app.hasSomethingToDelete)
            app.deleteAllTakes()
            XCTAssertFalse(app.hasSomethingToDelete)
        }
    }

    /// Delete all while words are being written still delivers them once
    /// without keeping a row, audio, memory copy, "last take" or recovery data.
    func testDeleteAllWhileWritingStillCopiesAndKeepsNothing() async throws {
        var copied: [String] = []
        let rig = await Rig(autoCopy: { copied.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await rig.engine.say("earlier secret")
        await app.start()
        await app.finish()
        copied.removeAll()

        let ghosts = {
            try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                .filter { $0.hasPrefix("ghost-") }
        }
        let ghostsBefore = try ghosts()

        await rig.engine.say("words still being written")
        await rig.engine.hold()
        await app.start()
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 400 where !(await rig.engine.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
        let held = await rig.engine.isHeld
        XCTAssertTrue(held, "the engine must be held before Delete all")
        app.deleteAllTakes()
        await rig.engine.letGo()
        await finishing.value

        let expected = TextPipeline(mode: .prose).run("words still being written").output.text
        XCTAssertEqual(copied, [expected])
        XCTAssertEqual(app.notice, .copied)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.timesFolder.path), [])
        XCTAssertTrue(try Set(ghosts()).isSubset(of: ghostsBefore))
        XCTAssertNil(app.stageResult)
        XCTAssertNil(app.lastWritten)
        XCTAssertNil(app.lastDictationSummary)
        XCTAssertTrue(app.drafts.isEmpty)
        XCTAssertTrue(app.progress.isEmpty)
        XCTAssertTrue(app.crashRecoveryStore.loadAll().isEmpty)
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)
        XCTAssertFalse(app.hasSomethingToDelete)
    }

    func testDeleteAllWhileWritingForKeyboardStillDeliversToKeyboardAndKeepsNothing() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        app.copiesEachTake = false
        let field = UUID()
        await rig.engine.say("words for the field")
        await rig.engine.hold()
        await app.startForKeyboard(field: field)
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 400 where !(await rig.engine.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
        let held = await rig.engine.isHeld
        XCTAssertTrue(held, "the engine must be held before Delete all")
        app.deleteAllTakes()
        await rig.engine.letGo()
        await finishing.value

        let expected = TextPipeline(mode: .prose).run("words for the field").output.text
        // Check the shared container before claiming anything: a deleted take
        // must never leave a recoverable handoff file on disk.
        XCTAssertFalse(KeyboardBridge.hasPendingInsertion(container: rig.group))
        XCTAssertNil(KeyboardBridge.claimPendingInsertion(container: rig.group))
        // With copying off and no persisted handoff file, words wait in memory only.
        let waiting = try XCTUnwrap(app.stageResult)
        XCTAssertEqual(waiting.text, expected)
        XCTAssertNil(waiting.audioFileName)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertNil(app.lastWritten)
        XCTAssertNil(app.lastDictationSummary)
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)

        app.copy(waiting)
        XCTAssertNil(app.stageResult, "taken once, nothing stays in memory")
        XCTAssertFalse(app.hasSomethingToDelete)
    }

    /// Delete all during an actual file-recognition job (and its fallback retry
    /// from temporary audio) still delivers once and leaves nothing on disk.
    func testDeleteAllDuringFileRecognitionAndFallbackStillCopiesAndKeepsNothing() async throws {
        for forcesFallback in [false, true] {
            var copied: [String] = []
            let rig = await Rig(autoCopy: { copied.append($0) })
            defer { rig.clean() }
            let app = rig.dictation
            app.watchesQuietWhileRecording = false
            rig.recorder.heard = []

            let ghosts = {
                try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                    .filter { $0.hasPrefix("ghost-") }
            }
            let ghostsBefore = try ghosts()

            await rig.engine.say("written from file")
            await rig.engine.hold()
            await app.start()
            let id = try XCTUnwrap(app.recordingID)
            let finishing = Task { await app.finish() }
            for _ in 0 ..< 400 {
                if await rig.engine.isHeld, app.writing.contains(id) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let held = await rig.engine.isHeld
            XCTAssertTrue(held, "file recognition must hold the engine before Delete all")
            XCTAssertTrue(app.writing.contains(id), "file job must be active before Delete all")
            app.deleteAllTakes()
            XCTAssertTrue(rig.store.takes.isEmpty)
            XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])

            if forcesFallback {
                await rig.engine.failOnce(.unsupportedAudioFormat("moved"))
            }
            await rig.engine.letGo()
            await finishing.value

            let expected = TextPipeline(mode: .prose).run("written from file").output.text
            XCTAssertEqual(copied, [expected], "fallback: \(forcesFallback)")
            let runs = await rig.engine.runs
            XCTAssertEqual(runs, forcesFallback ? 2 : 1)
            XCTAssertEqual(app.notice, .copied)
            XCTAssertTrue(rig.store.takes.isEmpty)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.timesFolder.path), [])
            XCTAssertTrue(try Set(ghosts()).isSubset(of: ghostsBefore))
            XCTAssertNil(app.stageResult)
            XCTAssertNil(app.lastWritten)
            XCTAssertNil(app.lastDictationSummary)
            XCTAssertFalse(app.hasSomethingToDelete)
        }
    }

    /// Returning to the foreground while live recognition is still finishing
    /// must not start a duplicate file write or lose words on Delete all.
    func testDeleteAllWhileLiveFinishOverlapsForegroundReturnStillCopiesOnce() async throws {
        var copied: [String] = []
        let rig = await Rig(autoCopy: { copied.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        app.hasReader = false

        await rig.engine.say("live finish overlaps foreground")
        await rig.engine.hold()
        await app.start()
        let id = try XCTUnwrap(app.recordingID)
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 400 where !(await rig.engine.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
        let held = await rig.engine.isHeld
        XCTAssertTrue(held)
        XCTAssertFalse(app.writing.contains(id), "still finishing live recognition")

        app.hasReader = true
        await app.writeUnfinished()
        XCTAssertFalse(app.writing.contains(id), "no duplicate file write while live finish owns the take")

        app.deleteAllTakes()
        await rig.engine.letGo()
        await finishing.value

        let expected = TextPipeline(mode: .prose).run("live finish overlaps foreground").output.text
        XCTAssertEqual(copied, [expected])
        let runs = await rig.engine.runs
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(app.notice, .copied)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertNil(app.stageResult)
        XCTAssertTrue(app.drafts.isEmpty)
        XCTAssertFalse(app.hasSomethingToDelete)
    }

    /// Delete all during a continuation's audio merge delivers only the new
    /// addition once (whether the merge fails or succeeds); single delete stops it.
    func testDeleteAllDuringContinuationMergeDeliversOnlyAdditionAndSingleDeleteStopsIt() async throws {
        let addition = TextPipeline(mode: .prose).run("only the new words").output.text
        for mode in ["mergeFails", "mergeSucceeds", "copyOff", "singleDelete"] {
            var copied: [String] = []
            let rig = await Rig(autoCopy: { copied.append($0) })
            defer { rig.clean() }
            let app = rig.dictation
            app.watchesQuietWhileRecording = false

            await rig.engine.say("original secret")
            await app.start()
            await app.finish()
            let base = try XCTUnwrap(rig.store.takes.last)
            copied.removeAll()
            if mode == "copyOff" { app.copiesEachTake = false }

            let gate = MergeGate()
            app.mergeContinuationAudio = { baseURL, segmentURL, destinationURL in
                if mode == "mergeSucceeds" || mode == "singleDelete" {
                    let merged = try WaveFileMerger.append(baseURL: baseURL, segmentURL: segmentURL, to: destinationURL)
                    await gate.pause()
                    return merged
                }
                await gate.pause()
                return try WaveFileMerger.append(baseURL: baseURL, segmentURL: segmentURL, to: destinationURL)
            }

            await rig.engine.say("only the new words")
            await app.continueRecording(base.id)
            let finishing = Task { await app.finish() }
            for _ in 0 ..< 400 where !(await gate.isWaiting) { try await Task.sleep(for: .milliseconds(5)) }
            let waiting = await gate.isWaiting
            XCTAssertTrue(waiting, "merge gate must be reached for \(mode)")

            if mode == "singleDelete" {
                app.delete(base.id)
            } else {
                app.deleteAllTakes()
            }
            await gate.resume()
            await finishing.value

            XCTAssertTrue(rig.store.takes.isEmpty, mode)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [], mode)
            XCTAssertNil(app.lastWritten, mode)
            XCTAssertNil(app.lastDictationSummary, mode)
            switch mode {
            case "mergeFails", "mergeSucceeds":
                XCTAssertEqual(copied, [addition], mode)
                XCTAssertNil(app.stageResult, mode)
                XCTAssertFalse(app.hasSomethingToDelete, mode)
            case "copyOff":
                XCTAssertEqual(copied, [], mode)
                XCTAssertEqual(app.stageResult?.text, addition, mode)
                XCTAssertNil(app.stageResult?.audioFileName, mode)
            default:
                XCTAssertEqual(copied, [], mode)
                XCTAssertNil(app.stageResult, mode)
                XCTAssertFalse(app.hasSomethingToDelete, mode)
            }
        }
    }

    /// Confirming Keep dictations -> Never in Settings runs the same deletion as
    /// Delete all, removing writing rows from disk while still delivering once.
    func testChoosingNeverDeletesWritingTakeFromDiskWhileDeliveringItsWords() async throws {
        var copied: [String] = []
        let rig = await Rig(autoCopy: { copied.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false

        await rig.engine.say("earlier secret")
        await app.start()
        await app.finish()
        copied.removeAll()

        rig.recorder.heard = []
        await rig.engine.say("words still writing under never")
        await rig.engine.hold()
        await app.start()
        let writingID = try XCTUnwrap(app.recordingID)
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 400 {
            if await rig.engine.isHeld, app.writing.contains(writingID) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let held = await rig.engine.isHeld
        XCTAssertTrue(held)
        XCTAssertTrue(app.writing.contains(writingID))
        XCTAssertTrue(app.deletesDictations(keeping: .never))

        app.chooseKeepDictations(.never)
        XCTAssertEqual(app.keepDictations, .never)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty, "a crash before completion brings nothing back")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertTrue(app.crashRecoveryStore.loadAll().isEmpty)
        XCTAssertNil(app.stageResult)

        await rig.engine.letGo()
        await finishing.value

        let expected = TextPipeline(mode: .prose).run("words still writing under never").output.text
        XCTAssertEqual(copied, [expected])
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertNil(app.lastWritten)
        XCTAssertNil(app.lastDictationSummary)
        XCTAssertFalse(app.hasSomethingToDelete)

        // Switching back and having only a writing row still asks before Never.
        app.chooseKeepDictations(.forever)
        rig.store.insert(Take(duration: 2, state: .writing))
        XCTAssertTrue(app.deletesDictations(keeping: .never))
    }

    /// With automatic copying off, Delete all during Writing clears any partial
    /// draft immediately and holds the final words in memory only until taken once.
    func testDeleteAllWhileWritingWithCopyingOffShowsWaitingWordsOnceAndClearsDrafts() async throws {
        var copied: [String] = []
        let rig = await Rig(autoCopy: { copied.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        app.copiesEachTake = false
        app.hasReader = true

        rig.recorder.heard = [speech(seconds: 3), quiet(seconds: 0.5), speech(seconds: 1)]
        await rig.engine.say("partial draft words")
        await app.start()
        let id = try XCTUnwrap(app.recordingID)
        for _ in 0 ..< 200 where app.live?.text.isEmpty != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        await app.live?.idle()
        XCTAssertEqual(app.live?.text, "Partial draft words")

        await rig.engine.say("final words without autocopy")
        await rig.engine.hold()
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 400 where !(await rig.engine.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
        let held = await rig.engine.isHeld
        XCTAssertTrue(held)
        XCTAssertEqual(app.drafts[id], "Partial draft words")

        app.deleteAllTakes()
        XCTAssertTrue(app.drafts.isEmpty, "partial transcript must clear immediately on Delete all")

        await rig.engine.letGo()
        await finishing.value

        let expected = TextPipeline(mode: .prose).run("final words without autocopy").output.text
        XCTAssertEqual(copied, [])
        let waiting = try XCTUnwrap(app.stageResult)
        XCTAssertEqual(waiting.text, expected)
        XCTAssertNil(waiting.audioFileName)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertTrue(app.drafts.isEmpty)
        XCTAssertTrue(app.progress.isEmpty)
        XCTAssertNil(app.lastWritten)
        XCTAssertNil(app.lastDictationSummary)
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)

        app.copy(waiting)
        XCTAssertNil(app.stageResult)
        XCTAssertFalse(app.hasSomethingToDelete)
    }

    /// An unclaimed legacy keyboard handoff moves to memory-only waiting words on
    /// Delete all, an older run's handoff is discarded, and single delete drops it.
    func testDeleteAllAfterUnclaimedKeyboardHandoffPreservesWordsInMemoryOnly() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        app.copiesEachTake = false
        let field = UUID()

        await rig.engine.say("waiting for keyboard field")
        await app.startForKeyboard(field: field)
        await app.finish()
        XCTAssertTrue(KeyboardBridge.hasPendingInsertion(container: rig.group))

        app.deleteAllTakes()
        XCTAssertFalse(KeyboardBridge.hasPendingInsertion(container: rig.group))
        XCTAssertNil(KeyboardBridge.claimPendingInsertion(container: rig.group))
        let expected = TextPipeline(mode: .prose).run("waiting for keyboard field").output.text
        let waiting = try XCTUnwrap(app.stageResult)
        XCTAssertEqual(waiting.text, expected)
        XCTAssertNil(waiting.audioFileName)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)
        XCTAssertNil(app.lastWritten)
        XCTAssertNil(app.lastDictationSummary)

        app.copy(waiting)
        XCTAssertNil(app.stageResult)
        XCTAssertFalse(app.hasSomethingToDelete)

        // A handoff file left by an earlier run is removed without staging.
        KeyboardBridge.writePendingInsertion("from earlier run", container: rig.group)
        XCTAssertTrue(app.hasSomethingToDelete)
        app.deleteAllTakes()
        XCTAssertFalse(KeyboardBridge.hasPendingInsertion(container: rig.group))
        XCTAssertNil(app.stageResult)
        XCTAssertFalse(app.hasSomethingToDelete)

        // Deleting a single waiting keyboard take removes its pending handoff too.
        await app.startForKeyboard(field: field)
        let singleID = try XCTUnwrap(app.recordingID)
        await app.finish()
        XCTAssertTrue(KeyboardBridge.hasPendingInsertion(container: rig.group))
        app.delete(singleID)
        XCTAssertFalse(KeyboardBridge.hasPendingInsertion(container: rig.group))
        XCTAssertNil(app.stageResult)
    }

    /// On a full iPhone where copying audio fails, Delete all moves a queued
    /// take's recording into temp so file recognition still delivers once.
    func testDeleteAllOnAFullDiskMovesQueuedAudioAndStillDelivers() async throws {
        var copied: [String] = []
        let rig = await Rig(autoCopy: { copied.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false

        let blockerFile = rig.root.appending(path: "blocker.wav")
        try writeTone(to: blockerFile, seconds: 1)
        await rig.engine.hold()
        let blocker = Task { await app.open(file: blockerFile) }
        for _ in 0 ..< 400 where !(await rig.engine.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
        let blockerHeld = await rig.engine.isHeld
        XCTAssertTrue(blockerHeld)

        rig.recorder.heard = []
        await rig.engine.say("queued words on full disk")
        await app.start()
        let queuedID = try XCTUnwrap(app.recordingID)
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 200 where app.phase != .idle || app.live != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(app.phase, .idle)
        XCTAssertFalse(app.writing.contains(queuedID), "queued behind the active file import")

        let ghosts = {
            try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                .filter { $0.hasPrefix("ghost-") }
        }
        let ghostsBefore = try ghosts()

        // Cap new writes to 4 KB: enough for empty takes.json, too small to copy a 64 KB WAV.
        signal(SIGXFSZ, SIG_IGN)
        var before = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_FSIZE, &before), 0)
        do {
            var small = before
            small.rlim_cur = 4_096
            XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &small), 0)
            defer { setrlimit(RLIMIT_FSIZE, &before) }
            app.deleteAllTakes()
        }
        XCTAssertNil(rig.store.saveFailure)

        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])

        await rig.engine.letGo()
        _ = await blocker.value
        await finishing.value

        let expected = TextPipeline(mode: .prose).run("queued words on full disk").output.text
        XCTAssertEqual(copied, [expected])
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertTrue(try Set(ghosts()).isSubset(of: ghostsBefore))
        XCTAssertFalse(app.hasSomethingToDelete)
    }

    /// When neither moving nor copying to temp succeeds, Delete all keeps the
    /// queued recording readable until delivery ends, then deletes it.
    func testDeleteAllKeepsUsableAudioWhenTemporaryFolderIsUnwritable() async throws {
        let lockedTemp = URL.temporaryDirectory.appending(path: "locked-temp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lockedTemp, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedTemp.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedTemp.path)
            try? FileManager.default.removeItem(at: lockedTemp)
        }

        var copied: [String] = []
        let rig = await Rig(workingTempDirectory: lockedTemp, autoCopy: { copied.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false

        let blockerFile = rig.root.appending(path: "blocker.wav")
        try writeTone(to: blockerFile, seconds: 1)
        await rig.engine.hold()
        let blocker = Task { await app.open(file: blockerFile) }
        for _ in 0 ..< 400 where !(await rig.engine.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
        let blockerHeld = await rig.engine.isHeld
        XCTAssertTrue(blockerHeld)

        rig.recorder.heard = []
        await rig.engine.say("queued words without temp")
        await app.start()
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 200 where app.phase != .idle || app.live != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(20))

        app.deleteAllTakes()
        await rig.engine.letGo()
        _ = await blocker.value
        await finishing.value

        let expected = TextPipeline(mode: .prose).run("queued words without temp").output.text
        XCTAssertEqual(copied, [expected])
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)
        XCTAssertFalse(app.hasSomethingToDelete)
    }

    /// Delete all removes cancelled share files and staged Markdown exports
    /// inside Ramble while leaving external user-saved files untouched.
    func testDeleteAllRemovesStagedSharesAndMarkdownExportsAndLeavesExternalFilesAlone() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false

        await rig.engine.say("secret share words")
        await app.start()
        await app.finish()
        let take = try XCTUnwrap(rig.store.takes.last)
        let audio = try XCTUnwrap(rig.store.audioURL(for: take))

        let staged = try TakeShare.stageTextAndAudioFiles(
            text: take.text, audioURL: audio, recordedAt: take.recordedAt, in: rig.shareExports
        )
        let markdown = try XCTUnwrap(app.dictationsAsMarkdown())
        let external = rig.root.appending(path: "UserSaved.txt")
        try Data("user copy".utf8).write(to: external)

        app.delete(take.id)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertTrue(app.hasSomethingToDelete, "staged exports still exist")

        app.deleteAllTakes()
        for url in staged {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertFalse(TakeShare.hasExports(in: rig.shareExports))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markdown.path))
        XCTAssertFalse(MarkdownShareFile.hasExports(in: rig.markdownExports))
        XCTAssertFalse(app.hasSomethingToDelete)
        XCTAssertTrue(FileManager.default.fileExists(atPath: external.path), "external exports stay")
    }

    /// Delete all reports a failure when a folder it must sweep cannot be read.
    func testDeleteAllReportsFailureWhenStagedFolderCannotBeRead() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        _ = try TakeShare.stageTextFile(text: "staged secret", recordedAt: .now, in: rig.shareExports)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: rig.shareExports.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.shareExports.path)
        }

        XCTAssertTrue(app.hasSomethingToDelete)
        app.deleteAllTakes()
        XCTAssertEqual(app.notice, .message(L10n.tr("Couldn’t delete your dictations.")))
        XCTAssertTrue(app.hasSomethingToDelete)
    }

    /// Deleting one dictation that is still being written stops its delivery too.
    func testDeletingOneWritingTakeStopsItsDelivery() async throws {
        var copied: [String] = []
        let rig = await Rig(autoCopy: { copied.append($0) })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        rig.recorder.heard = []

        await rig.engine.say("deleted alone while writing")
        await rig.engine.hold()
        await app.start()
        let id = try XCTUnwrap(app.recordingID)
        let finishing = Task { await app.finish() }
        for _ in 0 ..< 400 {
            if await rig.engine.isHeld, app.writing.contains(id) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let held = await rig.engine.isHeld
        XCTAssertTrue(held)
        XCTAssertTrue(app.writing.contains(id))

        app.delete(id)
        await rig.engine.letGo()
        await finishing.value

        XCTAssertEqual(copied, [])
        XCTAssertNil(app.stageResult)
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
    }

    /// An open microphone recording survives Delete all, and crash-recovery
    /// drafts are removed before the empty index is written so a crash between
    /// them cannot bring deleted words back.
    func testDeleteAllKeepsOpenRecordingAndRemovesCrashDraftsBeforeIndex() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await rig.engine.say("old words")
        await app.start()
        await app.finish()

        try app.crashRecoveryStore.saveCheckpoint(CrashRecoveryDraft(
            startedAt: .now, lastCheckpointAt: .now, activeSpeechDuration: 2, partialTranscript: "old draft"
        ))
        var draftsRemainingWhenIndexCleared = -1
        let previousOnChange = rig.store.onChange
        rig.store.onChange = {
            draftsRemainingWhenIndexCleared = app.crashRecoveryStore.loadAll().count
            previousOnChange?()
        }

        await app.start()
        let openID = try XCTUnwrap(app.recordingID)
        draftsRemainingWhenIndexCleared = -1
        app.deleteAllTakes()
        XCTAssertEqual(draftsRemainingWhenIndexCleared, 1, "only the open recording's draft stays")
        XCTAssertEqual(app.crashRecoveryStore.loadAll().map(\.id), [openID])
        XCTAssertEqual(rig.store.takes.map(\.id), [openID])

        await rig.engine.say("spoken after deletion")
        await app.finish()
        XCTAssertEqual(rig.store.takes.map(\.id), [openID])
        XCTAssertEqual(rig.store.take(openID)?.state, .written)
        XCTAssertEqual(TakeStore(root: rig.root).takes.map(\.id), [openID])

        // With no open recording, crash drafts are already empty when takes.json empties.
        try app.crashRecoveryStore.saveCheckpoint(CrashRecoveryDraft(
            startedAt: .now, lastCheckpointAt: .now, activeSpeechDuration: 2, partialTranscript: "secret draft"
        ))
        draftsRemainingWhenIndexCleared = -1
        app.deleteAllTakes()
        XCTAssertEqual(draftsRemainingWhenIndexCleared, 0)
        XCTAssertTrue(TakeStore(root: rig.root).takes.isEmpty)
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

    // MARK: - Words kept nowhere

    func testOnlyWordsKeptNowhereElseAreOnTheStage() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        await app.start()
        await app.finish()
        XCTAssertNil(app.stageResult, "these are in History")

        app.keepDictations = .never
        await rig.engine.say("only for me")
        await app.start()
        await app.finish()
        XCTAssertEqual(app.stageResult?.hasWords, true)
        XCTAssert(rig.store.takes.isEmpty)

        await app.start()
        XCTAssertNil(app.stageResult, "the next take clears it")
        app.discard()
    }

    func testSoundLeftByAClosedAppIsRemovedAtLaunch() throws {
        let folder = URL.temporaryDirectory.appending(path: "launch-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID().uuidString
        for name in ["ghost-\(id).wav", "ramble-discard-\(id).wav", "openramble-teach-\(id).wav", "watch-\(id).aac", "something else.wav"] {
            try Data([1, 2, 3]).write(to: folder.appending(path: name))
        }
        Dictation.removeLeftSound(in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["something else.wav"])
    }

    // MARK: - A full iPhone

    /// The file takes two seconds and a half, and no more.
    func testASinkWhoseFileIsFullSaysSoOnceAndKeepsWhatItHas() throws {
        let file = URL.temporaryDirectory.appending(path: "full-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let (_, continuation) = AsyncStream<[Float]>.makeStream()
        let sink = try AudioSink(url: file, continuation: continuation)
        XCTAssertFalse(sink.isFull)
        let told = OSAllocatedUnfairLock(initialState: 0)
        sink.onFull = { _ in told.withLock { $0 += 1 } }

        signal(SIGXFSZ, SIG_IGN)
        var before = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_FSIZE, &before), 0)
        var small = before
        small.rlim_cur = 44 + 80_000
        XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &small), 0)
        for _ in 0..<5 { try sink.receive(speech(seconds: 1), rate: 16_000) }
        let frames = sink.close()
        setrlimit(RLIMIT_FSIZE, &before)

        XCTAssertTrue(sink.isFull)
        XCTAssertEqual(told.withLock { $0 }, 1)
        XCTAssertEqual(Double(frames) / 16_000, 2, accuracy: 0.6)
        XCTAssertEqual(try AudioFileReader().samples(from: file).count, frames, "what it holds can be read")
    }

    func testATakeThatFillsTheIPhoneIsWrittenAndThePersonIsToldWhyItEnded() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.dictation.start()
        let full = CocoaError(.fileWriteOutOfSpace)
        rig.recorder.writeFailure = full
        rig.recorder.onInterruption?()
        let reason = Dictation.Notice.message(Dictation.describe(full))
        for _ in 0..<300 where rig.dictation.notice != reason { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(rig.dictation.notice, reason)
        XCTAssertEqual(rig.store.takes.last?.state, .written)
    }

    // MARK: - A whisper

    func testSilenceIsNotAWhisper() throws {
        let file = URL.temporaryDirectory.appending(path: "whisper-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let (_, continuation) = AsyncStream<[Float]>.makeStream()
        let sink = try AudioSink(url: file, continuation: continuation)
        defer { _ = sink.close() }
        var voice = Dictation.quietVoice()
        func hears(_ peak: Float) throws -> Bool {
            try sink.receive((0..<16_000).map { peak * sin(Float($0) * 0.08) }, rate: 16_000)
            return Dictation.hears(sink.decibels, by: &voice)
        }
        XCTAssertFalse(try hears(0))
        XCTAssertFalse(try hears(0.0005), "the hiss of a microphone")
        XCTAssertTrue(try hears(0.003), "a whisper")
        XCTAssertTrue(try hears(0.1))
        XCTAssertFalse(try hears(0.003), "a sound far under an ordinary voice")
        sink.isPaused = true
        XCTAssertFalse(Dictation.hears(sink.decibels, by: &voice))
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

    /// A dictation deleted while its words are being written once stayed on the
    /// Lock Screen as "Writing" until the app was closed.
    func testADeletedDictationLeavesTheLockScreen() async throws {
        for deletesAll in [false, true] {
            let card = LiveActivityController()
            let rig = await Rig(liveActivity: card, autoCopy: { _ in })
            defer { rig.clean() }
            let app = rig.dictation
            app.watchesQuietWhileRecording = false
            await app.start()
            let id = try XCTUnwrap(app.recordingID)
            await rig.engine.hold()
            let finishing = Task { await app.finish() }
            for _ in 0 ..< 400 where !(await rig.engine.isHeld) { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(card.state?.stage, .writing)
            if deletesAll { app.deleteAllTakes() } else { app.delete(id) }
            XCTAssertNil(card.state, "delete all: \(deletesAll)")
            await rig.engine.letGo()
            await finishing.value
            XCTAssertNil(card.state, "delete all: \(deletesAll)")
            XCTAssertNil(rig.store.take(id))
        }
    }

    /// The Lock Screen, the island, the tile and the control all read the
    /// card, so it must go on telling of the recording and of nothing else.
    func testWordsOfAnotherTakeLeaveTheRunningTakesCardAlone() async throws {
        let card = LiveActivityController()
        let rig = await Rig(liveActivity: card, autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        // A take from the watch, or an earlier one that is still being written.
        await app.start()
        await app.finish()
        let earlier = try XCTUnwrap(rig.store.takes.last?.id)

        await app.start()
        XCTAssertEqual(card.state?.stage, .listening)
        await app.write(earlier)
        XCTAssertEqual(rig.store.take(earlier)?.state, .written)
        XCTAssertEqual(card.state?.stage, .listening, "the words of the earlier take ended the card of this one")

        await rig.engine.fail(.inferenceFailed("no"))
        await app.write(earlier)
        XCTAssertEqual(card.state?.stage, .listening)
        await rig.engine.fail(nil)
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

/// Suspends a continuation audio merge at a test-controlled gate.
private actor MergeGate {
    private var entered = false
    private var continuation: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { entered && continuation != nil }

    func pause() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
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

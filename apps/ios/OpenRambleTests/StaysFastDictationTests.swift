import ActivityKit
import AVFoundation
import CryptoKit
import DictationCore
import LocalASR
import Observation
import OpenRambleKit
import XCTest
@testable import OpenRamble

/// What must never hold the page again while a dictation is made, brought in,
/// kept or deleted. Counts, not milliseconds, wherever a count says it; and
/// each time the outcome is compared with the plain way of doing it.
@MainActor
final class StaysFastDictationTests: XCTestCase {

    // MARK: - Opening the model

    /// An hour-long file whose writing was interrupted takes minutes. The page
    /// must not say "One download to go" until it is written.
    func testTheModelIsReadyWhileAnInterruptedFileIsStillBeingWritten() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let id = try unfinished(in: rig.store)
        let model = try await TinyModel(in: rig.root.appending(path: "models", directoryHint: .isDirectory))
        await rig.engine.hold()

        model.setup.start { phase in try await AppModel.follow(phase, dictation: rig.dictation) }
        try await until { await rig.engine.isHeld }
        try await until { model.setup.isReady }

        XCTAssertTrue(model.setup.isReady, "a model that is open is ready, whatever it is busy with")
        XCTAssertTrue(rig.dictation.isModelOpen)
        XCTAssertEqual(rig.store.take(id)?.state, .writing)

        await rig.engine.letGo()
        try await until { rig.store.take(id)?.state == .written }
        XCTAssertEqual(rig.store.take(id)?.state, .written)
        let runs = await rig.engine.runs
        XCTAssertEqual(runs, 1, "written once")
    }

    /// The system can take a while to say which downloads it still has. A
    /// model that is here does not wait for the answer.
    func testAnInstalledModelDoesNotWaitForTheListOfDownloads() async throws {
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }
        let (answers, answer) = AsyncStream<Void>.makeStream()
        defer { answer.finish() }
        let model = try await TinyModel(in: rig.root.appending(path: "models", directoryHint: .isDirectory)) {
            for await _ in answers {}
            return false
        }
        model.setup.start { _ in }
        try await until(.seconds(2)) { model.setup.isReady }
        XCTAssertEqual(model.setup.phase, .ready(model.layout.engineDirectory))
    }

    /// The download of a newer model goes on by itself all the same, while
    /// the older one writes.
    func testADownloadGoesOnBesideAnInstalledOlderModel() async throws {
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }
        let root = rig.root.appending(path: "models", directoryHint: .isDirectory)
        let older = try await TinyModel(in: root)
        let newer = TinyModel.manifest(named: "newer", bytes: Data("GGUF newer".utf8))
        let layout = try ModelInstallLayout(manifest: newer, root: root)
        let downloader = RecordingDownloader()
        let setup = ModelSetup(
            store: ModelStore(manifest: newer, layout: layout, downloader: downloader, retryDelay: .zero),
            manifest: newer, byteCount: newer.totalByteCount, engineDirectory: layout.engineDirectory,
            fallbacks: [.init(
                manifest: older.manifest, store: older.store, engineDirectory: older.layout.engineDirectory,
                installedDirectory: older.layout.installedDirectory
            )],
            pendingDownload: { true }
        )
        setup.start { _ in }
        try await until { !downloader.requested.isEmpty && setup.isReady }
        XCTAssertFalse(downloader.requested.isEmpty)
        XCTAssertEqual(setup.phase, .ready(older.layout.engineDirectory))
    }

    /// A card that goes up while the system is asked which ones are there is
    /// not one an earlier run left behind.
    func testACardThatGoesUpWhileOldOnesAreTakenDownStays() async throws {
        try XCTSkipUnless(ActivityAuthorizationInfo().areActivitiesEnabled, "Live Activities are off on this Simulator")
        for _ in 0..<5 {
            let ending = Task { await LiveActivityController.endLeftBehind() }
            await Task.yield()
            let card = LiveActivityController()
            card.listening(since: .now)
            let id = try XCTUnwrap(card.activityID)
            await ending.value
            await LiveActivityController.endLeftBehind()
            let running = Activity<DictationActivityAttributes>.activities.filter { $0.activityState == .active }.map(\.id)
            XCTAssertTrue(running.contains(id))
            card.cancel()
        }
    }

    /// Bytes arrive hundreds of times a second. The page is told a few times,
    /// and always how much has arrived when nothing more comes.
    func testDownloadProgressReachesThePageAFewTimesASecond() async throws {
        let rig = await Rig(modelReady: false)
        defer { rig.clean() }
        let bytes = Data(repeating: 7, count: 1_000)
        let manifest = TinyModel.manifest(named: "arriving", bytes: bytes)
        let layout = try ModelInstallLayout(manifest: manifest, root: rig.root.appending(path: "models", directoryHint: .isDirectory))
        let (rest, arrive) = AsyncStream<Void>.makeStream()
        let setup = ModelSetup(
            store: ModelStore(
                manifest: manifest, layout: layout, downloader: Trickle(bytes: bytes, rest: rest), retryDelay: .zero
            ),
            manifest: manifest, byteCount: manifest.totalByteCount, engineDirectory: layout.engineDirectory
        )
        var told: [ModelSetup.Phase] = []
        setup.start { told.append($0) }
        try await until { setup.phase == .absent }
        let began = ContinuousClock.now
        setup.download()

        let last = ModelSetup.Phase.downloading(received: 900, total: 1_000)
        try await until { setup.phase == last }
        XCTAssertEqual(setup.phase, last, "the network stopped here, and the page says so")
        let seconds = Double(began.duration(to: .now).components.seconds) + 1
        let progress = told.filter { if case .downloading = $0 { true } else { false } }
        XCTAssertLessThan(Double(progress.count), 5 * seconds + 5, "of 900 calls")

        arrive.finish()
        try await until { setup.isReady }
        XCTAssertEqual(told.last, .ready(layout.engineDirectory), "and what comes after is not held up")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(setup.phase, .ready(layout.engineDirectory))
    }

    // MARK: - Dictations from the keyboard

    /// A week of dictating into other apps arrives in one save. Until it is
    /// saved every sound also stays where the keyboard left it.
    func testDictationsFromTheKeyboardAreSavedTogether() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let notes = try leave(12, in: folder)
        var saves = 0
        var waitingAtFirstSave = 0
        rig.store.onChange = {
            saves += 1
            if saves == 1 { waitingAtFirstSave = KeyboardTakes.waiting(in: folder).count }
        }

        await rig.dictation.importKeyboardTakes()

        XCTAssertEqual(waitingAtFirstSave, notes.count, "ended right here, the app finds every one again")
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(rig.store.takes, notes.map(filed), "the same dictations as one by one")
        for note in notes {
            XCTAssertEqual(rig.store.times(for: note.id), note.heard)
            XCTAssertNotNil(rig.store.take(note.id).flatMap(rig.store.audioURL))
        }
        XCTAssertEqual(KeyboardTakes.waiting(in: folder, now: .distantFuture), [], "nothing is left behind")
        XCTAssertEqual(TakeStore(root: rig.root).takes, rig.store.takes, "and the same after a restart")
    }

    /// The app can be ended between any two steps: a sound was copied and not
    /// saved, or saved and still with the keyboard. Each arrives once.
    func testAnArrivalThatWasCutOffNeitherLosesNorDoublesADictation() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let notes = try leave(3, in: folder)
        // The first was copied, by half; the second is in the list already.
        try Data("half a sound".utf8).write(to: rig.store.newAudioURL(for: notes[0].id))
        try FileManager.default.copyItem(
            at: KeyboardTakes.audioURL(for: notes[1].id, in: folder), to: rig.store.newAudioURL(for: notes[1].id)
        )
        rig.store.insert(filed(notes[1]))

        await rig.dictation.importKeyboardTakes()
        await rig.dictation.importKeyboardTakes()

        XCTAssertEqual(rig.store.takes, notes.map(filed))
        for take in rig.store.takes {
            let sound = try XCTUnwrap(rig.store.audioURL(for: take))
            XCTAssertNoThrow(try AVAudioFile(forReading: sound), "the whole sound, not the half")
        }
        XCTAssertEqual(KeyboardTakes.waiting(in: folder, now: .distantFuture), [])
    }

    /// Several that cannot be saved all wait, and leave nothing in the app.
    func testDictationsFromTheKeyboardThatCannotBeSavedAllWait() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let notes = try leave(3, in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: rig.root.path)
        await rig.dictation.importKeyboardTakes()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.root.path)

        XCTAssertEqual(rig.store.takes, [])
        XCTAssertEqual(KeyboardTakes.waiting(in: folder).map(\.note), notes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.timesFolder.path), [])

        await rig.dictation.importKeyboardTakes()
        XCTAssertEqual(rig.store.takes, notes.map(filed))
    }

    /// Somebody who dictates only into the keyboard comes back to weeks of
    /// them. The page goes on being drawn while they arrive.
    func testManyDictationsFromTheKeyboardDoNotHoldUpThePage() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let notes = try leave(60, in: folder)
        let turns = Tally()
        let page = Task { while !Task.isCancelled { turns.add(); await Task.yield() } }
        defer { page.cancel() }
        try await until { turns.count > 0 }

        let before = turns.count
        await rig.dictation.importKeyboardTakes()
        XCTAssertGreaterThan(turns.count - before, 3, "the main thread did other things meanwhile")
        XCTAssertEqual(rig.store.takes, notes.map(filed))
    }

    /// "Delete all" while they arrive: none is left in the list without its
    /// sound, and none that has not arrived is lost.
    func testDeletingAllWhileTheyArriveLeavesNothingHalf() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let notes = try leave(60, in: folder)
        let app = rig.dictation
        let sounds = rig.store.audioFolder.path
        let arriving = Task { await app.importKeyboardTakes() }
        try await until { !((try? FileManager.default.contentsOfDirectory(atPath: sounds)) ?? []).isEmpty }
        let here = Set(rig.store.takes.map(\.id))
        app.deleteAllTakes()
        // Asked for again before the first time is over.
        await app.importKeyboardTakes()
        await arriving.value

        XCTAssertTrue(rig.store.takes.allSatisfy { rig.store.audioURL(for: $0) != nil })
        await app.importKeyboardTakes()
        XCTAssertEqual(rig.store.takes, notes.filter { !here.contains($0.id) }.map(filed))
        XCTAssertTrue(rig.store.takes.allSatisfy { rig.store.audioURL(for: $0) != nil })
    }

    /// Under "Never" they are saved and let go of, once each, and the words
    /// that stand nowhere else are shown in the order they were said.
    func testUnderNeverDictationsFromTheKeyboardGoTogether() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.keepDictations = .never
        let folder = try XCTUnwrap(KeyboardTakes.folder(container: rig.group))
        let notes = try leave(6, in: folder)
        KeyboardTakes.markLanded(notes[1].id, in: folder)
        var saves = 0
        rig.store.onChange = { saves += 1 }

        await rig.dictation.importKeyboardTakes()

        XCTAssertEqual(saves, 2, "one to keep them safe, one to let them go")
        XCTAssertEqual(rig.store.takes, [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.timesFolder.path), [])
        XCTAssertEqual(KeyboardTakes.waiting(in: folder, now: .distantFuture), [])
        var shown: [String] = []
        while let result = rig.dictation.stageResult {
            shown.append(result.text)
            rig.dictation.clearStageResult()
        }
        XCTAssertEqual(shown, notes.filter { $0.id != notes[1].id }.map(\.text))
    }

    // MARK: - Deleting and marking many

    /// "Never" with years of dictations is one save, and nothing of them stays:
    /// no sound, no times, no draft, nothing in Spotlight.
    func testChoosingNeverDeletesEverythingWithOneSave() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.spotlightIndexingEnabled = true
        let written = try (0..<20).map { try insertWritten(in: rig.store, number: $0) }
        let waiting = try unfinished(in: rig.store)
        try app.crashRecoveryStore.saveCheckpoint(CrashRecoveryDraft(
            id: written[3], startedAt: .now, lastCheckpointAt: .now, activeSpeechDuration: 1, partialTranscript: "Number 3."
        ))
        await app.spotlightSettled()
        XCTAssertEqual(rig.spotlight.texts.count, written.count)
        let saves = countSaves(of: rig.store)

        app.keepDictations = .never

        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(rig.store.takes.map(\.id), [waiting], "what has no words yet is still to be written")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path), ["\(waiting.uuidString).wav"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.timesFolder.path), [])
        XCTAssertEqual(app.crashRecoveryStore.loadAll(), [])
        await app.spotlightSettled()
        XCTAssertEqual(rig.spotlight.texts, [:])
    }

    /// Under "Never" dictations from the watch go an hour after they were
    /// shown, the next time somebody opens the app: together.
    func testWatchDictationsPastTheirTimeGoWithOneSave() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.keepDictations = .never
        for number in 0..<10 { try insertWritten(in: rig.store, number: number, countsFrom: .now.addingTimeInterval(-7_200)) }
        let fresh = try insertWritten(in: rig.store, number: 10, countsFrom: .now.addingTimeInterval(-60))
        let saves = countSaves(of: rig.store)

        rig.dictation.handleApplicationState(active: true)

        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(rig.store.takes.map(\.id), [fresh])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.store.audioFolder.path).count, 1)
    }

    /// A day of dictations from the watch is marked as shown with one save.
    func testDictationsFromTheWatchAreMarkedAsShownWithOneSave() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        for number in 0..<10 { try insertWritten(in: rig.store, number: number, countsFrom: .distantFuture) }
        let older = try insertWritten(in: rig.store, number: 10)
        let unwritten = try unfinished(in: rig.store)
        var take = try XCTUnwrap(rig.store.take(unwritten))
        take.countsFrom = .distantFuture
        rig.store.update(take)
        let before = rig.store.takes
        let saves = countSaves(of: rig.store)

        rig.dictation.hasReader = true

        XCTAssertEqual(saves.count, 1)
        XCTAssertNil(rig.store.take(older)?.countsFrom)
        XCTAssertEqual(rig.store.take(unwritten)?.countsFrom, .distantFuture, "without words it has not been shown")
        let shown = rig.store.takes.filter { ![older, unwritten].contains($0.id) }
        XCTAssertEqual(shown.count, 10)
        XCTAssertTrue(shown.allSatisfy { abs(($0.countsFrom ?? .distantFuture).timeIntervalSinceNow) < 60 })
        XCTAssertEqual(rig.store.takes.map(\.text), before.map(\.text), "and nothing else about them changed")

        rig.dictation.hasReader = true
        XCTAssertEqual(saves.count, 1, "once is enough")
    }

    // MARK: - What the keyboard is shown

    /// The keyboard's copy is written when something in it changed, not
    /// several times with every dictation and every look at the app.
    func testTheKeyboardsCopyIsWrittenOnlyWhenItChanged() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        try insertWritten(in: rig.store, number: 1)
        rig.dictation.syncKeyboardSnapshot()
        let file = try snapshotFile(of: rig)
        let first = try number(of: file)

        rig.dictation.syncKeyboardSnapshot()
        rig.dictation.syncKeyboardSnapshot()
        XCTAssertEqual(try number(of: file), first, "every write makes a new file")

        let next = try insertWritten(in: rig.store, number: 2)
        rig.dictation.syncKeyboardSnapshot()
        XCTAssertNotEqual(try number(of: file), first)
        XCTAssertEqual(KeyboardBridge.loadSnapshot(container: rig.group).recentTakes.first?.id, next)

        // Another program reads it: one that is gone is written again.
        try FileManager.default.removeItem(at: file)
        rig.dictation.syncKeyboardSnapshot()
        XCTAssertEqual(KeyboardBridge.loadSnapshot(container: rig.group).recentTakes.first?.id, next)
    }

    /// Before the first unlock, or on a full disk, a write fails. The next
    /// one must not take it for done.
    func testACopyForTheKeyboardThatCouldNotBeWrittenIsWrittenNextTime() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.syncKeyboardSnapshot()
        let folder = try snapshotFile(of: rig).deletingLastPathComponent()
        let id = try insertWritten(in: rig.store, number: 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        rig.dictation.syncKeyboardSnapshot()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(KeyboardBridge.loadSnapshot(container: rig.group).recentTakes, [])

        rig.dictation.syncKeyboardSnapshot()
        XCTAssertEqual(KeyboardBridge.loadSnapshot(container: rig.group).recentTakes.map(\.id), [id])
    }

    func testTheKeyboardIsShownTheSameRecentDictationsAsBefore() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        for number in 0..<12 {
            let id = try insertWritten(in: rig.store, number: number)
            var take = try XCTUnwrap(rig.store.take(id))
            if number % 4 == 1 { take.state = .silent; take.text = "" }
            if number % 5 == 3 { take.voiceLockSuppressed = true }
            rig.store.update(take)
            rig.dictation.syncKeyboardSnapshot()
            // The plain way: all of them, then the last six, newest first.
            let expected = rig.store.takes.filter { $0.hasWords && $0.voiceLockSuppressed != true }.suffix(6).reversed()
            let shown = KeyboardBridge.loadSnapshot(container: rig.group).recentTakes
            XCTAssertEqual(shown.map(\.id), expected.map(\.id))
            XCTAssertEqual(shown.map(\.text), expected.map(\.text))
        }
    }

    // MARK: - The person's own words

    /// The dictionary is put together at every change of it, at launch and
    /// when the keyboard appears.
    func testALongDictionaryIsPutTogetherAtOnce() {
        let own = (0..<2_000).map { DictionaryReplacement(spoken: "Слово номер \($0)", written: "Word \($0)") }
        XCTAssertFalse(corrections(with: own).isEmpty)
        _ = Polish(replacements: own)
        let clock = ContinuousClock()
        let plain = clock.measure { _ = corrections(with: own) }
        let now = clock.measure { _ = Polish(replacements: own) }
        XCTAssertLessThan(now * 5, plain, "one look at every word, not every word against every other")
    }

    /// The person's own spelling wins over the built-in one however it is
    /// capitalized, and everything else is written as before.
    func testTheDictionaryIsTheSameAsBefore() throws {
        let builtIn = try XCTUnwrap(StarterDictionary.developer.first { $0.spoken.lowercased() != $0.spoken.uppercased() })
        let cyrillic = try XCTUnwrap(StarterDictionary.developer.first { $0.spoken.contains(where: { "а"..."я" ~= $0 }) })
        let books: [[DictionaryReplacement]] = [
            [],
            [.init(spoken: builtIn.spoken.uppercased(), written: "Mine")],
            [.init(spoken: cyrillic.spoken.uppercased(), written: "Моё"), .init(spoken: "капучино", written: "Cappuccino")],
        ]
        for own in books {
            let polish = Polish(replacements: own)
            for heard in ["we opened \(builtIn.spoken) today", "мы открыли \(cyrillic.spoken) и капучино", "um so nothing here"] {
                let plain = TextPipeline(
                    replacements: corrections(with: own), mode: ToneProfile.prose.promptMode,
                    context: DictationContext(useBuiltInPack: true), toneProfile: .prose
                ).run(heard).output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertEqual(polish(heard), plain)
            }
        }
    }

    /// The plain way to let the person's own spellings win.
    private func corrections(with own: [DictionaryReplacement]) -> [DictionaryReplacement] {
        StarterDictionary.developer.filter { entry in
            !own.contains { $0.spoken.lowercased() == entry.spoken.lowercased() }
        } + own
    }

    // MARK: - Coming back to the app

    /// The scene and the app both say that the person is back. What is past
    /// its time is looked for once.
    func testComingBackLooksOnceForWhatIsPastItsTime() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.keepDictations = .sevenDays
        app.handleApplicationState(active: false)
        app.handleApplicationState(active: true)
        let old = Take(recordedAt: .now.addingTimeInterval(-8 * 86_400), duration: 2, text: "Last week", state: .written)
        rig.store.insert(old)

        app.handleApplicationState(active: true)
        XCTAssertEqual(rig.store.takes.map(\.id), [old.id], "the second word of the same return does nothing")

        app.handleApplicationState(active: false)
        app.handleApplicationState(active: true)
        XCTAssertEqual(rig.store.takes, [], "the next return does")
    }

    /// Coming back in the middle of a dictation looks for nothing, and must
    /// not count as having looked.
    func testComingBackWhileRecordingDoesNotCount() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.keepDictations = .sevenDays
        app.handleApplicationState(active: false)
        await app.start()
        app.handleApplicationState(active: true)
        let old = Take(recordedAt: .now.addingTimeInterval(-8 * 86_400), duration: 2, text: "Last week", state: .written)
        rig.store.insert(old)
        app.discard()
        XCTAssertNotNil(rig.store.take(old.id))
        app.handleApplicationState(active: true)
        XCTAssertNil(rig.store.take(old.id))
    }

    // MARK: - Teaching the voice

    /// The page that teaches the voice is worked out anew when something on it
    /// changed, not with every buffer of sound.
    func testTeachingChangesOnlyWhenThePageDoes() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let recorder = SteppedRecorder()
        let app = Dictation(
            store: rig.store, writer: Writer(transcriber: LocalTranscriber(engine: rig.engine)), recorder: recorder,
            liveActivity: nil, defaults: rig.defaults, keyboardContainer: rig.group,
            spotlight: rig.spotlight.shelf, oldVault: rig.oldVault, autoCopy: { _ in }
        )
        app.startVoiceLockTeaching()
        try await until { recorder.asked == 1 }
        let changes = Tally()
        for step in 1...20 {
            withObservationTracking { _ = app.voiceLockTeachingState } onChange: { changes.add() }
            recorder.level = Float(step) * 2 - 60
            recorder.hear(quiet(seconds: 0.1))
            try await until { recorder.asked == step + 1 }
            XCTAssertEqual(app.teachingLoudness, Float(ReedField.loudness(decibels: Double(recorder.level))), "for the bars")
        }
        XCTAssertEqual(changes.count, 0, "it got louder, and nothing else happened")
        guard case let .listening(enrolled, _, _, prompt, feedback) = app.voiceLockTeachingState else {
            return XCTFail("still listening, not \(app.voiceLockTeachingState)")
        }
        XCTAssertEqual(enrolled, 0)
        XCTAssertEqual(prompt, 0)
        XCTAssertNil(feedback)

        app.stopVoiceLockTeaching()
        XCTAssertEqual(app.voiceLockTeachingState, .idle)
        XCTAssertEqual(app.teachingLoudness, 0)
        recorder.hear([])
    }

    // MARK: - The draft of a dictation that is going on

    /// Every ten seconds the words so far are saved in case the app is closed,
    /// off the main thread. Whatever looks at them or removes them comes after
    /// every save asked for before it: an old draft would bring back a
    /// dictation that was finished or thrown away.
    func testADraftSavedBesideTheMainThreadNeverComesBack() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let file = CrashRecoveryDraftStore(indexURL: app.crashRecoveryStore.indexURL)

        await app.start()
        let id = try XCTUnwrap(app.recordingID)
        for second in 1...200 {
            app.saveCrashRecoveryCheckpoint(at: Date(timeIntervalSince1970: Double(second)), waits: false)
        }
        XCTAssertEqual(app.crashRecoveryStore.loadAll().map(\.id), [id])
        XCTAssertEqual(app.crashRecoveryStore.loadAll().first?.lastCheckpointAt, Date(timeIntervalSince1970: 200), "the newest")

        for _ in 0..<200 { app.saveCrashRecoveryCheckpoint(waits: false) }
        await app.finish()
        XCTAssertEqual(rig.store.take(id)?.state, .written)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(file.loadAll(), [], "finished")

        await app.start()
        for _ in 0..<200 { app.saveCrashRecoveryCheckpoint(waits: false) }
        app.discard()
        XCTAssertEqual(file.loadAll(), [], "thrown away, at once")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(file.loadAll(), [])

        await app.start()
        for _ in 0..<200 { app.saveCrashRecoveryCheckpoint(waits: false) }
        app.keepDictations = .never
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(file.loadAll(), [], "under Never nothing is kept")
        app.discard()
    }

    // MARK: - Export

    /// Years of dictations are put together off the main thread. A second tap
    /// meanwhile does nothing, and the file is the one it always was.
    func testAllDictationsAreExportedOffTheMainThread() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let none = await rig.dictation.exportAllDictations()
        XCTAssertNil(none, "nothing said, nothing to export")
        for number in 0..<30 {
            try insertWritten(in: rig.store, number: number)
            rig.store.insert(Take(duration: 1, state: .silent))
        }
        let plain = try LocalFile.read(try XCTUnwrap(rig.dictation.dictationsAsMarkdown()))

        let app = rig.dictation
        async let first = app.exportAllDictations()
        async let second = app.exportAllDictations()
        let files = await [first, second].compactMap { $0 }
        XCTAssertEqual(files.count, 1, "one tap, one file")
        XCTAssertEqual(try LocalFile.read(try XCTUnwrap(files.first)), plain)

        let again = await rig.dictation.exportAllDictations()
        XCTAssertEqual(try LocalFile.read(try XCTUnwrap(again)), plain)
    }

    // MARK: - Spotlight

    /// A long History goes to Spotlight in a few calls, and one that is
    /// deleted while that goes on is not findable afterwards.
    func testSpotlightIsFilledInAFewCalls() async throws {
        let takes = (0..<120).map { number in
            Take(recordedAt: Date(timeIntervalSince1970: Double(number)), duration: 1, text: "Number \(number).", state: .written)
        }
        let system = SystemIndex()
        let shelf = system.shelf
        shelf.rebuild(takes)
        await shelf.settle()
        XCTAssertLessThanOrEqual(system.calls, 5)
        XCTAssertEqual(system.texts, Dictionary(uniqueKeysWithValues: takes.map { ($0.id, $0.text) }))

        // Two thirds are deleted after the first call, whichever it brought.
        let left = Array(takes.prefix(40))
        system.afterFirstCall = { shelf.follow(left) }
        shelf.rebuild(takes)
        await shelf.settle()
        XCTAssertEqual(system.texts, Dictionary(uniqueKeysWithValues: left.map { ($0.id, $0.text) }))
    }

    /// Spotlight that takes many at once, as the system's does.
    @MainActor private final class SystemIndex {
        var texts: [Take.ID: String] = [:]
        var calls = 0
        var afterFirstCall: (() -> Void)?

        var shelf: SpotlightShelf {
            SpotlightShelf(index: .init(
                put: { id, shown in
                    self.calls += 1
                    self.texts[id] = shown.text
                },
                remove: { ids in for id in ids { self.texts[id] = nil } },
                removeAll: { self.texts = [:] },
                putMany: { shown in
                    self.calls += 1
                    for (id, take) in shown { self.texts[id] = take.text }
                    let after = self.afterFirstCall
                    self.afterFirstCall = nil
                    after?()
                }
            ))
        }
    }

    // MARK: - Helpers

    private final class Saves { var count = 0 }

    /// Counts how often the list is saved, and lets the app hear of it too.
    private func countSaves(of store: TakeStore) -> Saves {
        let saves = Saves()
        let told = store.onChange
        store.onChange = {
            saves.count += 1
            told?()
        }
        return saves
    }

    /// A finished dictation with a sound and times.
    @discardableResult
    private func insertWritten(in store: TakeStore, number: Int, countsFrom: Date? = nil) throws -> Take.ID {
        let id = UUID()
        let audio = store.newAudioURL(for: id)
        try Data("sound".utf8).write(to: audio)
        var take = Take(
            id: id, recordedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(number) * 60), duration: 1,
            text: "Number \(number).", state: .written, audioFileName: audio.lastPathComponent
        )
        take.countsFrom = countsFrom
        store.setTimes([TimedWord(text: "number", start: 0, end: 0.4)], for: id)
        store.insert(take)
        return id
    }

    private func snapshotFile(of rig: Rig) throws -> URL {
        let file = rig.group.appending(path: "KeyboardBridge/snapshot.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        return file
    }

    /// The system's number for a file: another one whenever it was replaced.
    private func number(of file: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        return try XCTUnwrap(attributes[.systemFileNumber] as? Int)
    }

    /// Dictations the keyboard finished while the app was away, oldest first.
    private func leave(_ count: Int, in folder: URL) throws -> [KeyboardTakes.Note] {
        try (0..<count).map { number in
            let note = KeyboardTakes.Note(
                id: UUID(), recordedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(number) * 60), duration: 1,
                text: "Number \(number).",
                heard: [TimedWord(text: "number", start: 0, end: 0.4), TimedWord(text: "\(number)", start: 0.5, end: 0.9)],
                writtenIn: 0.3
            )
            try writeTone(to: KeyboardTakes.audioURL(for: note.id, in: folder), seconds: 1)
            try KeyboardTakes.save(note, in: folder)
            return note
        }
    }

    /// What such a dictation is in the app.
    private func filed(_ note: KeyboardTakes.Note) -> Take {
        var take = Take(
            id: note.id, recordedAt: note.recordedAt, duration: note.duration, text: note.text, state: .written,
            audioFileName: "\(note.id.uuidString).wav"
        )
        take.fromKeyboard = true
        take.writtenIn = note.writtenIn
        return take
    }

    /// Waits for something that happens by itself, and gives up in the end.
    private func until(_ patience: Duration = .seconds(5), _ happened: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + patience
        while await !happened(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A recording whose words never arrived: the app was closed meanwhile.
    @discardableResult
    private func unfinished(in store: TakeStore, recordedAt: Date = .now) throws -> Take.ID {
        let id = UUID()
        let audio = store.newAudioURL(for: id)
        try writeTone(to: audio, seconds: 1)
        store.insert(Take(id: id, recordedAt: recordedAt, duration: 1, audioFileName: audio.lastPathComponent))
        return id
    }
}

/// A few bytes that are installed as the voice model is, checksum and all.
@MainActor
private struct TinyModel {
    let manifest: ModelManifest
    let layout: ModelInstallLayout
    let store: ModelStore
    let setup: ModelSetup

    init(in root: URL, pendingDownload: @escaping @Sendable () async -> Bool = { false }) async throws {
        let bytes = Data("GGUF tiny".utf8)
        manifest = Self.manifest(named: "tiny", bytes: bytes)
        layout = try ModelInstallLayout(manifest: manifest, root: root)
        store = ModelStore(manifest: manifest, layout: layout, downloader: Delivery(bytes: bytes), retryDelay: .zero)
        setup = ModelSetup(
            store: store, manifest: manifest, byteCount: manifest.totalByteCount,
            engineDirectory: layout.engineDirectory, pendingDownload: pendingDownload
        )
        await store.install()
        let state = await store.currentState()
        XCTAssertTrue(state.isReady, "the tiny model should be installed, got \(state)")
    }

    static func manifest(named name: String, bytes: Data) -> ModelManifest {
        ModelManifest(
            modelID: name, repository: "openramble/\(name)", revision: String(repeating: "1", count: 40),
            runtimeVersion: "test", quantization: "Q4", license: "MIT",
            files: [.init(
                path: "\(name).gguf", byteCount: Int64(bytes.count),
                sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            )]
        )
    }
}

/// Hands over the same bytes, whatever is asked for.
private struct Delivery: ModelDownloading {
    let bytes: Data

    func download(
        from url: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        onProgress(Int64(bytes.count))
        let file = URL.temporaryDirectory.appending(path: "delivery-\(UUID().uuidString)")
        try bytes.write(to: file)
        return file
    }
}

/// Counts from wherever it is told.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

/// A microphone that hands over one buffer at a time, as loud as it is told,
/// and counts how often it was asked how loud it is.
@MainActor
private final class SteppedRecorder: VoiceRecording {
    var onInterruption: (() -> Void)?
    let isAllowed = true
    let activeInputDeviceUID: String? = "iPhoneBuiltInMic"
    let isPaused = false
    var preferBuiltInMicOverAirPods = false
    var duckBackgroundAudio = true
    var level: Float = -60
    private(set) var asked = 0
    private var continuation: AsyncStream<[Float]>.Continuation?

    func start(to url: URL) async throws -> AsyncStream<[Float]> {
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        self.continuation = continuation
        return stream
    }

    func hear(_ samples: [Float]) { continuation?.yield(samples) }
    func setPaused(_ paused: Bool) {}
    func stop() -> TimeInterval { continuation?.finish(); return 0 }
    func discard() { continuation?.finish() }
    func decibels() -> Float { asked += 1; return level }
}

/// Bytes that arrive one by one, then a network that stops, then the rest.
private struct Trickle: ModelDownloading {
    let bytes: Data
    let rest: AsyncStream<Void>

    func download(
        from url: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        for received in 1..<900 {
            onProgress(Int64(received))
            if received % 100 == 0 { try await Task.sleep(for: .milliseconds(30)) }
        }
        try await Task.sleep(for: .milliseconds(50))
        onProgress(900)
        for await _ in rest {}
        let file = URL.temporaryDirectory.appending(path: "trickle-\(UUID().uuidString)")
        try bytes.write(to: file)
        return file
    }
}

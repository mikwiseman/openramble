import ActivityKit
import DictationCore
import OpenRambleKit
import XCTest

@testable import LocalASR
@testable import OpenRamble

/// The app was closed while it recorded, by the system or by the person. What
/// was said is written by itself and opened, and nothing on the Lock Screen
/// goes on saying that the app listens.
@MainActor
final class InterruptedDictationTests: XCTestCase {
    /// The app opened again on what an earlier run left behind.
    private func relaunch(_ rig: Rig, copied: @escaping @MainActor (String) -> Void = { _ in }) -> Dictation {
        Dictation(
            store: TakeStore(root: rig.root),
            writer: Writer(transcriber: LocalTranscriber(engine: rig.engine)),
            recorder: FakeRecorder(),
            liveActivity: nil,
            defaults: rig.defaults,
            keyboardContainer: rig.group,
            autoCopy: copied
        )
    }

    /// A run of the app that ends while it records: nothing after `start` runs.
    private func endWhileRecording(_ rig: Rig) async throws -> Take.ID {
        rig.dictation.watchesQuietWhileRecording = false
        await rig.dictation.start()
        return try XCTUnwrap(rig.dictation.recordingID)
    }

    /// A recording on disk that nobody finished, and the note about it.
    private func leave(_ rig: Rig, minutesAgo: Double = 0, words: String = "", take: Bool = true) throws -> Take.ID {
        let id = UUID(), name = "\(id.uuidString).wav", when = Date.now.addingTimeInterval(-minutesAgo * 60)
        try writeTone(to: rig.store.audioFolder.appending(path: name), seconds: 2)
        if take { rig.store.insert(Take(id: id, recordedAt: when, duration: 0, state: .writing, audioFileName: name)) }
        try rig.dictation.crashRecoveryStore.saveCheckpoint(CrashRecoveryDraft(
            id: id, startedAt: when, lastCheckpointAt: when, activeSpeechDuration: 2,
            audioRelativePath: name, partialTranscript: words
        ))
        return id
    }

    // MARK: - The dictation

    func testTheInterruptedDictationIsWrittenAndOpened() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("half of a thought")
        let id = try await endWhileRecording(rig)

        var copied: [String] = []
        let app = relaunch(rig) { copied.append($0) }
        XCTAssertEqual(app.interruptedToOpen, id, "Home opens it")
        XCTAssert(app.wasInterrupted(id), "and its page says why it ends there")

        await app.modelBecameReady(at: rig.root)
        XCTAssertEqual(app.store.take(id)?.state, .written)
        XCTAssertEqual(app.store.take(id)?.hasWords, true)
        XCTAssert(app.crashRecoveryStore.loadAll().isEmpty)
        XCTAssertEqual(copied, [], "words from an earlier hour do not replace what is on the clipboard now")
        XCTAssert(app.wasInterrupted(id), "written is still interrupted")
        app.dismissInterrupted(id)
        XCTAssertFalse(app.wasInterrupted(id))
    }

    /// iOS started the app before the iPhone was first unlocked: neither the
    /// list, nor the voice, nor a setting could be read.
    func testAfterTheFirstUnlockTheAppIsAsThePersonLeftIt() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let written = Take(recordedAt: .now.addingTimeInterval(-60), duration: 2, text: "Yesterday", state: .written)
        rig.store.insert(written)
        let cutOff = try leave(rig, minutesAgo: 1)
        let index = rig.root.appending(path: "takes.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: index.path)
        let app = relaunch(rig)
        XCTAssertFalse(app.voiceLockEnabled)
        XCTAssertTrue(app.store.takes.isEmpty)

        rig.defaults.set(true, forKey: Dictation.voiceLockKey)
        rig.defaults.set(true, forKey: Dictation.coverHistoryKey)
        rig.defaults.set(false, forKey: Dictation.copiesKey)
        rig.defaults.set(Dictation.KeepDictations.never.rawValue, forKey: Dictation.keepDictationsKey)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        app.handleApplicationState(active: true)

        XCTAssertTrue(app.voiceLockEnabled)
        XCTAssertTrue(app.coverHistoryText)
        XCTAssertFalse(app.copiesEachTake)
        XCTAssertEqual(app.keepDictations, .never)
        XCTAssertEqual(
            KeyboardBridge.loadSnapshot(container: rig.group).requiresHostDictation, true, "the keyboard asks the app"
        )
        XCTAssertNil(app.store.take(written.id), "nothing with words is kept")
        XCTAssertNotNil(app.store.take(cutOff), "and what has none waits, as after any other start")
    }

    func testADictationThatEndedWellIsNotInterrupted() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let id = try await endWhileRecording(rig)
        await rig.dictation.finish()
        let app = relaunch(rig)
        XCTAssertNil(app.interruptedToOpen)
        XCTAssertFalse(app.wasInterrupted(id))
    }

    func testAnInterruptedAdditionOpensTheDictationItWasAddedTo() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("the first part")
        let id = try await endWhileRecording(rig)
        await rig.dictation.finish()
        await rig.dictation.continueRecording(id)
        XCTAssertEqual(rig.dictation.recordingID, id)

        let app = relaunch(rig)
        XCTAssertEqual(app.interruptedToOpen, id)
        await rig.engine.say("and the second")
        await app.modelBecameReady(at: rig.root)
        let take = try XCTUnwrap(app.store.take(id))
        XCTAssertNil(take.pendingContinuation)
        XCTAssert(take.text.contains("first") && take.text.contains("second"), take.text)
    }

    func testTheNewestOfSeveralIsOpenedAndEveryOneIsWritten() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let ids = [try leave(rig, minutesAgo: 30), try leave(rig, minutesAgo: 10), try leave(rig, minutesAgo: 20)]
        let app = relaunch(rig)
        XCTAssertEqual(app.interruptedToOpen, ids[1])
        await app.modelBecameReady(at: rig.root)
        XCTAssertEqual(ids.compactMap { app.store.take($0)?.state }, [.written, .written, .written])
    }

    /// The list was not saved, the sound was: the dictation comes back.
    func testARecordingMissingFromTheListComesBack() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let id = try leave(rig, minutesAgo: 5, take: false)
        let app = relaunch(rig)
        XCTAssertEqual(app.interruptedToOpen, id)
        await app.modelBecameReady(at: rig.root)
        XCTAssertEqual(app.store.take(id)?.state, .written)
        XCTAssert(app.crashRecoveryStore.loadAll().isEmpty)
    }

    /// The header is brought up to date once a second: without mending, the
    /// last words before the app ended would be missing from the text.
    func testTheLastSecondIsNotLost() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let id = try leave(rig)
        let url = rig.store.audioFolder.appending(path: "\(id.uuidString).wav")
        let samples = 32_000
        try (WaveFileWriter.header(frames: samples - 9_000) + Data(count: samples * 2)).write(to: url)

        _ = relaunch(rig)
        let mended = try XCTUnwrap(FileManager.default.contents(atPath: url.path))
        XCTAssertEqual(mended.prefix(44), WaveFileWriter.header(frames: samples))
        XCTAssertEqual(mended.count, 44 + samples * 2)
    }

    /// Under "Never" nothing is noted while it records, but the sound is there.
    func testTheLastSecondIsNotLostWithoutANoteEither() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        let id = try leave(rig)
        rig.dictation.keepDictations = .never
        XCTAssert(rig.dictation.crashRecoveryStore.loadAll().isEmpty)
        let url = rig.store.audioFolder.appending(path: "\(id.uuidString).wav")
        try (WaveFileWriter.header(frames: 23_000) + Data(count: 64_000)).write(to: url)

        _ = relaunch(rig)
        XCTAssertEqual(FileManager.default.contents(atPath: url.path)?.prefix(44), WaveFileWriter.header(frames: 32_000))
    }

    /// Nor is there a note that says it was cut off, and yet its words, of an
    /// earlier hour, do not replace what is on the clipboard now.
    func testUnderNeverWhatWasCutOffIsShownAndNotCopied() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        rig.dictation.keepDictations = .never
        _ = try await endWhileRecording(rig)

        var copied: [String] = []
        let app = relaunch(rig) { copied.append($0) }
        await rig.engine.say("half of a thought")
        await app.modelBecameReady(at: rig.root)
        XCTAssertEqual(app.stageResult?.text, "Half of a thought")
        XCTAssertEqual(copied, [])

        // One of this run, stopped while the app was away, is copied.
        try writeTone(to: app.store.audioFolder.appending(path: "now.wav"), seconds: 2)
        app.store.insert(Take(duration: 2, audioFileName: "now.wav"))
        await rig.engine.say("a whole one")
        await app.modelBecameReady(at: rig.root)
        XCTAssertEqual(copied, ["A whole one"])
    }

    func testANoteWithNothingBehindItGoes() async throws {
        let rig = await Rig(modelReady: false, autoCopy: { _ in })
        defer { rig.clean() }
        try rig.dictation.crashRecoveryStore.saveCheckpoint(CrashRecoveryDraft(
            startedAt: .now, lastCheckpointAt: .now, activeSpeechDuration: 4, audioRelativePath: "gone.wav"
        ))
        let app = relaunch(rig)
        XCTAssertNil(app.interruptedToOpen)
        XCTAssert(app.crashRecoveryStore.loadAll().isEmpty)
        XCTAssert(app.store.takes.isEmpty)
    }

    // MARK: - What is on screen

    func testTheLiveDictationIsWhatTheAppShows() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        XCTAssertNil(app.livePage)
        let id = try await endWhileRecording(rig)
        XCTAssertEqual(app.livePage, .recorder)
        app.pauseRecording()
        XCTAssertEqual(app.livePage, .recorder, "paused is still going on")
        await app.finish()
        XCTAssertNil(app.livePage)
        await app.continueRecording(id)
        XCTAssertEqual(app.livePage, .take(id), "the dictation that is being continued")
        await app.finish()
        XCTAssertNil(app.livePage)
    }

    // MARK: - The Lock Screen

    func testACardNobodyKeepsUpToDateSaysSo() {
        typealias State = DictationActivityAttributes.ContentState
        for stage in [State.Stage.listening, .paused, .writing] {
            let state = State(stage: stage, startedAt: .now, duration: 12, copied: false)
            XCTAssertEqual(state.seen(isStale: false), state)
            XCTAssertEqual(state.seen(isStale: true).stage, .interrupted)
            XCTAssertFalse(state.seen(isStale: true).stage.isRunning, "no Stop, and the control is off")
        }
        for stage in [State.Stage.written, .failed] {
            let state = State(stage: stage, startedAt: .now, duration: 12, copied: false)
            XCTAssertEqual(state.seen(isStale: true), state, "a result does not go out of date")
        }
    }

    func testAnOlderRunsCardIsEndedAndOurOwnStays() async throws {
        try XCTSkipUnless(ActivityAuthorizationInfo().areActivitiesEnabled, "Live Activities are off on this Simulator")
        typealias Card = Activity<DictationActivityAttributes>
        let left = try Card.request(
            attributes: DictationActivityAttributes(),
            content: ActivityContent(state: .init(stage: .listening, startedAt: .now, copied: false), staleDate: nil)
        ).id
        let ours = LiveActivityController()
        ours.listening(since: .now)
        let own = try XCTUnwrap(ours.activityID)

        await LiveActivityController.endLeftBehind()
        let running = Card.activities.filter { $0.activityState == .active }.map(\.id)
        XCTAssertFalse(running.contains(left))
        XCTAssert(running.contains(own))
        ours.cancel()
    }

    /// Whatever needs the app is believed only as long as the app says so: a
    /// paused recording ends with the app like one that listens.
    func testEveryCardThatNeedsTheAppGoesOutOfDate() async throws {
        try XCTSkipUnless(ActivityAuthorizationInfo().areActivitiesEnabled, "Live Activities are off on this Simulator")
        typealias Card = Activity<DictationActivityAttributes>
        let card = LiveActivityController()
        func stale(_ stage: DictationActivityAttributes.ContentState.Stage) async throws -> Date? {
            let id = try XCTUnwrap(card.activityID)
            for _ in 0..<100 {
                if let content = Card.activities.first(where: { $0.id == id })?.content, content.state.stage == stage {
                    return content.staleDate
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("the card never said \(stage)")
            return nil
        }
        card.listening(since: .now)
        let listening = try await stale(.listening)
        XCTAssertNotNil(listening)
        card.paused(duration: 3)
        let paused = try await stale(.paused)
        XCTAssertNotNil(paused)
        card.writing(duration: 3)
        let writing = try await stale(.writing)
        XCTAssertNotNil(writing)
        card.cancel()
    }
}

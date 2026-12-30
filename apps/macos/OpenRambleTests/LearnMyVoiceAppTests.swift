import CryptoKit
import DictationCore
import LocalASR
import VoiceLessons
import XCTest

/// "Learn from my dictations" in the whole app: the switch, the dictations of the
/// History, and the speech model that comes back with one click.
@MainActor
final class LearnMyVoiceAppTests: XCTestCase {
    private var harness: AppHarness!
    private var mac: FakeMac!

    override func setUp() async throws {
        harness = try AppHarness()
        mac = FakeMac()
        harness.lessons = mac.surroundings
        harness.warmUpEngine = DirectoryRecordingEngine()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
    }

    override func tearDown() async throws { harness.tearDown() }

    /// An Intel Mac, or a build without the helper: only the row for a version
    /// that is there already, as before.
    func testWithoutTheHelperThereAreNoLessons() async throws {
        harness.lessons = nil
        try putPersonalModel()
        let state = try await started()
        XCTAssertNil(state.lessons)
        XCTAssertNotNil(PersonalModelRow.detail(for: state.personalModel))
    }

    /// A Mac without the teacher can still have a personal version from a previous install.
    func testDeleteWithoutTheHelperRemovesTheVersionAndKeepsHistoryOnRelaunch() async throws {
        harness.lessons = nil
        let version = try putPersonalModel()
        let personal = version.deletingLastPathComponent()
        let models = personal.deletingLastPathComponent()
        let record = LessonCenter.recordFile(beside: models)
        try LessonCenter.records(beside: models, in: harness.defaults)
            .save(LessonRecord(base: "sum", ended: Date()))
        try seedDictations(1)
        let state = try await started()
        XCTAssertNil(state.lessons)
        let saved = try XCTUnwrap(state.history.first?.id)
        PersonalModelRow.isOn(state).wrappedValue = true
        try await waitUntil { state.engineInUse?.path.contains("/Personal/") == true }
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))

        state.deleteWhatWasLearned()
        try await waitUntil { state.personalModel == .none && state.isEngineReady }
        XCTAssertFalse(FileManager.default.fileExists(atPath: personal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
        XCTAssertNil(harness.defaults.object(forKey: LessonCenter.recordKey))
        XCTAssertEqual(state.engineInUse?.path.contains("/Personal/"), false)
        XCTAssertNil(state.problem(of: .deletePersonalModel))

        let reopened = try await started()
        XCTAssertFalse(reopened.usesPersonalModel)
        XCTAssertEqual(reopened.personalModel, .none)
        XCTAssertEqual(reopened.history.map(\.id), [saved])
        XCTAssertFalse(harness.downloader.hasStarted)
    }

    /// Someone has a version and has switched it off. An update downloads
    /// nothing, teaches nothing and leaves the switch where it is.
    func testAnUpdateDoesNotTouchAVersionThatIsSwitchedOff() async throws {
        let version = try putPersonalModel()
        try harness.installLessonTeacherMarker()
        try seedDictations()
        let state = try await started()
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertFalse(state.usesPersonalModel)
        XCTAssertEqual(state.personalModel.directory?.lastPathComponent, version.lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: version.path))
        XCTAssertTrue(mac.jobs.isEmpty)
        XCTAssertFalse(harness.downloader.hasStarted)
        XCTAssertEqual(
            try plan(state).hint,
            "Ramble uses the normal model. What it learned stays on this Mac until you delete it."
        )
    }

    func testOldPreferenceWithoutDownloadNeedsADeliberateClick() async throws {
        harness.defaults.set(true, forKey: "usesPersonalModel")
        let state = try await started()
        XCTAssertFalse(state.learnsVoice)
        XCTAssertFalse(harness.downloader.hasStarted)
        XCTAssertNil(try plan(state).press)
        XCTAssertTrue(mac.jobs.isEmpty)
    }

    func testAClickOnTheSwitchGetsTheDownload() async throws {
        let state = try await started()
        XCTAssertFalse(harness.downloader.hasStarted)

        state.learnVoice(true)
        try await waitUntil { self.harness.downloader.hasStarted }
        XCTAssertTrue(state.usesPersonalModel)
        try await waitUntil { try self.plan(state).press == .cancelDownload }

        state.lessons?.cancelFetch()
        harness.downloader.release()
        try await waitUntil { state.lessons?.isFetching == false }
        XCTAssertTrue(state.isEngineReady, "dictation never waited for it")
    }

    func testAnExplicitLearningSwitchThatWasOnBeforeAnUpdateAsksForTheDownload() async throws {
        harness.defaults.set(true, forKey: "usesPersonalModel")
        harness.defaults.set(true, forKey: "voiceLessonsAllowed")
        let state = try await started()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(harness.downloader.hasStarted)
        guard case .download? = try plan(state).press else { return XCTFail("the row offers no download") }
    }

    func testTheDictationsOfTheHistoryAreTheLesson() async throws {
        let state = try await learning()
        let job = try XCTUnwrap(mac.jobs.first)

        XCTAssertEqual(Set(job.takes.map(\.id)), Set(state.history.map(\.id.uuidString)))
        XCTAssertTrue(job.takes.allSatisfy { FileManager.default.fileExists(atPath: $0.path) && $0.seconds == 120 })
        XCTAssertEqual(job.modelSum, try XCTUnwrap(try ModelManifest.bundled().files.first).sha256)
        XCTAssertTrue(FileManager.default.fileExists(atPath: job.model))
        XCTAssertTrue(FileManager.default.fileExists(atPath: job.voices))
        XCTAssertNil(job.current)
        XCTAssertEqual(try plan(state).press, .stop)
    }

    func testALessonStandsStillWhileThePersonDictates() async throws {
        let state = try await learning()

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState != .idle }
        XCTAssertEqual(mac.lesson?.calls, ["pause"])
        XCTAssertEqual(try plan(state).hint, "Learning, 0%. It goes on when Ramble is free.")

        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(mac.lesson?.calls, ["pause", "goOn"])
    }

    func testALessonStandsStillWhileSomethingPlays() async throws {
        let state = try await learning()
        state.isPlayingBack = true
        XCTAssertEqual(mac.lesson?.calls, ["pause"])
        state.isPlayingBack = false
        XCTAssertEqual(mac.lesson?.calls, ["pause", "goOn"])
    }

    func testWhatTheLessonMadeIsUsedAtOnce() async throws {
        let state = try await learning()
        XCTAssertNil(state.personalModel.directory)

        let version = try putPersonalModel()
        mac.lesson?.finish(.done(.better(
            LessonResult(taught: 20, tested: 4, words: 1000, plain: 70, before: 70, after: 60)
        )))
        try await waitUntil { state.lessons?.lesson == nil }
        XCTAssertEqual(state.personalModel.directory?.lastPathComponent, version.lastPathComponent)
        try await waitUntil { state.engineInUse?.path.contains("/Personal/") == true && state.isEngineReady }
        XCTAssertTrue(try plan(state).hint.hasPrefix("Learned from 20 minutes: 14% fewer mistakes"))

        // The normal model is one click away, and what was learned stays.
        state.learnVoice(false)
        try await waitUntil { state.engineInUse?.path.contains("/Personal/") == false && state.isEngineReady }
        XCTAssertTrue(FileManager.default.fileExists(atPath: version.path))
    }

    /// What is deleted now must not be learned a minute later.
    func testDeletingADictationEndsTheLessonThatHasIt() async throws {
        let state = try await learning()
        state.deleteHistoryEntry(try XCTUnwrap(state.history.first))
        XCTAssertEqual(mac.lesson?.calls, ["end"])
    }

    func testWithNeverThereIsNothingToLearnFrom() async throws {
        let state = try await learning()
        state.historyRetention = .never
        XCTAssertEqual(mac.lesson?.calls, ["end"])
        try await waitUntil { state.lessons?.lesson == nil }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(mac.jobs.count, 1)
        XCTAssertEqual(
            try plan(state).hint, "There is nothing to learn from while “\(Setting.keep.title)” is set to “Never”."
        )
    }

    func testDeleteTakesTheVersionAndTheDownloadAndKeepsTheDictations() async throws {
        let version = try putPersonalModel()
        harness.defaults.set(true, forKey: "usesPersonalModel")
        try harness.installLessonTeacherMarker()
        try seedDictations(1)
        let state = try await started()
        try await waitUntil { state.engineInUse?.path.contains("/Personal/") == true }

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState != .idle }
        state.deleteWhatWasLearned()
        XCTAssertTrue(state.usesPersonalModel, "not under a dictation")
        XCTAssertEqual(state.lastNotice?.message, "Dictation is in progress. Wait for it to finish.")
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }

        state.deleteWhatWasLearned()
        try await waitUntil { !FileManager.default.fileExists(atPath: version.path) && state.lessons?.isDeleting == false }
        XCTAssertFalse(state.usesPersonalModel)
        XCTAssertEqual(state.personalModel, .none)
        XCTAssertEqual(state.lessons?.download.isReady, false)
        XCTAssertEqual(state.lessons?.bytes, 0)
        XCTAssertFalse(state.history.isEmpty)
        try await waitUntil { state.isEngineReady }
        XCTAssertEqual(state.engineInUse?.path.contains("/Personal/"), false)
    }

    func testTheRowIsFoundInTheSearch() {
        XCTAssertEqual(Setting.matching(L10n.mac("Learn from my dictations")), [.speechModel])
    }

    /// A copy learned on another computer can remain in use after an update.
    /// Selecting a recognizer never gave permission to scan this Mac's history.
    func testAnInstalledPersonalModelDoesNotEnrollHistoryAfterAnUpdate() async throws {
        try putPersonalModel()
        try harness.installLessonTeacherMarker()
        try seedDictations()
        harness.defaults.set(true, forKey: "usesPersonalModel")
        let state = try await started()
        try await waitUntil { state.engineInUse?.path.contains("/Personal/") == true }
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertFalse(state.learnsVoice)
        XCTAssertFalse(try LearnMyVoicePlan.Facts(state, XCTUnwrap(state.lessons)).isOn)
        XCTAssertTrue(mac.jobs.isEmpty)
        XCTAssertFalse(harness.downloader.hasStarted)
        XCTAssertFalse(try plan(state).hint.contains("Ramble uses the normal model"))
        guard !state.learnsVoice else { return }

        state.learnVoice(true)
        try await waitUntil { !self.mac.jobs.isEmpty }
        XCTAssertTrue(state.learnsVoice)
        XCTAssertTrue(harness.defaults.bool(forKey: "voiceLessonsAllowed"))
        state.learnVoice(false)
        XCTAssertFalse(state.learnsVoice)
        XCTAssertFalse(harness.defaults.bool(forKey: "voiceLessonsAllowed"))
        XCTAssertEqual(mac.lesson?.calls, ["end"])
    }

    func testSwitchingBackToAnExistingModelCannotRestartTraining() async throws {
        try putPersonalModel()
        try harness.installLessonTeacherMarker()
        try seedDictations()
        let state = try await started()
        PersonalModelRow.isOn(state).wrappedValue = true
        try await waitUntil { state.engineInUse?.path.contains("/Personal/") == true }
        XCTAssertFalse(state.learnsVoice)
        XCTAssertTrue(mac.jobs.isEmpty)
        XCTAssertFalse(harness.defaults.bool(forKey: "voiceLessonsAllowed"))
        PersonalModelRow.isOn(state).wrappedValue = false
        XCTAssertFalse(state.learnsVoice)
    }

    func testOffAndOnInUseOnlyModeDoesNotRecoverOldConsent() async throws {
        let state = try await learning()
        XCTAssertTrue(state.learnsVoice)
        state.usesPersonalModel = false
        XCTAssertFalse(state.learnsVoice)
        state.usesPersonalModel = true
        XCTAssertFalse(state.learnsVoice)
        XCTAssertFalse(harness.defaults.bool(forKey: "voiceLessonsAllowed"))
    }


    // MARK: Helpers

    private func plan(_ state: AppState) throws -> LearnMyVoicePlan {
        LearnMyVoicePlan(.init(state, try XCTUnwrap(state.lessons)))
    }

    private func started() async throws -> AppState {
        let state = harness.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        await state.lessons?.refresh()
        return state
    }

    private func learning() async throws -> AppState {
        harness.defaults.set(true, forKey: "usesPersonalModel")
        harness.defaults.set(true, forKey: "voiceLessonsAllowed")
        try harness.installLessonTeacherMarker()
        try seedDictations()
        let state = try await started()
        try await waitUntil { state.lessons?.lesson != nil }
        return state
    }

    /// Two minutes each, from this afternoon.
    private func seedDictations(_ count: Int = 12) throws {
        let audio = harness.root.appending(path: "seed.wav")
        try Data("RIFF-test-audio".utf8).write(to: audio)
        let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: folder)
        for index in 0..<count {
            try store.record(
                text: "one two three", audio: audio, limit: 100,
                date: Date(timeIntervalSinceNow: Double(index - count) * 60 - 3600), durationSeconds: 120
            )
        }
    }

    /// A small file stands for the model.
    @discardableResult
    private func putPersonalModel() throws -> URL {
        let data = Data("voice".utf8)
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let base = try XCTUnwrap(try ModelManifest.bundled().files.first).sha256
        let personal = try AppPaths(root: harness.root).models().appending(path: "Personal", directoryHint: .isDirectory)
        let directory = personal.appending(path: String(sum.prefix(12)), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "voice.gguf"))
        try Data(#"{"base": "\#(base)", "sha256": "\#(sum)", "byteCount": \#(data.count)}"#.utf8)
            .write(to: personal.appending(path: "voice.json"))
        return directory
    }

    private func waitUntil(
        _ condition: @MainActor () throws -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(try condition(), "timed out", file: file, line: line)
    }
}

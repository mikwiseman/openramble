import DictationCore
import LocalASR
import VoiceLessons
import XCTest

/// When Ramble learns by itself, what it hands to the helper, and what it does
/// with the answer. The Mac, the app and the helper are played here.
@MainActor
final class LessonCenterTests: XCTestCase {
    private var harness: AppHarness!
    private var host: FakeLessonHost!
    private var mac: FakeMac!
    private var models: URL!

    override func setUp() async throws {
        harness = try AppHarness()
        models = try AppPaths(root: harness.root).models()
        host = FakeLessonHost()
        mac = FakeMac()
    }

    override func tearDown() async throws { harness.tearDown() }

    // MARK: When

    func testAQuietNightOnTheChargerTeaches() async throws {
        let center = try await started()
        try await waitUntil { self.mac.lesson != nil }

        let job = try XCTUnwrap(mac.jobs.first)
        XCTAssertEqual(job.takes, host.takes)
        XCTAssertEqual(job.model, "/models/voice.gguf")
        XCTAssertEqual(job.modelSum, "sum")
        XCTAssertNil(job.current)
        XCTAssertEqual(job.voices, "/voices/weight.bin")
        XCTAssertEqual(job.voice, [1, 2])
        XCTAssertTrue(job.teacher.hasSuffix("thewhisper-large-v3-turbo-8bit-mlx"))
        XCTAssertEqual(job.company, "")
        XCTAssertEqual(job.personal, personal.path)
        XCTAssertEqual(center.lesson, .init())
        XCTAssertEqual(host.events, [.lessonStarted])
    }

    func testNothingStartsWhereSomethingIsMissing() async throws {
        let obstacles: [(String, (LessonCenterTests) -> Void)] = [
            ("the switch is off", { $0.host.learnsVoice = false }),
            ("History keeps nothing", { $0.host.keepsDictations = false }),
            ("too few dictations", { $0.host.takes = [$0.host.takes[0]] }),
            ("on the battery", { $0.mac.night.isOnCharger = false }),
            ("a full disk", { $0.mac.night.freeBytes = 1_000_000 }),
            ("no speech model", { $0.host.lessonModel = nil }),
            ("no model for voices", { $0.host.voices = .notInstalled }),
            ("a dictation just now", { $0.host.lastDictationDate = Date() }),
        ]
        for (name, spoil) in obstacles {
            host = FakeLessonHost()
            mac = FakeMac()
            spoil(self)
            let center = try await started()
            center.look()
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertTrue(mac.jobs.isEmpty, name)
        }
    }

    func testWithoutTheTeacherNothingStartsAndAClickDoesNothing() async throws {
        let center = try makeCenter()
        await center.refresh()
        center.learnNow()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(mac.jobs.isEmpty)
        XCTAssertEqual(center.waitsFor, .teacher)
    }

    /// A Mac that is about to be left alone is looked at again soon.
    func testItWaitsForQuietAndThenStarts() async throws {
        mac.night.sinceTouch = 5
        let center = try await started()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(mac.jobs.isEmpty)
        mac.night.sinceTouch = 700
        try await waitUntil { center.lesson != nil }
    }

    func testAClickDoesNotWaitForTheNight() async throws {
        mac.night.sinceTouch = 0
        host.lastDictationDate = Date()
        let center = try await started()
        center.learnNow()
        try await waitUntil { center.lesson != nil }
    }

    // MARK: While it runs

    func testItStandsStillWhileRambleIsBusy() async throws {
        let center = try await running()
        host.needsTheMac = true
        center.look()
        XCTAssertEqual(mac.lesson?.calls, ["pause"], "at once, not at the next look")
        XCTAssertEqual(center.lesson?.isResting, true)
        host.needsTheMac = false
        center.look()
        XCTAssertEqual(mac.lesson?.calls, ["pause", "goOn"])
        XCTAssertEqual(host.events, [.lessonStarted, .lessonPaused, .lessonResumed])
    }

    func testItEndsWithTheChargerAndBeginsAgainWithIt() async throws {
        let center = try await running()
        mac.night.isOnCharger = false
        try await waitUntil { center.lesson == nil }
        XCTAssertEqual(mac.lesson?.calls, ["end"])
        XCTAssertNil(center.record, "it was cut off and does not count")

        mac.night.isOnCharger = true
        center.look()
        try await waitUntil { self.mac.jobs.count == 2 }
    }

    func testStopEndsItForThisNight() async throws {
        let center = try await running()
        center.stop()
        try await waitUntil { center.lesson == nil }
        center.look()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(mac.jobs.count, 1)
        XCTAssertNil(center.record?.last)
        XCTAssertNil(center.waitsFor, "the person can still ask for one")
        XCTAssertEqual(host.events.last, .lessonStopped)
    }

    func testTheSwitchEndsIt() async throws {
        let center = try await running()
        host.learnsVoice = false
        center.look()
        XCTAssertEqual(mac.lesson?.calls, ["end"])
        try await waitUntil { center.lesson == nil }
    }

    /// What is deleted now must not be learned a minute later.
    func testDeletingADictationItWasGivenEndsIt() async throws {
        let center = try await running()
        center.wereDeleted([UUID()])
        XCTAssertEqual(mac.lesson?.calls, [])

        let gone = host.takes.removeFirst()
        center.wereDeleted([try XCTUnwrap(UUID(uuidString: gone.id))])
        XCTAssertEqual(mac.lesson?.calls, ["end"])
        try await waitUntil { self.mac.jobs.count == 2 }
        XCTAssertFalse(try XCTUnwrap(mac.jobs.last).takes.contains(gone))
    }

    func testThePageSeesHowFarItIs() async throws {
        let center = try await running()
        mac.lesson?.say(.working(.teacher, share: 0.5))
        try await waitUntil { (center.lesson?.share ?? 0) > 0.1 }
        mac.lesson?.say(.working(.lesson, share: 0.5))
        try await waitUntil { (center.lesson?.share ?? 0) > 0.5 }
        XCTAssertEqual(host.events, [.lessonStarted, .lessonTeacher])
    }

    // MARK: How it ends

    func testABetterVersionIsTakenUpAndTheOldOneGoes() async throws {
        let (old, new, used) = (try version("aaaaaaaaaaaa"), try version("bbbbbbbbbbbb"), try version("cccccccccccc"))
        host.personalModel = .ready(directory: old)
        host.engineInUse = used
        let center = try await running()
        XCTAssertEqual(mac.jobs.first?.current, old.appending(path: "voice.gguf").path)

        host.found = .ready(directory: new)
        mac.lesson?.finish(.done(.better(result)))
        try await waitUntil { center.lesson == nil }

        XCTAssertEqual(host.personalModel, .ready(directory: new))
        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(new))
        XCTAssertTrue(exists(used), "the engine still has it open")
        XCTAssertEqual(center.record?.better, result)
        XCTAssertEqual(host.events, [.lessonStarted, .lessonBetter])

        // It is remembered, and the next night teaches nothing it has heard.
        let next = try makeCenter()
        await next.refresh()
        XCTAssertEqual(next.record, center.record)
        XCTAssertEqual(next.waitsFor, .minutes(have: 0, need: 10))
    }

    /// Nobody knows which version is meant, so none is thrown away.
    func testAVersionThatCannotBeUsedStaysOnTheDisk() async throws {
        let old = try version("aaaaaaaaaaaa")
        host.personalModel = .outdated
        let center = try await running()
        mac.lesson?.finish(.done(.notBetter(result)))
        try await waitUntil { center.lesson == nil }
        XCTAssertTrue(exists(old))
        XCTAssertNil(center.record?.better)
    }

    func testAHelperThatCrashesIsNotStartedAgainAtOnce() async throws {
        let left = try version("dddddddddddd")
        let center = try await running()
        mac.lesson?.finish(nil, status: 6)
        try await waitUntil { center.lesson == nil }
        center.look()
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(mac.jobs.count, 1)
        XCTAssertEqual(center.record?.last, .failed(reason: "gone"))
        XCTAssertNil(center.record?.heard, "the dictations are still new")
        XCTAssertEqual(host.codes.last, 6)
        XCTAssertFalse(exists(left), "what it left behind is as large as the speech model")
    }

    func testAHelperThatDoesNotStartIsAFailure() async throws {
        mac.refuses = true
        let center = try await started()
        try await waitUntil { center.record != nil }
        XCTAssertEqual(center.record?.last, .failed(reason: "start"))
        XCTAssertNil(center.lesson)
    }

    /// Told to end, a helper may say that it failed. It did what it was told.
    func testALessonThatWasEndedDidNotFail() async throws {
        let center = try await running()
        mac.lesson?.lastWord = .done(.failed(reason: "stopped"))
        mac.night.isOnCharger = false
        try await waitUntil { center.lesson == nil }
        XCTAssertNil(center.record)
        XCTAssertEqual(host.events.last, .lessonStopped)
    }

    // MARK: The download and deleting

    func testAFailedDownloadSaysWhyUntilItIsTriedAgain() async throws {
        let center = try makeCenter()
        await center.refresh()
        center.fetch()
        XCTAssertTrue(center.isFetching)
        XCTAssertTrue(host.askedForVoices)
        try await waitUntil { center.download.share != nil }
        harness.downloader.release(throwing: .unapprovedURL("elsewhere"))
        try await waitUntil { !center.isFetching }
        XCTAssertNotNil(center.download.failure)
        await center.refresh()
        XCTAssertNotNil(center.download.failure, "a look at the disk does not take the reason away")
    }

    func testDeleteEndsTheLessonAndLeavesNothing() async throws {
        let version = try version("aaaaaaaaaaaa")
        host.personalModel = .ready(directory: version)
        let center = try await running()
        XCTAssertGreaterThan(center.bytes, 0)

        host.found = PersonalModel.none
        let isDone = await center.delete()
        XCTAssertTrue(isDone)
        XCTAssertEqual(mac.lesson?.calls, ["end"])
        XCTAssertFalse(exists(personal))
        XCTAssertFalse(center.download.isReady)
        XCTAssertNil(center.record)
        XCTAssertNil(harness.defaults.data(forKey: LessonCenter.recordKey))
        XCTAssertFalse(exists(LessonCenter.recordFile(beside: models)))
        XCTAssertEqual(center.bytes, 0)
        XCTAssertFalse(center.isDeleting)
    }

    func testLessonRecordMigratesOnceFromUserDefaultsTo0600BackupExcludedFile() throws {
        let legacy = LessonRecord(base: "sum", ended: Date(timeIntervalSince1970: 1_800_000_000))
        harness.defaults.set(try JSONEncoder().encode(legacy), forKey: LessonCenter.recordKey)

        let center = try makeCenter()
        XCTAssertEqual(center.record, legacy)
        XCTAssertNil(harness.defaults.object(forKey: LessonCenter.recordKey))
        let file = LessonCenter.recordFile(beside: models)
        let mode = ((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    /// A new version is not learned beside one that should be gone.
    func testNothingIsLearnedWhileADeletionIsStuck() async throws {
        host.personalModel = .ready(directory: try version("aaaaaaaaaaaa"))
        host.refusesToDelete = true
        let center = try await started()
        let isDone = await center.delete()
        XCTAssertFalse(isDone)

        host.personalModel = .none
        // delete() removed the teacher even though the personal file could
        // not go. Restore the fixture so the pending deletion is the only
        // thing stopping this lesson. Wait for that check, not a timer.
        XCTAssertFalse(center.download.isReady)
        try harness.installLessonTeacherMarker()
        let before = host.deletionChecks
        await center.refresh()
        XCTAssertTrue(center.download.isReady)
        center.look()
        try await waitUntil { host.deletionChecks > before }
        XCTAssertTrue(mac.jobs.isEmpty)
        host.refusesToDelete = false
        center.look()
        try await waitUntil { center.lesson != nil }
    }

    // MARK: Helpers

    private let result = LessonResult(taught: 41, tested: 9, words: 1200, plain: 70, before: 70, after: 60)
    private var personal: URL { models.appending(path: "Personal", directoryHint: .isDirectory) }

    private func makeCenter() throws -> LessonCenter {
        try LessonCenter(
            host: host, teacher: [ModelManifest.bundledLessonTeacher()], models: models,
            downloader: harness.downloader, defaults: harness.defaults, surroundings: mac.surroundings
        )
    }

    private func started() async throws -> LessonCenter {
        try harness.installLessonTeacherMarker()
        let center = try makeCenter()
        await center.refresh()
        return center
    }

    private func running() async throws -> LessonCenter {
        let center = try await started()
        try await waitUntil { center.lesson != nil }
        return center
    }

    private func version(_ name: String) throws -> URL {
        let folder = personal.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("voice".utf8).write(to: folder.appending(path: "voice.gguf"))
        return folder
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }
}

// MARK: - Players

/// The app, as far as a lesson knows it.
@MainActor
final class FakeLessonHost: LessonHost {
    var learnsVoice = true
    var keepsDictations = true
    var needsTheMac = false
    var lastDictationDate: Date? = Date(timeIntervalSinceNow: -7200)
    /// 24 minutes, in the past.
    var takes = (0..<12).map {
        LessonTake(
            id: UUID().uuidString, path: "/History/\($0).wav", date: Date(timeIntervalSince1970: 1_800_000_000 + Double($0)),
            seconds: 120
        )
    }
    var lessonModel: LessonModel? = LessonModel(
        file: URL(filePath: "/models/voice.gguf"), sum: "sum", voices: URL(filePath: "/voices/weight.bin"), voice: [1, 2]
    )
    var personalModel = PersonalModel.none
    /// What the next look at `Models/Personal` finds.
    var found: PersonalModel?
    var voices = ModelState.ready(directory: URL(filePath: "/voices"))
    var voicesModel: LessonDownload.Part { .init(state: voices, bytes: 14_000_000) }
    private(set) var askedForVoices = false
    var engineInUse: URL?
    var refusesToDelete = false
    private(set) var events: [DiagnosticEvent] = []
    private(set) var codes: [Int?] = []

    func lessonTakes() async -> [LessonTake] { takes }
    func getVoicesModel() { askedForVoices = true }
    func useWhatWasLearned() async { personalModel = found ?? personalModel }
    private(set) var deletionChecks = 0
    func finishDeletion(for scope: DeletionScope) -> Bool {
        if scope == .deletePersonalModel { deletionChecks += 1 }
        return !refusesToDelete
    }
    func delete(files: [URL], folders: [URL], keys: [String], for scope: DeletionScope) -> Bool {
        guard !refusesToDelete else { return false }
        for url in files + folders { try? FileManager.default.removeItem(at: url) }
        return true
    }
    func noteLesson(_ event: DiagnosticEvent, milliseconds: Int?, errorCode: Int?) {
        events.append(event)
        codes.append(errorCode)
    }
}

/// A Mac in a quiet night, and the helper on it.
@MainActor
final class FakeMac {
    var night: LessonNight = {
        var night = LessonNight()
        night.isOnCharger = true
        night.sinceTouch = 7200
        night.freeBytes = 50_000_000_000
        return night
    }()
    var refuses = false
    private(set) var jobs: [LessonJob] = []
    private(set) var lesson: FakeLessonRun?

    var surroundings: LessonCenter.Surroundings {
        LessonCenter.Surroundings(
            start: { [unowned self] job in
                if refuses { throw CocoaError(.fileNoSuchFile) }
                jobs.append(job)
                let run = FakeLessonRun()
                lesson = run
                return run
            },
            night: { [unowned self] _ in night },
            everyHour: { _ in nil },
            whileLearning: .milliseconds(5),
            whileNear: .milliseconds(5)
        )
    }
}

@MainActor
final class FakeLessonRun: LessonRun {
    let news: AsyncStream<LessonNews>
    private let teller: AsyncStream<LessonNews>.Continuation
    private(set) var calls: [String] = []
    /// What it still says when it is told to end.
    var lastWord: LessonMessage?

    init() { (news, teller) = AsyncStream.makeStream(of: LessonNews.self) }

    func pause() { calls.append("pause") }
    func goOn() { calls.append("goOn") }
    func end() {
        calls.append("end")
        finish(lastWord, status: 15)
    }

    func say(_ message: LessonMessage) { teller.yield(.said(message)) }
    func finish(_ message: LessonMessage?, status: Int32 = 0) {
        if let message { say(message) }
        teller.yield(.gone(status: status))
        teller.finish()
    }
}

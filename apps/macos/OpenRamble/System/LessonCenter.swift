import DictationCore
import Foundation
import LocalASR
import Observation
import VoiceLessons

/// What lessons ask of the app.
@MainActor
protocol LessonHost: AnyObject {
    /// The switch "Learn from my dictations".
    var learnsVoice: Bool { get }
    /// Whether History keeps anything at all.
    var keepsDictations: Bool { get }
    /// Ramble listens, writes, records or plays something.
    var needsTheMac: Bool { get }
    var lastDictationDate: Date? { get }
    /// The dictations that can teach. Looked up away from the main thread.
    func lessonTakes() async -> [LessonTake]
    /// `nil` as long as the model that Ramble ships is not on this Mac.
    var lessonModel: LessonModel? { get }
    var personalModel: PersonalModel { get }
    /// The small model that tells voices apart. It has its own download.
    var voicesModel: LessonDownload.Part { get }
    func getVoicesModel()
    /// Look at `Models/Personal` again, and recognize with what is there.
    func useWhatWasLearned() async
    /// The version the engine has open, which must stay on the disk.
    var engineInUse: URL? { get }
    func noteLesson(_ event: DiagnosticEvent, milliseconds: Int?, errorCode: Int?)
    /// Deletes for good, at the next start if not now. Whether all of it is gone.
    func delete(files: [URL], folders: [URL], keys: [String], for scope: DeletionScope) -> Bool
    /// The same for what an earlier press left behind.
    func finishDeletion(for scope: DeletionScope) -> Bool
}

/// The speech model a lesson starts from, and what else the app already has.
struct LessonModel: Equatable, Sendable {
    var file: URL
    var sum: String
    /// `weight.bin` of the model that tells voices apart.
    var voices: URL
    var voice: [Float]?
}

/// "Learn from my dictations": when Ramble learns, what the page says about it, and the
/// helper that does it.
///
/// The app only starts the helper, watches it and looks at the result.
/// `LessonNight` says when, and the helper decides alone what is good enough.
@MainActor
@Observable
final class LessonCenter {
    /// The Mac, so that a test can bring its own.
    struct Surroundings {
        var start: @MainActor (LessonJob) throws -> any LessonRun<LessonMessage>
        /// A night with everything filled in that the Mac knows. The folder is
        /// on the disk that has to have room.
        var night: @MainActor (URL) -> LessonNight
        /// Asks for a look once in a while, as long as the answer is kept.
        var everyHour: @MainActor (@escaping @MainActor () -> Void) -> AnyObject?
        /// How often a running lesson is looked at, and one that waits for quiet.
        var whileLearning = Duration.seconds(5)
        var whileNear = Duration.seconds(60)
    }

    struct Lesson: Equatable {
        /// 0 to 1, over all steps.
        var share = 0.0
        var isResting = false
    }

    /// Why the app ends a lesson before its time.
    private enum Reason { case person, conditions, deleted }

    /// The lesson that is running, for the page.
    private(set) var lesson: Lesson?
    private(set) var record: LessonRecord? {
        didSet { save() }
    }
    /// The last look at the Mac and the dictations.
    private(set) var night = LessonNight()
    /// What the disk holds of what this feature downloads and makes.
    private(set) var bytes: Int64 = 0
    private(set) var isDeleting = false
    private var fetched: [LessonDownload.Part]
    private(set) var isFetching = false

    /// The teacher first. A pack of other voices comes after it one day.
    @ObservationIgnored private let stores: [(store: ModelStore, layout: ModelInstallLayout)]
    @ObservationIgnored private let models: URL
    @ObservationIgnored private let surroundings: Surroundings
    @ObservationIgnored private let recordStore: PrivateJSONStore<LessonRecord>
    @ObservationIgnored private weak var host: (any LessonHost)?

    @ObservationIgnored private var run: (any LessonRun<LessonMessage>)?
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var endedFor: Reason?
    @ObservationIgnored private var outcome: LessonOutcome?
    @ObservationIgnored private var given: [LessonTake] = []
    @ObservationIgnored private var base = ""
    @ObservationIgnored private var step: LessonMessage.Step?
    @ObservationIgnored private var began = ContinuousClock.now
    @ObservationIgnored private var stepBegan = ContinuousClock.now

    @ObservationIgnored private var takes: [LessonTake]?
    /// Counts the changes of the dictations, so that a list that was read
    /// meanwhile is not taken for the newest.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var hourly: AnyObject?
    @ObservationIgnored private var awake: (any NSObjectProtocol)?

    /// Where an older version kept the record.
    nonisolated static let recordKey = "lastVoiceLesson"

    nonisolated static func recordFile(beside models: URL) -> URL {
        models.deletingLastPathComponent().appending(path: "last-voice-lesson.json", directoryHint: .notDirectory)
    }

    static func records(beside models: URL, in defaults: UserDefaults) -> PrivateJSONStore<LessonRecord> {
        PrivateJSONStore(fileURL: recordFile(beside: models), olderKey: recordKey, in: defaults)
    }

    init(
        host: any LessonHost, teacher: [ModelManifest], models: URL, downloader: any ModelDownloading,
        defaults: UserDefaults, surroundings: Surroundings
    ) throws {
        self.host = host
        self.surroundings = surroundings
        self.models = models
        stores = try teacher.map {
            let layout = try ModelInstallLayout(manifest: $0, root: models)
            return (ModelStore(manifest: $0, layout: layout, downloader: downloader), layout)
        }
        fetched = teacher.map { LessonDownload.Part(state: .notInstalled, bytes: $0.totalByteCount) }
        recordStore = Self.records(beside: models, in: defaults)
        record = recordStore.load()
        hourly = surroundings.everyHour { [weak self] in self?.look() }
        Task { [weak self] in await self?.refresh() }
    }

    private var personal: URL { models.appending(path: "Personal", directoryHint: .isDirectory) }

    /// Everything that is downloaded for this, the app's own small model too.
    var download: LessonDownload {
        LessonDownload(parts: fetched + (host.map { [$0.voicesModel] } ?? []))
    }

    /// What a lesson that the person asks for would wait for.
    var waitsFor: LessonNight.Wait? {
        var night = night
        night.hasTeacher = download.isReady
        return night.wait(asked: true)
    }

    // MARK: - When

    /// Something changed that matters: a dictation began or ended, the display
    /// went dark, a switch was pressed. A running lesson follows at once.
    func look() {
        guard run == nil else { return follow() }
        guard watch == nil else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled, let pause = await self?.next() {
                try? await Task.sleep(for: pause)
            }
            self?.watch = nil
        }
    }

    /// The dictations are others than before.
    func dictationsChanged() {
        takes = nil
        changes += 1
        look()
    }

    /// The person deleted these. If the lesson has one of them, it ends: what
    /// is deleted now must not be learned a minute later.
    func wereDeleted(_ ids: Set<UUID>) {
        let names = Set(ids.map(\.uuidString))
        if run != nil, given.contains(where: { names.contains($0.id) }) { end(for: .deleted) }
        dictationsChanged()
    }

    /// Look at the disk again: the page is opened, or the app has started.
    func refresh() async {
        if !isFetching, !isDeleting {
            for index in stores.indices {
                let found = await stores[index].store.refreshState()
                // The reason of a failure stays until something is there.
                if case .failed = fetched[index].state, found == .notInstalled { continue }
                fetched[index].state = found
            }
        }
        await weigh()
        await count()
        look()
    }

    /// One look, and how long until the next one. `nil`: until something
    /// happens.
    private func next() async -> Duration? {
        guard lesson == nil else { return nil }
        guard let host, host.learnsVoice, host.keepsDictations, host.lessonModel != nil, !isDeleting else {
            stayAwake(false)
            return nil
        }
        await count()
        if night.wait() == nil {
            await start()
            return nil
        }
        stayAwake(night.isNear)
        return night.isNear ? surroundings.whileNear : nil
    }

    /// Fill in the night: the Mac, the dictations, the last lesson.
    private func count() async {
        guard let host else { return }
        let takes: [LessonTake]
        if let known = self.takes {
            takes = known
        } else {
            let before = changes
            takes = host.keepsDictations ? await host.lessonTakes() : []
            if before == changes { self.takes = takes }
        }
        let now = Date()
        var night = surroundings.night(models)
        night.isBusy = host.needsTheMac
        night.sinceDictation = host.lastDictationDate.map { max(0, now.timeIntervalSince($0)) } ?? .infinity
        night.hasTeacher = download.isReady
        LessonRecord.fill(
            &night, takes: takes, record: record, base: host.lessonModel?.sum, personal: host.personalModel, now: now
        )
        if night != self.night { self.night = night }
    }

    // MARK: - A lesson

    /// The person's own click. It waits for no night.
    func learnNow() {
        Task {
            await count()
            guard let host, host.learnsVoice, host.keepsDictations, night.wait(asked: true) == nil else { return }
            await start()
        }
    }

    /// The person's own click. The next lesson comes another night.
    func stop() { end(for: .person) }

    private func start() async {
        guard lesson == nil, !isStarting, !isDeleting, let host else { return }
        // Nothing is learned beside something that should be gone.
        guard host.finishDeletion(for: .deletePersonalModel) else { return }
        isStarting = true
        defer { isStarting = false }
        // The newest list. One that was deleted a moment ago must not be in it.
        var takes: [LessonTake] = [], before: Int
        repeat {
            before = changes
            takes = await host.lessonTakes()
        } while before != changes
        guard let model = host.lessonModel, let teacher = stores.first?.layout.engineDirectory,
              host.learnsVoice, !isDeleting, !takes.isEmpty else { return }
        let job = LessonJob(
            takes: takes,
            model: model.file.path,
            modelSum: model.sum,
            current: host.personalModel.directory?.appending(path: "voice.gguf", directoryHint: .notDirectory).path,
            teacher: teacher.path,
            company: stores.count > 1 ? stores[1].layout.engineDirectory.path : "",
            voices: model.voices.path,
            voice: model.voice,
            personal: personal.path
        )
        (given, base, outcome, endedFor, step) = (takes, model.sum, nil, nil, nil)
        (began, stepBegan) = (.now, .now)
        do {
            let run = try surroundings.start(job)
            self.run = run
            lesson = Lesson()
            stayAwake(true)
            host.noteLesson(.lessonStarted, milliseconds: nil, errorCode: nil)
            EngineNotes.note("lesson: \(takes.count) dictations, \(Int(LessonChooser.minutes(takes))) min")
            listening = Task { [weak self] in
                for await news in run.news { await self?.hear(news) }
            }
            following = Task { [weak self, pause = surroundings.whileLearning] in
                while !Task.isCancelled {
                    self?.follow()
                    try? await Task.sleep(for: pause)
                }
            }
        } catch {
            await finish(with: .failed(reason: "start"), status: (error as NSError).code)
        }
    }

    /// Let the helper work, hold it still or end it, as the Mac allows.
    private func follow() {
        guard let run, let host, endedFor == nil else { return }
        var now = surroundings.night(models)
        now.isBusy = host.needsTheMac
        if !host.learnsVoice || !host.keepsDictations || now.duty == .end { return end(for: .conditions) }
        let rests = now.duty == .rest
        guard rests != lesson?.isResting else { return }
        lesson?.isResting = rests
        if rests { run.pause() } else { run.goOn() }
        host.noteLesson(rests ? .lessonPaused : .lessonResumed, milliseconds: nil, errorCode: nil)
    }

    private func end(for reason: Reason) {
        guard let run, endedFor == nil else { return }
        endedFor = reason
        run.end()
    }

    private func hear(_ news: LessonNews) async {
        switch news {
        case let .said(.working(step, share)):
            if step != self.step {
                noteStep()
                (self.step, stepBegan) = (step, .now)
            }
            let share = step.overall(share)
            // The page has whole percents, and a line comes with every sentence.
            if share - (lesson?.share ?? 0) >= 0.005 { lesson?.share = share }
        case let .said(.done(outcome)):
            self.outcome = outcome
        case let .gone(status):
            noteStep()
            let outcome = outcome ?? .failed(reason: "gone")
            if case .failed = outcome, endedFor != nil { return await finish(with: nil, status: 0) }
            await finish(with: outcome, status: Int(status))
        }
    }

    /// `outcome` is `nil` if the app ended the lesson. What the helper had
    /// finished before that counts all the same.
    private func finish(with outcome: LessonOutcome?, status: Int) async {
        // From here on there is nothing to hold still. The page still shows the
        // lesson, and no other one begins, until its result is in place.
        run = nil
        following?.cancel()
        let milliseconds = Self.milliseconds(since: began)
        switch outcome {
        case let .better(result): note(.lessonBetter, milliseconds, result)
        case let .notBetter(result): note(.lessonNotBetter, milliseconds, result)
        case .tooLittle: host?.noteLesson(.lessonTooLittle, milliseconds: milliseconds, errorCode: nil)
        case let .failed(reason):
            host?.noteLesson(.lessonFailed, milliseconds: milliseconds, errorCode: status)
            EngineNotes.note("lesson failed: \(LessonRecord.code(reason))")
        case nil: host?.noteLesson(.lessonStopped, milliseconds: milliseconds, errorCode: nil)
        }
        if outcome != nil || endedFor == .person {
            record = LessonRecord.after(
                record, outcome: outcome, base: base, newest: given.map(\.date).max(), now: Date()
            )
        }
        await host?.useWhatWasLearned()
        await tidy()
        (listening, following, given, step) = (nil, nil, [], nil)
        lesson = nil
        stayAwake(false)
        await weigh()
        // What is new to the next lesson is counted from this one.
        dictationsChanged()
    }

    private func noteStep() {
        guard let step else { return }
        let event: DiagnosticEvent = switch step {
        case .voices: .lessonVoices
        case .teacher: .lessonTeacher
        case .lesson: .lessonLearned
        case .test: .lessonTested
        }
        host?.noteLesson(event, milliseconds: Self.milliseconds(since: stepBegan), errorCode: nil)
    }

    private func note(_ event: DiagnosticEvent, _ milliseconds: Int, _ result: LessonResult) {
        host?.noteLesson(event, milliseconds: milliseconds, errorCode: nil)
        EngineNotes.note(
            "lesson: \(Int(result.taught)) min taught, \(Int(result.tested)) min tested, \(result.words) words, "
                + "wrong \(result.plain) → \(result.before) → \(result.after)"
                + (result.against.map { ", \($0.rawValue)" } ?? "")
        )
    }

    // MARK: - The download

    /// Get the teacher. Dictation is untouched.
    func fetch() {
        guard let host, !isFetching, !isDeleting else { return }
        isFetching = true
        host.getVoicesModel()
        Task {
            for index in stores.indices {
                let store = stores[index].store
                let latest = await store.refreshState()
                if !latest.isReady {
                    let states = await store.states()
                    let monitor = Task { for await state in states { fetched[index].state = state } }
                    if latest.requiresRepair { await store.repair() } else { await store.install() }
                    monitor.cancel()
                    // What the store said before is still under way, and would replace its last word.
                    await monitor.value
                }
                fetched[index].state = await store.currentState()
                guard fetched[index].state.isReady else { break }
            }
            isFetching = false
            await weigh()
            await count()
            look()
        }
    }

    func cancelFetch() {
        guard isFetching else { return }
        Task { for part in stores { await part.store.cancelInstall() } }
    }

    // MARK: - Deleting

    /// Remove what was learned and what was downloaded for it. The app has
    /// gone back to the normal model before this is called. Whether all of it is gone.
    func delete() async -> Bool {
        guard !isDeleting else { return true }
        isDeleting = true
        end(for: .deleted)
        await listening?.value
        var folders = [personal]
        for index in stores.indices {
            await stores[index].store.delete()
            fetched[index].state = await stores[index].store.currentState()
            if case .failed = fetched[index].state { folders.append(stores[index].layout.modelDirectory) }
        }
        let isDone = host?.delete(
            files: [recordStore.fileURL], folders: folders, keys: [Self.recordKey], for: .deletePersonalModel
        ) ?? false
        record = nil
        await host?.useWhatWasLearned()
        await weigh()
        isDeleting = false
        await count()
        return isDone
    }

    /// The numbers of the last lesson belong to the voice that is being forgotten.
    func forgetRecord() { record = nil }

    /// Versions that nobody uses any more, and what a lesson that was cut off
    /// has left. Every version is as large as the speech model.
    private func tidy() async {
        guard let host else { return }
        let current: URL?
        switch host.personalModel {
        case .none: current = nil
        case let .ready(directory): current = directory
        // Which one is meant is not known here, so all of them stay.
        case .outdated, .damaged: return
        }
        let kept = Set([current, host.engineInUse].compactMap { $0?.lastPathComponent })
        let personal = personal
        await Task.detached(priority: .utility) {
            let found = try? FileManager.default.contentsOfDirectory(
                at: personal, includingPropertiesForKeys: [.isDirectoryKey]
            )
            for folder in found ?? [] where !kept.contains(folder.lastPathComponent) {
                guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
                try? FileManager.default.removeItem(at: folder)
            }
        }.value
    }

    /// How much Delete would free.
    private func weigh() async {
        let folders = [personal] + stores.map(\.layout.modelDirectory)
        let bytes = await Task.detached(priority: .utility) {
            folders.reduce(Int64(0)) { $0 + Self.bytes(in: $1) }
        }.value
        if bytes != self.bytes { self.bytes = bytes }
    }

    private nonisolated static func bytes(in folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else {
            return 0
        }
        return files.reduce(Int64(0)) { sum, file in
            guard let values = try? (file as? URL)?.resourceValues(forKeys: keys), values.isRegularFile == true else {
                return sum
            }
            return sum + Int64(values.fileSize ?? 0)
        }
    }

    // MARK: - Small things

    /// Ramble quits. The helper would notice by itself; this way it ends first.
    func quit() {
        watch?.cancel()
        end(for: .conditions)
        stayAwake(false)
    }

    /// The Mac would fall asleep a minute after its display and learn nothing.
    /// With the lid closed it sleeps all the same.
    private func stayAwake(_ should: Bool) {
        if should, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Learning your voice")
        } else if !should, let activity = awake {
            ProcessInfo.processInfo.endActivity(activity)
            awake = nil
        }
    }

    private func save() {
        if let record { try? recordStore.save(record) } else { try? recordStore.clear() }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let time = start.duration(to: .now).components
        return Int(time.seconds) * 1000 + Int(time.attoseconds / 1_000_000_000_000_000)
    }
}

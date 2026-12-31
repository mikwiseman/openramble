import AVFoundation
import CoreAudio
import CoreVideo
@testable import DictationAudio
@testable import DictationCore
@testable import LocalASR
import VoiceLessons
import XCTest

/// "Learn my lips" from everyday dictations, once through: from the key to a lip reader that knows one mouth better.
///
/// Opt-in: it needs a film of somebody who speaks, the real models and the helper, and none of them is in the
/// repository. `scripts/learn-my-lips-film.sh` sets it up, and every other run skips it. `AppState` is the real one, with
/// Voice 5.1, Voice Lock, the lip reader and `ramble-lessons`. Played are the key, the microphone, the camera's pictures and
/// the window that takes the text, and the night comes when the test says so.
///
/// It prints counts and times, and never a word, a name or a path. So no assertion compares sentences by `XCTAssertEqual`.
@MainActor
final class EverydayLipsFilmTests: XCTestCase {
    /// `plan.json` in the folder of films.
    private struct Plan: Decodable {
        struct Take: Decodable {
            /// 32-bit float samples, 16,000 a second. None where only the lips are read.
            let sound: String?
            /// A film for the app's own face finder, or the pictures that one made before (`.lip` and `.face`).
            let film, cuts: String?
            let said: String?
        }

        /// What teaches Voice Lock.
        let voice: [String]
        /// The person, aloud and in the picture.
        let theirs: [Take]
        /// Their words beside the face of somebody else, beside nobody's, and beside their own at another sentence.
        let otherFace, noFace, otherSentence: [Take]
        /// Somebody else's words, while the person looks on.
        let otherVoice: [Take]
        /// Sentences that no dictation has, for their lips alone.
        let unseen: [Take]
        /// Drawn pictures and a voice from the Mac: no lips in it say anything. So whoever has a face teaches, only to
        /// see that everything goes its way.
        let isRehearsal: Bool?
    }

    private var harness: AppHarness!
    private var state: AppState!
    private var folder: URL!
    private var isRehearsal = false
    private var timesForgotten = 0
    private let stage = FilmStage()
    private let notes = Notes()

    override func tearDown() async throws {
        guard harness != nil else { return }
        state?.everydayLips?.quit()
        state?.cancelLipCameraCapture()
        await harness.recognizer?.unload()
        harness.tearDown()
        (state, harness) = (nil, nil)
    }

    func testEverydayDictationsTeachTheLips() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let place = env["LIPS_FILM"], let models = env["LIPS_FILM_MODELS"], let helper = env["LIPS_FILM_HELPER"] else {
            throw XCTSkip("Run scripts/learn-my-lips-film.sh: it needs a film, the models and the helper.")
        }
        let began = ContinuousClock.now
        folder = URL(fileURLWithPath: place, isDirectory: true)
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: folder.appending(path: "plan.json")))
        isRehearsal = plan.isRehearsal == true
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helper), "no helper")

        try await open(models: URL(fileURLWithPath: models, isDirectory: true))
        try await learnVoice(from: plan.voice.flatMap { try Self.floats(folder.appending(path: $0)) })
        say("ready after \(Self.seconds(since: began)) s, \(Int(Self.footprint())) MB, load \(Self.load())")

        state.lipHelperForTests = URL(fileURLWithPath: helper)
        try await nothingIsKeptWithoutTheSwitchAndTheYes(plan)
        begin()
        try await theyTeach(plan.theirs)
        try await nobodyElseTeaches(plan)
        try await thereIsEnough(plan.theirs)
        let unseen = try await films(of: plan.unseen), before = await read(unseen)
        let isBetter = try await aLesson()
        try await itIsWorn(isBetter, unseen: unseen, before: before)
        try await itIsForgotten(plan, unseen: unseen, before: before)
        say("over after \(Self.seconds(since: began)) s, \(Int(Self.footprint())) MB, load \(Self.load())")
    }

    // MARK: - Step by step

    /// The version that ships has its switch off, also for somebody who said yes to one that was only tried. And with
    /// the switch on nothing is kept before the yes.
    private func nothingIsKeptWithoutTheSwitchAndTheYes(_ plan: Plan) async throws {
        let some = Array(plan.theirs.prefix(2))
        state.lipsMayLearn = true
        XCTAssertFalse(state.canLearnLipsFromDictations)
        var pictures = 0
        for take in some { pictures += try await dictate(take, withAKnownMouth: false).pictures }
        // It takes the second English ear, which isn't here, or a line read from the page. So from here on the test says so.
        say("after \(some.count) dictations the mouth is \(state.knowsYourMouth ? "known" : "not known yet")")
        for take in some { pictures += try await dictate(take).pictures }
        XCTAssertGreaterThan(pictures, 0, "the camera is open, and all the same nothing is learned")
        nothingLies("with the switch off")
        state.lipsMayLearn = nil
        state.learnsLipsFromDictationsForTests = true
        XCTAssertTrue(state.canLearnLipsFromDictations)
        for take in some { _ = try await dictate(take) }
        nothingLies("before the yes")
        say("switch off, and on without a yes: \(3 * some.count) dictations, nothing kept")
    }

    private func nothingLies(_ when: String) {
        XCTAssertNil(state.everydayLips, when)
        XCTAssertFalse(state.personalLips?.isThere ?? true, when)
        XCTAssertEqual(notes.looks, 0, when)
        let all = FileManager.default.enumerator(at: harness.root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        XCTAssertFalse(all.isEmpty)
        XCTAssertFalse(all.contains { $0.pathExtension == "eyes" }, when)
    }

    /// The yes. What the app has around it is overheard, and the Mac is as good as at night.
    private func begin() {
        state.lipSurroundingsForTests = { [notes, isRehearsal] mac in
            let (look, night, start) = (mac.look, mac.night, mac.start)
            mac.look = { film, words in
                notes.isAsked()
                let told = await look(film, words)
                notes.isAnswered(told.map { $0.seen - $0.blind })
                guard isRehearsal, let told else { return told }
                return OreLipEyes.Testimony(rows: told.rows, seen: told.blind + 2 * LipWitness.line, blind: told.blind)
            }
            mac.night = {
                var told = night()
                (told.isOnCharger, told.isLowPower, told.isWatched, told.isHot) = (true, false, false, false)
                told.sinceTouch = notes.isNight ? 3_600 : 0
                // Switched off, the lips say 0, and that stays.
                if told.sinceDictation > 0 { told.sinceDictation = 3_600 }
                return told
            }
            mac.start = { Overheard(try start($0), by: notes) }
            mac.whileNear = .seconds(1)
        }
        state.lipsMayLearn = true
        XCTAssertNotNil(state.everydayLips)
    }

    private func theyTeach(_ takes: [Plan.Take]) async throws {
        var kept = 0, shown = 0, wrong = 0, words = 0
        for (place, take) in takes.enumerated() {
            let told = try await dictate(take)
            kept += told.isKept ? 1 : 0
            shown += told.margin.map { $0 >= LipWitness.line } == true ? 1 : 0
            wrong += told.wrong
            words += told.words
            say("theirs \(place + 1) of \(takes.count): \(told.line)")
        }
        say("theirs: \(kept) of \(takes.count) teach, the lips said the words in \(shown), \(wrong) of \(words) words heard wrong, \(minutes) minutes lie there")
        // On practice films 85 to 94 of 100 came over the line of `LipWitness`.
        XCTAssertGreaterThanOrEqual(4 * kept, 3 * takes.count, "too many of the person's own teach nothing")
        XCTAssertEqual(files.count, kept, "one file for each")
    }

    private func nobodyElseTeaches(_ plan: Plan) async throws {
        let before = files, forgotten = timesForgotten
        for (name, takes) in [
            ("another face", plan.otherFace), ("no face", plan.noFace), ("their face at another sentence", plan.otherSentence),
            ("another voice", plan.otherVoice),
        ] {
            var kept = 0
            for (place, take) in takes.enumerated() {
                let told = try await dictate(take)
                kept += told.isKept ? 1 : 0
                say("\(name) \(place + 1) of \(takes.count): \(told.line)")
            }
            say("\(name): \(kept) of \(takes.count) teach")
            XCTAssertEqual(kept, 0, name)
        }
        XCTAssertEqual(files, before)
        say("meanwhile the app stopped knowing the mouth \(timesForgotten - forgotten) times")
    }

    /// Which sentences only test is decided by chance, and a few dictations can have too few of them. Whoever
    /// dictates on gets them. Here somebody says a sentence again.
    private func thereIsEnough(_ takes: [Plan.Take]) async throws {
        var again = 0
        for take in takes where !isEnough {
            again += 1
            _ = try await dictate(take)
        }
        say("\(again) sentences said again, \(minutes) minutes lie there")
        XCTAssertTrue(isEnough, "not enough for a lesson")
    }

    /// Whether the helper will find enough, by its own rule.
    private var isEnough: Bool {
        guard let lips = state.personalLips else { return false }
        let shelf = LipLessonShelf(in: lips.root)
        guard shelf.minutes().all >= LipLessonNight.firstMinutes else { return false }
        let takes = shelf.takes { id in state.history.first { $0.id == id }?.text }
        return LipLessonChooser.choose(takes) { index in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: takes[index].eyes)), let eyes = try? EyeNumbers(data) else { return [] }
            return LipLessonChooser.pieces(take: index, said: takes[index].said, times: eyes.words, pictures: eyes.pictures)
        }.chosen != nil
    }

    /// - Returns: whether the helper found the new part better.
    private func aLesson() async throws -> Bool {
        let lips = try XCTUnwrap(state.personalLips)
        XCTAssertEqual(notes.lessons, 0, "a lesson began while somebody dictates")
        XCTAssertNil(lips.file)
        let there = files, began = ContinuousClock.now
        notes.isNight = true
        while notes.outcome == nil || state.everydayLips?.isLearning == true, Self.seconds(since: began) < 1_200 {
            try await Task.sleep(for: .milliseconds(200))
            if notes.isGone, state.everydayLips?.isLearning != true { break }
        }
        notes.isNight = false
        XCTAssertEqual(notes.lessons, 1)
        let took = Self.seconds(since: began)
        XCTAssertEqual(files, there, "what taught goes on lying there")
        let parts = (try? FileManager.default.contentsOfDirectory(atPath: lips.root.path)) ?? []
        func say(_ verdict: String, _ result: LipLessonResult) {
            func short(_ x: Double) -> String { String(format: "%.3f", x) }
            self.say("lesson: \(verdict) after \(took) s, \(short(result.taught)) minutes taught and \(short(result.tested)) tested")
            self.say("exam: plain \(short(result.plain)), before \(short(result.before)), after \(short(result.after)), "
                + "with other lips \(short(result.otherPlain)) and \(short(result.otherAfter))")
        }
        switch notes.outcome {
        case let .better(result):
            say("better, kept", result)
            let file = try XCTUnwrap(lips.file, "better, and nothing is worn")
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            return true
        case let .notBetter(result):
            say("not better, thrown away", result)
            XCTAssertNil(lips.file)
            XCTAssertEqual(parts, [LipLessonShelf.name], "nothing of the new part is left")
        case let .tooLittle(minutes, needed):
            self.say("lesson: too little after \(took) s, \(minutes) of \(needed) minutes")
            XCTFail("too little")
        case let .failed(reason):
            self.say("lesson: failed after \(took) s")
            XCTFail("the lesson failed: \(reason)")
        case nil:
            self.say("lesson: no answer after \(took) s")
            XCTFail("the helper ended without an answer")
        }
        return false
    }

    /// The app's own reader has the new part from the next sentence on, or goes on as before.
    private func itIsWorn(_ isBetter: Bool, unseen: [Film], before: Read) async throws {
        let after = await read(unseen)
        say("unseen, by the lips alone: \(before.wrong) of \(before.words) words wrong before, \(after.wrong) after, "
            + "\(after.fewer(than: before)) of \(unseen.count) sentences better and \(before.fewer(than: after)) worse")
        let model = try XCTUnwrap(LipReadingPolicy.LocalModelPath(state.lipReadingConfiguration().developerModelPath))
        let own = OreLipsReader(modelPath: model, personal: state.personalLips)
        let isOpen = await own.begin(DictationSessionID()), isWorn = await own.isPersonal()
        own.rest()
        XCTAssertTrue(isOpen)
        XCTAssertEqual(isWorn, isBetter)
        if isBetter {
            XCTAssertNotEqual(after.sureness, before.sureness, "it reads as before")
            if !isRehearsal { XCTAssertLessThanOrEqual(after.wrong, before.wrong, "unseen sentences are read worse") }
        } else {
            say("nothing new is worn, so this says nothing about a lesson")
            XCTAssertTrue(after.sentences == before.sentences, "nothing was learned, and it reads otherwise")
        }
    }

    private func itIsForgotten(_ plan: Plan, unseen: [Film], before: Read) async throws {
        let there = files
        let one = try XCTUnwrap(state.history.first { there.contains($0.id) })
        state.deleteHistoryEntry(one)
        XCTAssertEqual(files, there.subtracting([one.id]), "with a dictation its numbers go, and no others")
        say("one dictation deleted: \(there.count) files before, \(files.count) after")

        XCTAssertTrue(state.forgetLearnedLips())
        XCTAssertFalse(state.personalLips?.isThere ?? true)
        XCTAssertTrue(files.isEmpty)
        XCTAssertNil(state.lipsMayLearn)
        XCTAssertNil(state.everydayLips)
        let first = Array(unseen.prefix(4)), again = await read(first)
        XCTAssertTrue(again.sentences == Array(before.sentences.prefix(4)), "it doesn't read as if nobody had taught it")
        let looks = notes.looks
        if let take = plan.theirs.first { _ = try await dictate(take) }
        XCTAssertEqual(notes.looks, looks)
        XCTAssertFalse(state.personalLips?.isThere ?? true, "without a new yes nothing is kept")
        say("forgotten: \(files.count) files, nothing worn, and the next dictation leaves nothing")
    }

    // MARK: - The app

    private func open(models: URL, hasReader: Bool = true) async throws {
        harness = try AppHarness()
        harness.defaults.set(true, forKey: "onboardingCompleted")
        try harness.installModel(cloningFrom: models.appending(path: "voice"))
        try harness.installDiarizationModel(cloningFrom: models.appending(path: "speakers"))
        if hasReader {
        let reader = try AppPaths(root: harness.root).models().appending(path: "LipReader/lips.gguf")
        try FileManager.default.createDirectory(at: reader.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: models.appending(path: "lips.gguf"), to: reader)
        }
        harness.recognizer = LocalTranscriber(engine: OreAdapter())
        harness.lipReadingBuildEnabled = true
        harness.screenCameraPermission = .granted
        harness.makeLipCameraOverride = { [stage, notes] in
            LipLessonCamera(LipCameraCapture(cutter: FilmCutter(stage: stage), backend: FilmCamera(stage: stage))) { _, film in
                notes.saw(film)
            }
        }
        harness.activeInputDeviceUIDOverride = { _ in FilmMicrophone.uid }
        harness.makeCaptureOverride = { [stage] directory, failure, samples, memoryLimit, device in
            MicrophoneCapture(
                directory: directory, onFailure: failure, onSamples: samples, onMemoryLimitReached: memoryLimit,
                preferredInputDevice: device, openInput: { _ in FilmMicrophone(stage: stage) }
            )
        }
        state = harness.makeState()
        await state.refreshModelState()
        for _ in 0..<12_000 where !state.isEngineReady || state.diarizationModelDirectory == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard state.isEngineReady else { throw LabError("the engine never became ready") }
        guard state.diarizationModelDirectory != nil else { throw LabError("the model for voices never became ready") }
    }

    /// The lesson step by step as in the app, without its page, and then "Read my lips".
    private func learnVoice(from sound: [Float]) async throws {
        let gate = state.voiceLockGate, models = try XCTUnwrap(state.diarizationModelDirectory)
        var taught: VoiceLockProfile?, read: [Float] = [], rest = sound[...], piece = VoiceLockLessonPiece(), done: VoiceLockProfile?
        while done == nil, rest.count >= Int(piece.seconds * 16_000) {
            let chunk = Array(rest.prefix(Int(piece.seconds * 16_000))), stats = VoiceLockGate.analyzeAudio(samples: chunk)
            if let rejection = gate.diagnoseEnrollmentCandidate(stats: stats) {
                if rejection == .tooShort, piece.isKeptWithTooLittleVoice() { continue }
                rest = rest.dropFirst(chunk.count)
                piece.beginAnew()
                continue
            }
            rest = rest.dropFirst(chunk.count)
            piece.beginAnew()
            guard let embedding = await state.speakerDiarizer.voiceEmbedding(samples: chunk, modelDirectory: models),
                  case var .success(updated) = gate.enrollChecked(
                      profile: taught, embedding: embedding, stats: stats.readAloud(seconds: Double(chunk.count) / 16_000),
                      activeDeviceUID: FilmMicrophone.uid
                  ) else { continue }
            read += chunk
            taught = updated
            guard updated.isReady(requiredSeconds: gate.requiredEnrolledSeconds) else { continue }
            if let heard = await state.speakerDiarizer.speakerConditioning(samples: read, profile: updated, modelDirectory: models),
               let own = LipVoiceMatchGate.VoiceLikeness(fddt: heard.fddt),
               let likeness = LipVoiceMatchGate.SeeingLockRule.enrollmentSelfLikeness(from: own) {
                updated.enrollmentSelfLikeness = likeness
            }
            done = updated
        }
        guard let done else { throw LabError("Voice Lock never learned the voice") }
        XCTAssertTrue(state.saveVoice(done))
        state.voiceLockEnabled = true
        XCTAssertTrue(state.isVoiceLockActive)
        state.lipsWereAskedFor = true
        state.readsMyLips = true
        XCTAssertTrue(state.isOn(.lips))
        XCTAssertNotNil(state.lipReadingSource(), "the camera would stay shut")
        say("Voice Lock knows the voice after \(read.count / 16_000) s of it")
    }

    // MARK: - One dictation

    private struct Told {
        var isKept = false, isRefused = false
        var wrong = 0, words = 0, pictures = 0, seen = 0
        var asked = false, margin: Double?, seconds = 0.0, waited = 0.0

        var line: String {
            let margin = margin.map { String(format: "%.2f over blind", $0) } ?? (asked ? "no answer" : "not looked at")
            return "\(String(format: "%.1f", seconds)) s, \(wrong) of \(words) words wrong\(isRefused ? ", voice refused" : ""), "
                + "face in \(seen) of \(pictures) pictures, \(margin), \(isKept ? "kept" : "nothing kept") after \(String(format: "%.1f", waited)) s"
        }
    }

    /// Real time: the key goes up a quarter of a second after the last sound.
    /// - Parameter withAKnownMouth: the app forgets a mouth after two takes in which it said something else. Here it is known
    ///   again before the next one, or only the first of somebody else's faces would ever be looked at.
    private func dictate(_ take: Plan.Take, withAKnownMouth: Bool = true) async throws -> Told {
        let sound = try Self.floats(folder.appending(path: try XCTUnwrap(take.sound)))
        stage.set(sound: try Self.at48(sound + Self.room), scene: try await scene(of: take))
        defer { stage.set(sound: [], scene: .nobody) }
        let known = Set(state.history.map(\.id)), lay = files, clock = ContinuousClock()
        notes.beginTake()
        try await Task.sleep(for: .milliseconds(300))
        if withAKnownMouth, !state.knowsYourMouth {
            timesForgotten += 1
            state.knowsYourMouth = true
        }
        harness.monitor.onPress?()
        let pressed = clock.now
        while !stage.isOver, pressed.duration(to: clock.now) < .seconds(30) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(stage.isOver, "the microphone never opened")
        harness.monitor.onRelease?()
        let released = clock.now
        try await Task.sleep(for: .milliseconds(20))
        while state.dictationState != .idle, released.duration(to: clock.now) < .seconds(60) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.dictationState, .idle)
        if state.waitingWords != nil { state.keepWaitingWordsForLater() }
        // A film is looked at once the app has time, and one that nobody looks at waits for its words for two seconds.
        let idle = clock.now
        while idle.duration(to: clock.now) < .seconds(notes.isLooking ? 60 : 4) {
            if files != lay { break }
            if let answered = notes.answered, answered.duration(to: clock.now) > .milliseconds(700) { break }
            if state.everydayLips == nil, idle.duration(to: clock.now) > .seconds(1) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        var told = Told()
        told.waited = released.duration(to: clock.now) / .seconds(1)
        told.seconds = Double(sound.count) / 16_000
        (told.pictures, told.seen) = notes.pictures
        (told.asked, told.margin) = (notes.answered != nil || notes.isLooking, notes.margin)
        let entry = state.history.first { !known.contains($0.id) }
        told.isRefused = entry?.isVoiceRefused == true || entry?.isOtherVoice == true
        told.isKept = entry.map { files.contains($0.id) } ?? false
        XCTAssertTrue(files.subtracting(lay).isSubset(of: Set([entry?.id].compactMap(\.self))), "a file without its dictation")
        let said = Self.words(take.said ?? "")
        (told.wrong, told.words) = (Self.wrong(said, Self.words(entry?.text ?? "")), said.count)
        return told
    }

    /// The dictations whose numbers lie there.
    private var files: Set<UUID> {
        guard let folder = state.personalLips?.root.appending(path: LipLessonShelf.name) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Set(names.filter { $0.pathExtension == "eyes" }.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
    }

    private var minutes: String {
        String(format: "%.2f", state.personalLips.map { LipLessonShelf(in: $0.root).minutes().all } ?? 0)
    }

    private func scene(of take: Plan.Take) async throws -> FilmStage.Scene {
        if let name = take.film { return .film(try await FilmStage.pictures(of: folder.appending(path: name))) }
        guard let name = take.cuts else { return .nobody }
        return .cuts(lip: try Data(contentsOf: folder.appending(path: name + ".lip")), face: try Data(contentsOf: folder.appending(path: name + ".face")))
    }

    // MARK: - The lips alone

    private struct Film {
        let crops: LipCropSequence
        let said: [String]
    }

    private struct Read {
        var sentences: [String] = [], sureness: [Double] = [], wrongs: [Int] = [], words = 0
        var wrong: Int { wrongs.reduce(0, +) }
        func fewer(than other: Read) -> Int { zip(wrongs, other.wrongs).count { $0 < $1 } }
    }

    /// The pictures of sentences that nobody dictated, as the camera of a dictation has them.
    private func films(of takes: [Plan.Take]) async throws -> [Film] {
        var films: [Film] = []
        for take in takes {
            let snapshot = try await Self.cut(try await scene(of: take))
            let seconds = snapshot.audioEndTimestamp - snapshot.audioStartTimestamp
            guard let film = LipLessonFilm(snapshot, lasting: seconds, words: []) else { continue }
            films.append(Film(crops: film.crops, said: Self.words(take.said ?? "")))
        }
        say("unseen: the mouth is there in \(films.count) of \(takes.count) sentences")
        XCTAssertFalse(films.isEmpty)
        return films
    }

    private nonisolated static func cut(_ scene: FilmStage.Scene) async throws -> LipCutTakeSnapshot {
        let stage = FilmStage()
        stage.set(sound: [], scene: scene)
        stage.begin(at: 50)
        let cutter = FilmCutter(stage: stage), count = scene.count
        let cuts = (0..<count).map { n in
            autoreleasepool { cutter.cutLips(in: scene.picture(n), timestampSeconds: 50 + (Double(n) + 0.01) / scene.rate) }
        }
        return LipCutTakeSnapshot(
            cameraUID: FilmCamera.uid, audioStartTimestamp: 50, audioEndTimestamp: 50 + Double(count) / scene.rate, cuts: cuts
        )
    }

    /// By the reader that the app itself has.
    private func read(_ films: [Film]) async -> Read {
        var read = Read()
        guard let model = LipReadingPolicy.LocalModelPath(state.lipReadingConfiguration().developerModelPath) else { return read }
        let reader = state.resolvedLipJoiner(for: model)
        for film in films {
            let told = await reader.look(LipLookRequest(crops: film.crops, sessionID: DictationSessionID(), deadline: .seconds(120)))
            XCTAssertNotNil(told, "the lips weren't read")
            read.sentences.append(told?.sentence ?? "")
            read.sureness.append(told?.sureness ?? 0)
            read.wrongs.append(Self.wrong(film.said, Self.words(told?.sentence ?? "")))
            read.words += film.said.count
        }
        return read
    }

    // MARK: - Counting

    /// At once, and not when a page of it is full.
    private func say(_ line: String) { FileHandle.standardOutput.write(Data("LIPS \(line)\n".utf8)) }

    private static func seconds(since began: ContinuousClock.Instant) -> Int { Int(began.duration(to: .now) / .seconds(1)) }

    private static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(["'"]).inverted).filter { !$0.isEmpty }
    }

    /// Words that are missing, too many or others.
    private static func wrong(_ said: [String], _ got: [String]) -> Int {
        var row = Array(0...got.count)
        for (i, a) in said.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for (j, b) in got.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, corner + (a == b ? 0 : 1))
                corner = above
            }
        }
        return row[got.count]
    }

    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private static func load() -> Int {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) > 0 ? Int(loads[0]) : -1
    }

    // MARK: - Files

    private static func floats(_ url: URL) throws -> [Float] {
        try Data(contentsOf: url).withUnsafeBytes { raw in
            (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: 4 * $0, as: Float.self) }
        }
    }

    /// The room after the last word, before the key goes up.
    private static let room: [Float] = (0..<7_200).map { 0.0003 * sin(Float($0 * $0 % 9_973)) }

    private static func at48(_ samples: [Float]) throws -> [Float] {
        let from = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let to = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let converter = try XCTUnwrap(AVAudioConverter(from: from, to: to))
        let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(samples.count))!
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(samples.count * 3 + 512))!
        nonisolated(unsafe) var given: AVAudioPCMBuffer? = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            defer { given = nil }
            status.pointee = given == nil ? .endOfStream : .haveData
            return given
        }
        if let failure { throw failure }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

// MARK: - What was noticed

private final class Notes: @unchecked Sendable {
    private let lock = NSLock()
    private var _looks = 0, _isLooking = false, _answered: ContinuousClock.Instant?, _margin: Double?
    private var _pictures = 0, _seen = 0
    private var _isNight = false, _lessons = 0, _isGone = false, _outcome: LipLessonOutcome?

    /// How often the reader was asked whether the lips said the words.
    var looks: Int { lock.withLock { _looks } }
    var isLooking: Bool { lock.withLock { _isLooking } }
    var answered: ContinuousClock.Instant? { lock.withLock { _answered } }
    var margin: Double? { lock.withLock { _margin } }
    var pictures: (Int, Int) { lock.withLock { (_pictures, _seen) } }
    var isNight: Bool { get { lock.withLock { _isNight } } set { lock.withLock { _isNight = newValue } } }
    var lessons: Int { lock.withLock { _lessons } }
    var isGone: Bool { lock.withLock { _isGone } }
    var outcome: LipLessonOutcome? { lock.withLock { _outcome } }

    func beginTake() {
        lock.withLock {
            (_isLooking, _answered, _margin) = (false, nil, nil)
            (_pictures, _seen) = (0, 0)
        }
    }
    func isAsked() { lock.withLock { _looks += 1; _isLooking = true } }
    func isAnswered(_ margin: Double?) { lock.withLock { (_isLooking, _answered, _margin) = (false, .now, margin) } }
    func saw(_ film: LipCutTakeSnapshot) { lock.withLock { (_pictures, _seen) = (film.cuts.count, film.seenCount) } }
    func lessonBegan() { lock.withLock { _lessons += 1 } }
    func heard(_ news: HelperNews<LipLessonMessage>) {
        lock.withLock {
            switch news {
            case let .said(.done(outcome)): _outcome = outcome
            case .said: break
            case .gone: _isGone = true
            }
        }
    }
}

/// The app's own run of the helper, and what it says.
@MainActor
private final class Overheard: LessonRun {
    let news: AsyncStream<HelperNews<LipLessonMessage>>
    private let run: any LessonRun<LipLessonMessage>

    init(_ run: any LessonRun<LipLessonMessage>, by notes: Notes) {
        self.run = run
        notes.lessonBegan()
        let (news, teller) = AsyncStream.makeStream(of: HelperNews<LipLessonMessage>.self), said = run.news
        self.news = news
        Task {
            for await one in said {
                notes.heard(one)
                teller.yield(one)
            }
            teller.finish()
        }
    }

    func pause() { run.pause() }
    func goOn() { run.goOn() }
    func end() { run.end() }
}

// MARK: - What is played

/// The sound and the pictures of the dictation that comes next, and when its first sample was heard.
private final class FilmStage: @unchecked Sendable {
    enum Scene: @unchecked Sendable {
        case nobody
        /// Whole pictures, for the app's own face finder.
        case film([CVPixelBuffer])
        /// What a face finder made of a film before: 96 x 96 bytes of the mouth and of the face, 25 times a second.
        case cuts(lip: Data, face: Data)

        var rate: Double { if case .film = self { 30 } else { LipCropSequence.targetFPS } }

        var count: Int {
            switch self {
            case .nobody: Int(12 * rate)
            case let .film(pictures): pictures.count
            case let .cuts(lip, face): min(lip.count, face.count) / LipCutFrame.pixelsPerCrop
            }
        }

        /// Ready cuts have no picture any more. A grey one goes through the camera for them, never the same twice.
        func picture(_ n: Int) -> CVPixelBuffer {
            if case let .film(pictures) = self { return pictures[n] }
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &made)
            let picture = made!
            CVPixelBufferLockBaseAddress(picture, [])
            memset(CVPixelBufferGetBaseAddress(picture)!, Int32(40 + n % 64), CVPixelBufferGetDataSize(picture))
            CVPixelBufferUnlockBaseAddress(picture, [])
            return picture
        }
    }

    private let lock = NSLock()
    private var _sound: [Float] = [], _scene = Scene.nobody, _began: Double?, _isOver = false

    func set(sound: [Float], scene: Scene) { lock.withLock { (_sound, _scene, _began, _isOver) = (sound, scene, nil, false) } }
    var sound: [Float] { lock.withLock { _sound } }
    var scene: Scene { lock.withLock { _scene } }
    var began: Double? { lock.withLock { _began } }
    var isOver: Bool { lock.withLock { _isOver } }
    func begin(at time: Double = LipMonotonicClock.seconds()) { lock.withLock { if _began == nil { _began = time } } }
    func end() { lock.withLock { _isOver = true } }

    static func pictures(of url: URL) async throws -> [CVPixelBuffer] {
        let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw LabError("a film without pictures") }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        reader.startReading()
        var pictures: [CVPixelBuffer] = []
        while let next = output.copyNextSampleBuffer() {
            if let picture = CMSampleBufferGetImageBuffer(next) { pictures.append(picture) }
        }
        return pictures
    }
}

/// One microphone, 10 ms at a time and in real time. After the end the room goes on.
private final class FilmMicrophone: CaptureInput, @unchecked Sendable {
    static let uid = "BuiltInMicrophoneDevice"
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let kind = MicrophoneKind.builtIn
    let handlerMayFollowStart = true
    private let stage: FilmStage
    private let lock = NSLock()
    private var handler: CaptureHandler?
    private var isRunning = false

    init(stage: FilmStage) { self.stage = stage }

    func install(_ handler: @escaping CaptureHandler, onLost _: @escaping @Sendable () -> Void) { lock.withLock { self.handler = handler } }

    func start() throws {
        lock.withLock { isRunning = true }
        let thread = Thread { [self] in play() }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() { lock.withLock { isRunning = false } }

    private func play() {
        let sound = stage.sound, step = 480, room = 19_200
        guard sound.count > room else { return }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(step))!
        buffer.frameLength = AVAudioFrameCount(step)
        let into = buffer.floatChannelData![0]
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        let cycle = UInt64(10_000_000 * UInt64(base.denom) / UInt64(base.numer)), began = mach_absolute_time()
        var n = 0
        while let handler = lock.withLock({ isRunning ? handler ?? { _, _ in } : nil }) {
            for i in 0..<step {
                let at = n * step + i
                into[i] = sound[at < sound.count ? at : sound.count - room + (at - sound.count) % room]
            }
            if n == 0 { stage.begin() }
            // A buffer comes when its last sample was heard.
            mach_wait_until(began + UInt64(n + 1) * cycle)
            handler(buffer, AVAudioTime(hostTime: began + UInt64(n) * cycle, sampleTime: AVAudioFramePosition(n * step), atRate: 48_000))
            n += 1
            if n * step > sound.count + 12_000 { stage.end() }
        }
    }
}

/// A camera that is open at once and sees the film.
private struct FilmCamera: LipCameraHardwareBackend {
    static let uid = "played-camera"
    let stage: FilmStage

    func isAuthorized() -> Bool { true }

    func startSession(
        delegate: any AVCaptureVideoDataOutputSampleBufferDelegate, queue: DispatchQueue, isWanted _: () -> Bool
    ) -> (cameraUID: String, stop: @Sendable () -> Void)? {
        guard let camera = delegate as? LipCameraCapture.FrameDelegate else { return nil }
        nonisolated(unsafe) let eye = camera
        let stopped = Flag(), stage = self.stage
        let scene = stage.scene
        let thread = Thread {
            while stage.began == nil { if stopped.isSet { return }; Thread.sleep(forTimeInterval: 0.002) }
            let began = stage.began!
            for n in 0..<scene.count {
                let at = began + (Double(n) + 0.01) / scene.rate, wait = at - LipMonotonicClock.seconds()
                if stopped.isSet { return }
                // A camera drops what nobody takes in time.
                if wait > 0 { Thread.sleep(forTimeInterval: wait) } else if wait < -0.2 { continue }
                nonisolated(unsafe) let shown = scene.picture(n)
                queue.sync { eye.processPixelBuffer(shown, timestampSeconds: at) }
            }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
        return (Self.uid, { stopped.set() })
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}

/// The app's own face finder, and for ready cuts whatever it would have made of their pictures.
private final class FilmCutter: LipPixelBufferCutting, @unchecked Sendable {
    private let stage: FilmStage
    private let finder = LiveVisionFaceFinder()

    init(stage: FilmStage) { self.stage = stage }

    func resetTake() { finder.resetTake() }

    func cutLips(in picture: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
        let scene = stage.scene
        guard case let .cuts(lip, face) = scene, let began = stage.began else {
            return finder.cutLips(in: picture, timestampSeconds: timestampSeconds)
        }
        let n = Int((timestampSeconds - began) * scene.rate), size = LipCutFrame.pixelsPerCrop
        guard 0..<scene.count ~= n else { return .unseen(at: timestampSeconds) }
        func one(_ all: Data) -> [UInt8] { [UInt8](all.dropFirst(n * size).prefix(size)) }
        return LipCutFrame(timestampSeconds: timestampSeconds, lip: one(lip), face: one(face), faceSeen: true)
    }
}

// MARK: - A trial, not for main: the downloaded files together

extension EverydayLipsFilmTests {
    private struct Sentences: Decodable {
        /// 16,000 a second: what teaches Voice Lock, and somebody else.
        let voice, other: String
        let takes: [Plan.Take]
    }

    /// The click on "Read my lips" fetches all three files from their public addresses, and they work together in the
    /// app's own hands: its face finder, its lip reader, Voice Lock and the English model.
    func testTheDownloadedLayersHearAndSee() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let place = env["SEES_FILM"], let models = env["LIPS_FILM_MODELS"] else { throw XCTSkip("only in the trial") }
        folder = URL(fileURLWithPath: place, isDirectory: true)
        let plan = try JSONDecoder().decode(Sentences.self, from: Data(contentsOf: folder.appending(path: "sees.json")))
        try await open(models: URL(fileURLWithPath: models, isDirectory: true), hasReader: false)
        let app = state!

        app.secondEars.memory = 16 << 30
        app.voicePack.isMacBook = true
        app.voicePack.open(VoicePackStore(modelsRoot: try AppPaths(root: harness.root).models(), memory: 16 << 30))
        await app.voicePack.refresh()
        XCTAssertEqual(app.voicePack.comesAlongWithTheLips, [.seeingLayers])
        let clicked = ContinuousClock.now
        _ = app.turnOnLips()
        say("the click asks for \(app.voicePack.asked.count) downloads")
        while app.voicePack.readyFiles[.seeingLayers] == nil || !app.voicePack.asked.isEmpty, Self.seconds(since: clicked) < 1_200 {
            try await Task.sleep(for: .milliseconds(100))
        }
        let layers = try XCTUnwrap(app.installedSeeingLayers, "it never came")
        let bytes = try FileManager.default.attributesOfItem(atPath: layers)[.size] as? Int
        XCTAssertEqual(bytes, 11_611_136)
        say("all three files are here after \(Self.seconds(since: clicked)) s")

        try await learnVoice(from: try Self.floats(folder.appending(path: plan.voice)))
        app.prepareSecondEars()
        for _ in 0..<1_200 where !app.secondEars.hearsVoicesInEnglish { try await Task.sleep(for: .milliseconds(100)) }
        let person: @Sendable ([Float]) async -> SpeakerConditioning? = { samples in
            await app.voice(in: samples).flatMap { SpeakerConditioning($0) }
        }
        let hear = try XCTUnwrap(app.secondEars.sureEnglish), follow = try XCTUnwrap(app.secondEars.englishFollowing(person))
        let see = try XCTUnwrap(app.secondEars.englishSeeing(with: URL(fileURLWithPath: layers), person))
        let model = try XCTUnwrap(LipReadingPolicy.LocalModelPath(app.lipReadingConfiguration().developerModelPath))
        let reader = app.resolvedLipJoiner(for: model), other = try Self.floats(folder.appending(path: plan.other))

        var count = [String: Int](), all = 0, films = 0, before: LipSight?, slowest = 0, from = 0
        for (number, take) in plan.takes.enumerated() {
            let own = try Self.floats(folder.appending(path: try XCTUnwrap(take.sound))), seconds = Double(own.count) / 16_000
            let snapshot = try await Self.cut(try await scene(of: take))
            guard let film = LipLessonFilm(snapshot, lasting: seconds, words: []) else { say("\(number + 1): no face"); continue }
            let told = await reader.look(LipLookRequest(crops: film.crops, sessionID: DictationSessionID(), deadline: .seconds(120)))
            let raw = await told?.sight?()
            guard let raw, let sight = raw.beside(soundLasting: seconds, startingLate: film.crops.firstFrameTimestamp - 50) else {
                XCTFail("\(number + 1): the lips weren't read")
                continue
            }
            films += 1
            // The person whispers, and somebody else talks twice as loud beside them.
            let whispered = try Self.floats(folder.appending(path: "\(number).whisper"))
            let theirs = Array(other[from..<from + own.count])
            from += own.count
            func power(_ x: [Float]) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot() }
            let gain = 2 * power(whispered) / max(power(theirs), 1e-6), both = zip(whispered, theirs).map { ($0 + gain * $1) * 0.3 }

            let said = Self.words(await hear(own)?.map(\.text).joined(separator: " ") ?? "")
            let first = await hear(both)?.map(\.text).joined(separator: " ") ?? ""
            let led = await follow(first, both)
            let began = ContinuousClock.now
            let seen = await see(first, sight, both)
            slowest = max(slowest, Int(began.duration(to: .now) / .milliseconds(1)))
            XCTAssertNotNil(seen, "\(number + 1): the engine refused the file")
            var wrong = [("alone", first), ("with the voice", led ?? ""), ("with the lips", seen ?? "")]
            if let before, let strange = before.beside(soundLasting: seconds, startingLate: 0) {
                wrong.append(("with lips that say something else", await see(first, strange, both) ?? ""))
            }
            let counted = wrong.map { ($0.0, Self.wrong(said, Self.words($0.1))) }
            for (name, n) in counted { count[name, default: 0] += n }
            all += said.count
            say("\(number + 1): \(String(format: "%.1f", seconds)) s, \(said.count) words, wrong " + counted.map { "\($0.0) \($0.1)" }.joined(separator: ", "))
            if before == nil {
                let foreign = LipSight(rows: sight.rows, seen: sight.seen, reader: sight.reader &+ 1)
                let refused = await see(first, foreign, both)
                XCTAssertNil(refused, "another lip reader's numbers were taken")
            }
            before = raw
        }
        say("\(films) of \(plan.takes.count) films, \(all) words, wrong: " + count.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        say("slowest with the lips \(slowest) ms, \(Int(Self.footprint())) MB")
        XCTAssertGreaterThanOrEqual(4 * films, 3 * plan.takes.count)
        // Fixed before the run: their own lips have to beat the voice alone, and lips that say something else.
        XCTAssertLessThan(count["with the lips"] ?? .max, count["with the voice"] ?? 0)
        XCTAssertLessThan(count["with the lips"] ?? .max, count["with lips that say something else"] ?? 0)
        app.secondEars.rest()
    }
}

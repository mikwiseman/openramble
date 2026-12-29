@testable import DictationCore
@testable import LocalASR
import XCTest

/// The second recognizer writes an English dictation.
/// Every sentence is invented.
@MainActor
final class LeadingEnglishAppTests: XCTestCase {
    private var harness: AppHarness!
    private let ear = WritingEar()
    private let recognizer = EnglishRecognizer()

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    private func started() async throws -> AppState {
        #if !arch(arm64)
        throw XCTSkip("only Apple silicon is fast enough for a second one")
        #else
        // Of the right length and empty inside, so it takes no room on the disk.
        let folder = CohereSecondEar.folder(inModels: try AppPaths(root: harness.root).models())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = CohereSecondEar.published[0], url = folder.appending(path: file.path)
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(file.byteCount))
        try handle.close()

        try harness.installModelMarker()
        await harness.capture.setBufferedSamples([Float](repeating: 0.1, count: 64_000))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let state = harness.makeState()
        state.secondEars.memory = 24 << 30
        state.secondEars.limit = .seconds(20)
        state.secondEars.makeEar = { [ear] _, _ in ear }
        state.voiceLockEnabled = true
        recognizer.voices.withLock { $0 = state.takeVoice }
        try await waitUntil { state.isEngineReady }
        await state.refreshModelState()
        return state
        #endif
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", line: line)
    }

    /// The sound is looked at in the background, behind everything else the Mac does. On a busy one that takes seconds.
    private func theOfferIsDecided(_ state: AppState) async {
        await state.voiceOfferTask?.value
        XCTAssertNil(state.voiceOfferTask)
    }

    private func dictate(_ state: AppState) async throws -> String? {
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        return await harness.inserter.insertedTexts.last
    }

    private let clean = "We should call the printer tomorrow, and ask about the paper."
    private let today = "We should call the printer tomorrow and ask about the paper"

    func testItWritesAnEnglishDictation() async throws {
        let state = try await started()
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, clean)
        XCTAssertEqual(ear.asked, ["clean"])
        XCTAssertEqual(state.history.first?.text, clean)
    }

    /// Nobody has to know that a whisper can be taught: the first one says so, once.
    func testTheFirstWhisperOffersTheLessonOnce() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(60))
        harness.overlayOverride = overlay
        let state = try await started()
        state.voiceLockEnabled = false
        state.isOverFullScreenTalk = { false }
        var now = Date(timeIntervalSince1970: 1_798_272_000)
        state.voiceOfferClock = { now }
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 60, mixed: 0) }
        XCTAssertTrue(state.writesEnglish)
        XCTAssertTrue(state.isDiarizationModelAvailable)

        // An ordinary voice says nothing.
        await harness.capture.setBufferedSamples(Self.sound(whispered: false))
        _ = try await dictate(state)
        await theOfferIsDecided(state)
        XCTAssertNil(overlay.shownTake.voiceOffer)

        // Without the speaker model the lesson can't begin, and the one offer waits.
        await harness.capture.setBufferedSamples(Self.sound(whispered: true))
        _ = try await dictate(state)
        await theOfferIsDecided(state)
        XCTAssertEqual(state.voiceOfferState.firstWhisper.shownCount, 0)
        try harness.installDiarizationModelMarker()
        await state.refreshModelState()
        XCTAssertTrue(state.diarizationModelState.isReady)

        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, clean)
        try await waitUntil { overlay.shownTake.voiceOffer?.kind == .firstWhisper }
        XCTAssertEqual(state.voiceOfferState.firstWhisper.shownCount, 1)
        overlay.shownTake.triggerVoiceOfferAction()
        XCTAssertNil(state.pendingVoiceLockExtraMark, "the voice comes first")

        now += 30 * 86_400
        _ = try await dictate(state)
        await theOfferIsDecided(state)
        XCTAssertNil(overlay.shownTake.voiceOffer)
        XCTAssertEqual(state.voiceOfferState.firstWhisper.shownCount, 1)
    }

    /// At a desk a whisper stands only a little over the hiss. One of those may be a fan,
    /// two are a whisper. The worst a mistake can do is this one question: every sentence
    /// is written as it was heard.
    func testASoftWhisperOffersTheLessonTheSecondTimeAndChangesNoWord() async throws {
        let overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(60))
        harness.overlayOverride = overlay
        let state = try await started()
        state.voiceLockEnabled = false
        state.isOverFullScreenTalk = { false }
        var now = Date(timeIntervalSince1970: 1_798_272_000)
        state.voiceOfferClock = { now }
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 60, mixed: 0) }
        try harness.installDiarizationModelMarker()
        await state.refreshModelState()
        XCTAssertTrue(state.diarizationModelState.isReady)
        let soft = Self.sound(whispered: true, hiss: 0.02), aloud = Self.sound(whispered: false, hiss: 0.02)
        XCTAssertEqual(VoiceOfferSignal.whisperSign(samples: soft), .possible)
        XCTAssertEqual(VoiceOfferSignal.whisperSign(samples: aloud), .spoken)

        /// Dictates `sound` and says how often the lesson has been offered since the start.
        func offers(after sound: [Float]) async throws -> Int {
            await harness.capture.setBufferedSamples(sound)
            let inserted = try await dictate(state)
            XCTAssertEqual(inserted, clean)
            XCTAssertEqual(state.history.first?.text, clean)
            await theOfferIsDecided(state)
            now += 60
            return state.voiceOfferState.firstWhisper.shownCount
        }
        for sound in [soft, aloud, soft, aloud] {
            let shown = try await offers(after: sound)
            XCTAssertEqual(shown, 0)
        }
        var shown = try await offers(after: soft)
        XCTAssertEqual(shown, 0)
        now += 3_600
        shown = try await offers(after: soft)
        XCTAssertEqual(shown, 0, "the last one was more than an hour ago")
        shown = try await offers(after: soft)
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(overlay.shownTake.voiceOffer?.kind, .firstWhisper)
        now += 30 * 86_400
        for sound in [soft, soft, soft] {
            shown = try await offers(after: sound)
            XCTAssertEqual(shown, 1, "it is asked once, ever")
        }
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written, Array(repeating: clean, count: 10))
    }

    /// Four seconds of syllables: breath alone, or a hum with overtones, over a hiss.
    private static func sound(whispered: Bool, hiss: Float = 0.0005) -> [Float] {
        var seed: UInt32 = 1, before: Float = 0
        return (0..<64_000).map { index in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let white = Float(seed >> 8) / Float(1 << 23) - 1
            defer { before = white }
            let time = Double(index) / 16_000, beat = time.truncatingRemainder(dividingBy: 0.4)
            guard beat < 0.25 else { return hiss * white }
            let swell = Float(sin(.pi * beat / 0.25))
            if whispered { return 0.08 * swell * (white - 0.65 * before) }
            return 0.2 * swell * Float((1...3).reduce(0) { $0 + sin(2 * .pi * 150 * Double($1) * time) / Double($1) })
        }
    }

    func testAStrangersWordsStayOut() async throws {
        ear.overheard = " Has anybody seen where the bus to the station stops?"
        let state = try await started()
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, clean)
        XCTAssertEqual(ear.asked, ["clean"])
    }

    /// Only where its lesson is there and somebody else is the loudest, only with
    /// Voice Lock, and only once a few dictations sounded like the person's sample.
    func testItListensForThePersonOnceItHasLearnedTo() async throws {
        let state = try await started()
        let sample = VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: 256), enrolledSeconds: 60, sampleCount: 1, enrolledDeviceUID: nil
        )
        state.voiceLockProfiles = [VoiceLockProfileStore.deviceKey(for: nil): sample]
        ear.hearsVoices = true
        recognizer.likeness.withLock { $0 = 0.1 }
        _ = try await dictate(state)
        XCTAssertEqual(ear.asked, ["clean"], "the sample may not fit him")
        recognizer.likeness.withLock { $0 = 0.7 }
        for _ in 0..<3 { _ = try await dictate(state) }
        recognizer.likeness.withLock { $0 = 0.1 }
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, clean)
        state.voiceLockEnabled = false
        _ = try await dictate(state)
        XCTAssertEqual(Array(ear.asked.dropFirst(4)), ["clean for him", "clean"])
    }

    func testHistoryRetryFlagDoesNotPreventTheSampleFromProvingItself() async throws {
        let state = try await started()
        let sample = VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: 256), enrolledSeconds: 60, sampleCount: 1, enrolledDeviceUID: nil
        )
        state.voiceLockProfiles = [VoiceLockProfileStore.deviceKey(for: nil): sample]
        ear.hearsVoices = true
        for _ in 0..<3 { _ = try await dictate(state) }
        XCTAssertNil(harness.defaults.object(forKey: AppState.usualVoicesKey), "usualVoices must live in a 0600 file, not UserDefaults")
        let voices = try XCTUnwrap(state.usualVoicesStore).load()
        XCTAssertTrue(voices.values.contains { $0.isProven(for: sample.updatedAt) })
        XCTAssertNotNil(state.history.first?.voiceLockDeviceKey)
        recognizer.likeness.withLock { $0 = 0.1 }
        _ = try await dictate(state)
        XCTAssertEqual(ear.asked.last, "clean for him")
    }

    func testLaterVoiceAndInputCannotReplaceTheTakeBeingInserted() async throws {
        let device = EnglishRecognizer.Held("desk")
        harness.activeInputDeviceUIDOverride = { _ in device.withLock { $0 } }
        let state = try await started()
        let sample = VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: 256), enrolledSeconds: 60, sampleCount: 1, enrolledDeviceUID: "desk"
        )
        state.voiceLockProfiles = ["desk": sample]
        ear.hearsVoices = true
        let other = SpeakerConditioning(
            ownerEmbedding: sample.embedding,
            fddt: Array(repeating: [0.1, 0.1, -0.5, 1] as [Float], count: 51).flatMap { $0 }
        )
        for _ in 0..<3 {
            device.withLock { $0 = "desk" }
            await harness.inserter.holdInsertions()
            harness.monitor.onPress?()
            try await waitUntil { state.dictationState == .listening }
            harness.monitor.onRelease?()
            try await waitUntil { state.dictationState == .inserting }
            device.withLock { $0 = "headset" }
            state.takeVoice.keep(other, for: [Float](repeating: 0.1, count: 64_000))
            await harness.inserter.releaseInsertions()
            try await waitUntil { state.dictationState == .idle }
        }
        XCTAssertNil(harness.defaults.object(forKey: AppState.usualVoicesKey), "usualVoices must live in a 0600 file, not UserDefaults")
        let voices = try XCTUnwrap(state.usualVoicesStore).load()
        XCTAssertEqual(voices["desk"]?.isProven(for: sample.updatedAt), true)
        XCTAssertNil(voices["headset"])
    }

    /// Only for whoever tries it, and only for a whisper that was taught.
    func testItWritesAWhisperInAnotherLanguageForWhoeverTriesIt() async throws {
        let state = try await started()
        harness.keyboardLanguages = KeyboardLanguages(current: "it", enabled: ["en", "it"], preferred: ["it-IT"])
        ear.hearsVoices = true
        let mark = [Float](repeating: 1 / 16, count: 256), now = Date()
        let spoken = VoiceLockProfile(embedding: mark, enrolledSeconds: 60, sampleCount: 1, enrolledDeviceUID: nil)
        let whispered = spoken.withMark(
            VoiceLockPrototype(
                slot: .whispered, embedding: mark, voicedSeconds: 12, rmsDBFS: -38, immutable: false, updatedAt: now
            ), now: now
        )
        func teach(_ profile: VoiceLockProfile) {
            state.voiceLockProfiles = [VoiceLockProfileStore.deviceKey(for: nil): profile]
            state.voiceLockProfile = profile
        }
        teach(whispered)
        XCTAssertTrue(state.hasWhisperedVoiceMark)
        XCTAssertNil(state.secondEarSource()?.tongue)
        state.early = EarlyAccess(isOn: true, choices: [Experiment.otherWhispers.id: true])
        let tongue = try XCTUnwrap(state.secondEarSource()?.tongue)
        XCTAssertEqual(tongue.personal, ["en", "it"])
        let samples = [Float](repeating: 0.1, count: 32_000)
        let known = LeadingEarSource.Voice(mark: mark, lock: Array(repeating: [0.5, 0.5, 0, 1], count: 25).flatMap(\.self))
        let heard = await tongue.read(samples, "domani arrivo", known, "it")
        XCTAssertEqual(heard, "Domani arrivo un po' più tardi.")
        // Without the person everybody's words would pass for theirs.
        let nobody = await tongue.read(samples, "domani arrivo", LeadingEarSource.Voice(mark: [], lock: []), nil)
        XCTAssertNil(nobody)
        XCTAssertEqual(ear.asked, ["it for him"])
        ear.hearsVoices = false
        XCTAssertNil(state.secondEarSource()?.tongue, "it would write everybody down")
        ear.hearsVoices = true
        teach(spoken)
        XCTAssertNil(state.secondEarSource()?.tongue)
    }

    func testItCanBeSwitchedOff() async throws {
        let state = try await started()
        XCTAssertNotNil(state.secondEarSource()?.leadingEnglish)
        harness.defaults.set(false, forKey: AppState.secondEarWritesEnglishKey)
        XCTAssertNil(state.secondEarSource()?.leadingEnglish)
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, today)
        XCTAssertEqual(ear.asked, ["plain"])
    }
}

private final class WritingEar: SecondEarReading, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    private var stranger = ""
    private var isTaught = false
    var hearsVoices: Bool {
        get { lock.withLock { isTaught } }
        set { lock.withLock { isTaught = newValue } }
    }
    var asked: [String] { lock.withLock { all } }
    var overheard: String {
        get { lock.withLock { stranger } }
        set { lock.withLock { stranger = newValue } }
    }
    let file = URL(fileURLWithPath: "/")

    func prepare(isWhole tell: (@Sendable (Bool) -> Void)?) { tell?(true) }
    func read(_: [Float], knowing _: String) async -> String? {
        lock.withLock { all.append("plain") }
        return nil
    }
    func readClean(_: [Float], knowing _: String, person: SpeakerConditioning?) async -> String? {
        lock.withLock {
            all.append(person == nil ? "clean" : "clean for him")
            return "We should call the printer tomorrow, and ask about the paper." + stranger
        }
    }
    func readWhisper(_: [Float], knowing _: String, person _: SpeakerConditioning, language: String?) async -> String? {
        lock.withLock {
            all.append("\(language ?? "any language") for him")
            return "Domani arrivo un po' più tardi."
        }
    }
    func rest() {}
}

/// Hears an English take, and leaves what the Lock found where the app does.
private final class EnglishRecognizer: DictationRecognizing, @unchecked Sendable {
    let voices = Held<TakeVoice?>(nil)
    /// How like the person the loudest voice sounds.
    let likeness = Held<Float>(0.7)

    final class Held<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        @discardableResult
        func withLock<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
    }

    var isPrepared: Bool { true }
    var isBusy: Bool { false }
    func readinessChanges() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
    func prepare(modelDirectory: URL) async throws {}
    func transcribe(fileURL: URL) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }
    func transcribe(samples: [Float]) async throws -> ASRResult {
        let likeness = likeness.withLock { $0 }
        let lock: [Float] = (0..<samples.count / 1_280 + 1).flatMap { _ -> [Float] in [likeness, likeness, -0.5, 1] }
        let conditioning = SpeakerConditioning(ownerEmbedding: [Float](repeating: 1 / 16, count: 256), fddt: lock)
        voices.withLock { $0 }?.keep(conditioning, for: samples)
        let words = "we should call the printer tomorrow and ask about the paper".split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.25, confidence: 0.5)
        }
        return ASRResult(
            text: words.map(\.text).joined(separator: " "), words: words,
            audioDuration: Double(samples.count) / 16_000, processingDuration: 0, usedSpeakerConditioning: true
        )
    }
    func warmUpInference() async throws {}
    func unload() async {}
    func unloadIfIdle() async -> Bool { false }
}

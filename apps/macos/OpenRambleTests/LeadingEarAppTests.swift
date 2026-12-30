@testable import DictationCore
@testable import LocalASR
import XCTest

/// The second recognizer that was taught the person's voice, in the app: it
/// writes a Russian dictation with Voice Lock on a Mac that has the lesson, and
/// changes nothing on any other. Every sentence is invented.
@MainActor
final class LeadingEarAppTests: XCTestCase {
    private var harness: AppHarness!
    private let plain = PlainEar()
    private let taught = TaughtEar()
    private let recognizer = LockedRecognizer()

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    private func started(lock: Bool = true) async throws -> AppState {
        #if !arch(arm64)
        throw XCTSkip("only Apple silicon is fast enough for a second one")
        #else
        // Of the right length and empty inside, so it takes no room on the disk.
        let folder = OreSecondEar.folder(inModels: try AppPaths(root: harness.root).models())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = OreSecondEar.published[0], url = folder.appending(path: file.path)
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(file.byteCount))
        try handle.close()

        try harness.installModelMarker()
        await harness.capture.setBufferedSamples([Float](repeating: 0.1, count: 32_000))
        harness.recognizer = recognizer
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let state = harness.makeState()
        state.secondEars.memory = 24 << 30
        state.secondEars.limit = .seconds(20)
        state.secondEars.makeEar = { [plain] _, _ in plain }
        state.secondEars.makeLeading = { [taught] _ in taught }
        state.voiceLockEnabled = lock
        recognizer.voices.withLock { $0 = state.takeVoice }
        try await waitUntil { state.isEngineReady }
        await state.refreshModelState()
        return state
        #endif
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<30_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", line: line)
    }

    private func dictate(_ state: AppState) async throws -> String? {
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        return await harness.inserter.insertedTexts.last
    }

    func testWithTheLessonItWritesATakeWithVoiceLock() async throws {
        let state = try await started()
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём на выставку утром.")
        XCTAssertEqual(taught.readings, 1)
        XCTAssertEqual(taught.lastMark, recognizer.mark)
        XCTAssertGreaterThan(taught.preparations, 0, "its lesson is fetched while the person still speaks")
        XCTAssertEqual(plain.readings, 0)
        XCTAssertEqual(state.history.first?.text, inserted)
    }

    func testWithoutTheLessonNothingChanges() async throws {
        taught.isHere = false
        let state = try await started()
        XCTAssertNotNil(state.secondEarSource())
        XCTAssertNil(state.secondEarSource()?.leading)
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём на высадку утром")
        XCTAssertEqual([taught.readings, plain.readings], [0, 1])
    }

    func testWithoutVoiceLockNothingChanges() async throws {
        recognizer.isLocked.withLock { $0 = false }
        let state = try await started(lock: false)
        XCTAssertNil(state.secondEarSource()?.leading)
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём на высадку утром")
        XCTAssertEqual([taught.readings, plain.readings], [0, 1])
    }

    func testTheSwitchForTheSecondReadingIsItsSwitch() async throws {
        let state = try await started()
        let earlier = try XCTUnwrap(state.secondEarSource()?.leading)
        state.checksWordsTwice = false
        XCTAssertNil(state.secondEarSource())
        let late = await earlier.read([0], [0..<1], .init(mark: [], lock: []))
        XCTAssertNil(late, "a reader of an earlier take is no longer asked")
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём на высадку утром")
        XCTAssertEqual([taught.readings, plain.readings], [0, 0])
    }

    func testAReenabledRussianHelperCannotFinishThePreviousRead() async throws {
        let state = try await started()
        let earlier = try XCTUnwrap(state.secondEarSource()?.leading)
        let voice = LeadingEarSource.Voice(mark: recognizer.mark, lock: [])
        let held = AsyncStream<Void>.makeStream()
        defer { held.continuation.finish() }
        taught.waitForAnswer.withLock { $0 = held.stream }
        let pending = Task { await earlier.read([0], [0..<1], voice) }
        try await waitUntil { self.taught.readings == 1 }
        state.checksWordsTwice = false
        state.checksWordsTwice = true
        held.continuation.finish()
        let late = await pending.value
        XCTAssertNil(late)

        taught.waitForAnswer.withLock { $0 = nil }
        let current = try XCTUnwrap(state.secondEarSource()?.leading)
        let fresh = await current.read([0], [0..<1], voice)
        XCTAssertEqual(fresh, [LockedRecognizer.say("Мы идём на выставку утром.")])
        XCTAssertEqual(taught.readings, 2)
        XCTAssertEqual(plain.readings, 0)
    }

    func testAnUnknownVoiceLeavesTheTakeAsItWas() async throws {
        recognizer.knowsTheVoice.withLock { $0 = false }
        let state = try await started()
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём на высадку утром")
        XCTAssertEqual([taught.readings, plain.readings], [0, 1])
    }

    /// Settings offers and shows the same as without it.
    func testNobodyIsOfferedALesson() async throws {
        let state = try await started()
        let with = (state.secondEars.offered, state.secondEars.isShown(.russian), state.secondEars.isShown(.english))
        taught.isHere = false
        await state.refreshModelState()
        XCTAssertEqual(with.0, state.secondEars.offered)
        XCTAssertEqual(with.1, state.secondEars.isShown(.russian))
        XCTAssertEqual(with.2, state.secondEars.isShown(.english))
    }

    func testTheLogSaysTheRuleAndNoWords() {
        let report = SecondEarReport(
            language: .russian, audio: .seconds(5), waited: .milliseconds(120), answered: true, changes: 0, led: .led
        )
        XCTAssertTrue(AppState.secondEarLine(report).hasSuffix("changes=0 led=led"))
        let without = SecondEarReport(
            language: .russian, audio: .seconds(5), waited: .milliseconds(120), answered: true, changes: 0, led: .led, numbersLeftOut: 2
        )
        XCTAssertTrue(AppState.secondEarLine(without).hasSuffix("led=led numbers_left_out=2"))
    }
}

private final class PlainEar: SecondEarReading, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var readings: Int { lock.withLock { count } }
    let file = URL(fileURLWithPath: "/")

    func prepare(isWhole tell: (@Sendable (Bool) -> Void)?) { tell?(true) }
    func read(_ samples: [Float], knowing first: String) async -> String? {
        lock.withLock { count += 1 }
        return nil
    }
    func rest() {}
}

private final class TaughtEar: LeadingEarReading, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (preparations: 0, readings: 0)
    private var here = true
    let waitForAnswer = LockedRecognizer.Held<AsyncStream<Void>?>(nil)
    private var mark: [Float] = []
    var isHere: Bool { get { lock.withLock { here } } set { lock.withLock { here = newValue } } }
    var preparations: Int { lock.withLock { counts.preparations } }
    var readings: Int { lock.withLock { counts.readings } }
    var lastMark: [Float] { lock.withLock { mark } }

    func prepare() { lock.withLock { counts.preparations += 1 } }
    func read(_ samples: [Float], pieces: [Range<Int>], voice: LeadingEarSource.Voice) async -> [[ASRResult.Word]]? {
        lock.withLock { counts.readings += 1; mark = voice.mark }
        if let held = waitForAnswer.withLock({ $0 }) { for await _ in held {} }
        return pieces.enumerated().map { $0.offset == 0 ? LockedRecognizer.say("Мы идём на выставку утром.") : [] }
    }
}

/// Hears the take through the person's voice, and leaves what the Lock found
/// where the app does.
private final class LockedRecognizer: DictationRecognizing, @unchecked Sendable {
    let mark = [Float](repeating: 1 / 16, count: 256)
    let voices = Held<TakeVoice?>(nil)
    let isLocked = Held(true)
    let knowsTheVoice = Held(true)

    final class Held<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        @discardableResult
        func withLock<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
    }

    static func say(_ text: String) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map {
            .init(text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.25, confidence: 0.5)
        }
    }

    var isPrepared: Bool { true }
    var isBusy: Bool { false }
    func readinessChanges() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
    func prepare(modelDirectory: URL) async throws {}
    func transcribe(fileURL: URL) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }
    func transcribe(samples: [Float]) async throws -> ASRResult {
        if knowsTheVoice.withLock({ $0 }) {
            let lock: [Float] = (0..<samples.count / 1_280 + 1).flatMap { _ -> [Float] in [0.7, 0.7, -0.5, 1] }
            voices.withLock { $0 }?.keep(SpeakerConditioning(ownerEmbedding: mark, fddt: lock), for: samples)
        }
        let words = Self.say("мы идем на высадку утром")
        return ASRResult(
            text: words.map(\.text).joined(separator: " "), words: words,
            audioDuration: Double(samples.count) / 16_000, processingDuration: 0,
            usedSpeakerConditioning: isLocked.withLock { $0 }
        )
    }
    func warmUpInference() async throws {}
    func unload() async {}
    func unloadIfIdle() async -> Bool { false }
}

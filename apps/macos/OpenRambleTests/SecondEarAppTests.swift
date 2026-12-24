import DictationCore
import LocalASR
import XCTest

/// The trial of a second recognizer for Russian: it is there only for whoever
/// put its file on their Mac, off until they switch it on, and a dictation
/// never waits for a broken one. Every sentence is invented.
@MainActor
final class SecondEarAppTests: XCTestCase {
    private var harness: AppHarness!
    private let ear = ScriptedSecondEar()
    private var opened: [URL] = []

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testWithoutItsFileSettingsSaysNothingAndNothingIsOpened() async throws {
        harness.defaults.set(true, forKey: "usesSecondEar")
        let state = try await started()

        XCTAssertEqual(state.secondEarFile, .none)
        XCTAssertNil(SecondEarRow.detail(for: state.secondEarFile))
        XCTAssertFalse(SecondEarRow.isOn(state).wrappedValue)
        XCTAssertEqual(opened, [])
        XCTAssertNil(state.secondEarSource())
    }

    func testAFileOfAnotherSizeIsNoFile() async throws {
        try putFile(shorterBy: 1)
        let state = try await started()
        XCTAssertEqual(state.secondEarFile, .none)
    }

    func testItIsOffUntilThePersonSwitchesItOn() async throws {
        try putFile()
        let state = try await started()

        XCTAssertEqual(state.secondEarFile, .ready)
        XCTAssertNotNil(SecondEarRow.detail(for: state.secondEarFile))
        XCTAssertFalse(SecondEarRow.isOn(state).wrappedValue)
        XCTAssertEqual(opened, [])

        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магозин утром")
        XCTAssertEqual(ear.readings, 0)
        XCTAssertEqual(ear.preparations, 0)
    }

    func testSwitchedOnItSpellsADictationAndIsRemembered() async throws {
        try putFile()
        let state = try await started()
        SecondEarRow.isOn(state).wrappedValue = true
        try await waitUntil { self.ear.preparations == 1 }
        XCTAssertTrue(harness.defaults.bool(forKey: "usesSecondEar"))
        XCTAssertEqual(opened.map(\.lastPathComponent), ["second-ear-Q8_0.gguf"])

        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магазин утром")
        XCTAssertEqual(ear.readings, 1)
        XCTAssertEqual(ear.preparations, 2, "its file is fetched while the person still speaks")

        SecondEarRow.isOn(state).wrappedValue = false
        try await waitUntil { state.secondEarSource() == nil }
        let after = try await dictate(state)
        XCTAssertEqual(after, "Мы идём в магозин утром")
        XCTAssertEqual(ear.readings, 1)
        XCTAssertFalse(harness.defaults.bool(forKey: "usesSecondEar"))
    }

    /// Long dictations are for whoever asks for them by name.
    func testItHearsLongTakesOnlyWhenItIsTold() async throws {
        try putFile()
        harness.defaults.set(true, forKey: "usesSecondEar")
        let state = try await started()
        XCTAssertEqual(state.secondEarSource()?.hearsLongTakes, false)
        harness.defaults.set(true, forKey: "secondEarHearsLongTakes")
        XCTAssertEqual(state.secondEarSource()?.hearsLongTakes, true)
    }

    /// What the person taught, and what calls a snippet, is theirs.
    func testTaughtWordsAreHandedOver() async throws {
        try putFile()
        harness.defaults.set(true, forKey: "usesSecondEar")
        let state = try await started()
        state.addReplacement(spoken: "магозин", written: "Магозин")
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в Магозин утром")
        XCTAssertEqual(ear.readings, 1)
    }

    /// The habits Ramble learned hold for the second one's words too.
    func testAPersonWhoLeavesYoOutGetsNoneFromIt() async throws {
        try putFile()
        harness.defaults.set(true, forKey: "usesSecondEar")
        var habits = WritingHabits()
        for _ in 0..<10 { habits.learn(typed: "Он еще идет.") }
        harness.defaults.set(try JSONEncoder().encode(habits), forKey: AppState.writingHabitsKey)
        let state = try await started(hearing: "у нас чюрный кот")
        ear.text = "У нас чёрный кот."
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "У нас черный кот")
        XCTAssertEqual(ear.readings, 1)
    }

    func testADamagedFileIsSaidAndNotUsed() async throws {
        try putFile()
        ear.isWhole = false
        harness.defaults.set(true, forKey: "usesSecondEar")
        let state = try await started()
        try await waitUntil { state.secondEarFile == .damaged }

        XCTAssertFalse(SecondEarRow.isOn(state).wrappedValue, "the switch shows what happens")
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магозин утром")
        XCTAssertEqual(ear.readings, 0)

        // The right file is put in its place, and the next look finds it.
        ear.isWhole = true
        await state.refreshModelState()
        try await waitUntil { state.secondEarFile == .ready }
        let after = try await dictate(state)
        XCTAssertEqual(after, "Мы идём в магазин утром")
        XCTAssertEqual(opened.count, 1)
    }

    func testAnEarThatFailsLeavesTheText() async throws {
        try putFile()
        harness.defaults.set(true, forKey: "usesSecondEar")
        let state = try await started()
        ear.text = nil
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магозин утром")
        XCTAssertEqual(ear.readings, 1)
    }

    /// The recognizer says how sure it was only while somebody asks.
    func testTheRecognizerIsAskedForItsCertaintyOnlyWhileItIsOn() async throws {
        try putFile()
        let recognizer = CertaintyRecognizer()
        harness.recognizer = recognizer
        let state = try await started()
        let before = await recognizer.reports
        XCTAssertEqual(before, false)

        state.usesSecondEar = true
        try await waitUntilAsync { await recognizer.reports == true }
        state.usesSecondEar = false
        try await waitUntilAsync { await recognizer.reports == false }
    }

    /// The log line has numbers and nothing else.
    func testTheLogLineHasNumbersOnly() {
        XCTAssertEqual(
            AppState.secondEarLine(ear.report),
            "second ear audio=5.00s waited=0.12s answered=yes changes=2"
        )
    }

    // MARK: Helpers

    private func started(hearing text: String = "мы идем в магозин утром") async throws -> AppState {
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.transcription.text = text
        harness.transcription.words = text.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.3, confidence: 0.5)
        }
        await harness.capture.setBufferedSamples([Float](repeating: 0.1, count: 32_000))
        let state = harness.makeState()
        state.makeSecondEar = { [ear, weak self] file in
            self?.opened.append(file)
            ear.file = file
            return ear
        }
        await state.refreshModelState()
        return state
    }

    private func dictate(_ state: AppState) async throws -> String? {
        let before = await harness.inserter.insertedTexts.count
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.count, before + 1)
        return inserted.last
    }

    /// Of the right length and empty inside, so it takes no room on the disk.
    private func putFile(shorterBy missing: Int64 = 0) throws {
        let folder = OreSecondEar.folder(inModels: try AppPaths(root: harness.root).models())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = OreSecondEar.published[0], url = folder.appending(path: file.path)
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(file.byteCount - missing))
        try handle.close()
        #if !arch(arm64)
        throw XCTSkip("the trial is for Apple silicon only")
        #endif
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await waitUntilAsync(condition, file: file, line: line)
    }

    private func waitUntilAsync(
        _ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<1500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", file: file, line: line)
    }
}

/// Hears what it is told to.
private final class ScriptedSecondEar: SecondEarReading, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (preparations: 0, readings: 0)
    private var answer: String? = "мы идем в магазин утром"
    private var whole = true
    private var url = URL(fileURLWithPath: "/")

    var file: URL { get { lock.withLock { url } } set { lock.withLock { url = newValue } } }
    var text: String? { get { lock.withLock { answer } } set { lock.withLock { answer = newValue } } }
    var isWhole: Bool { get { lock.withLock { whole } } set { lock.withLock { whole = newValue } } }
    var preparations: Int { lock.withLock { counts.preparations } }
    var readings: Int { lock.withLock { counts.readings } }
    let report = SecondEarReport(audio: .seconds(5), waited: .milliseconds(120), answered: true, changes: 2)

    func prepare(isWhole tell: (@Sendable (Bool) -> Void)?) {
        lock.withLock { counts.preparations += 1 }
        tell?(isWhole)
    }

    func read(_ samples: [Float]) async -> String? {
        lock.withLock { counts.readings += 1 }
        return text
    }

    func rest() {}
}

/// Remembers whether it was asked how sure it is.
private actor CertaintyRecognizer: DictationRecognizing {
    private(set) var reports: Bool?
    func setReportsCertainty(_ reports: Bool) { self.reports = reports }

    var isPrepared: Bool { true }
    var isBusy: Bool { false }
    var idleDuration: Duration? { nil }
    func readinessChanges() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
    func prepare(modelDirectory: URL) async throws {}
    func transcribe(fileURL: URL) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }
    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }
    func warmUpInference() async throws {}
    func unload() async {}
    func unloadIfIdle() async -> Bool { false }
}

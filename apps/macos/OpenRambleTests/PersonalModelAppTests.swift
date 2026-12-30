import CryptoKit
import DictationCore
import LocalASR
import XCTest

/// A version of the speech model that learned from its owner stands beside the
/// standard one. The person switches it on, and one click brings the standard
/// one back.
@MainActor
final class PersonalModelAppTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testWithoutOneSettingsSaysNothing() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertEqual(state.personalModel, .none)
        XCTAssertNil(PersonalModelRow.detail(for: state.personalModel))
    }

    func testItIsNotUsedUntilThePersonSwitchesItOn() async throws {
        try putPersonalModel()
        let (state, engine) = try await started()

        XCTAssertNotNil(state.personalModel.directory)
        XCTAssertNotNil(PersonalModelRow.detail(for: state.personalModel))
        XCTAssertFalse(PersonalModelRow.isOn(state).wrappedValue)
        XCTAssertFalse(usedPersonal(engine))
    }

    func testTheSwitchChangesTheModelBothWaysAndIsRemembered() async throws {
        try putPersonalModel()
        let (state, engine) = try await started()

        PersonalModelRow.isOn(state).wrappedValue = true
        try await waitForLoad(of: "/Personal/", engine, state)
        XCTAssertTrue(harness.defaults.bool(forKey: "usesPersonalModel"))

        PersonalModelRow.isOn(state).wrappedValue = false
        try await waitForLoad(of: "openramble-voice-v5", engine, state)
        XCTAssertFalse(harness.defaults.bool(forKey: "usesPersonalModel"))
    }

    func testTheLastOfManyQuickPressesCounts() async throws {
        try putPersonalModel()
        let (state, engine) = try await started()

        for isOn in [true, false, true, false, true] { PersonalModelRow.isOn(state).wrappedValue = isOn }
        try await waitForLoad(of: "/Personal/", engine, state)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(try XCTUnwrap(engine.loadedDirectories.last).path.contains("/Personal/"))
        XCTAssertTrue(state.isEngineReady)
    }

    /// While files download the lineup stands still, and the switch must not
    /// be forgotten over it.
    func testASwitchPressedDuringADownloadCountsAfterwards() async throws {
        try putPersonalModel()
        let (state, engine) = try await started()

        state.installModel()
        try await waitUntil { self.harness.downloader.hasStarted }
        PersonalModelRow.isOn(state).wrappedValue = true
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(usedPersonal(engine))

        harness.downloader.release(throwing: .cancelled)
        try await waitForLoad(of: "/Personal/", engine, state)
    }

    func testAHebrewKeyboardStillGetsTheHebrewModel() async throws {
        try putPersonalModel()
        try harness.installHebrewModelMarker()
        harness.keyboardLanguages = KeyboardLanguages(current: "he", enabled: ["en", "he"])
        harness.defaults.set(true, forKey: "usesPersonalModel")
        let (state, engine) = try await started()
        try await waitForLoad(of: "parakeet-tdt-0.6b-v3-he", engine, state)

        harness.switchKeyboard(to: "en")
        try await waitForLoad(of: "/Personal/", engine, state)
    }

    func testTheModelUnderATakeNeverChanges() async throws {
        try putPersonalModel()
        let (state, engine) = try await started()

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState != .idle }
        state.usesPersonalModel = true
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(usedPersonal(engine), "the take keeps the model it started with")

        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        try await waitForLoad(of: "/Personal/", engine, state)
    }

    /// It is a version of the model this app ships, not one that can stand
    /// alone: without the standard one there would be nothing to go back to.
    func testItNeverStandsInForAMissingModel() async throws {
        try putPersonalModel()
        harness.defaults.set(true, forKey: "usesPersonalModel")
        let engine = DirectoryRecordingEngine()
        harness.warmUpEngine = engine
        let state = harness.makeState()
        await state.refreshModelState()
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(state.modelState, .notInstalled)
        XCTAssertEqual(engine.loadedDirectories, [])
    }

    func testAnOlderOrADamagedOneLeavesTheStandardModel() async throws {
        harness.defaults.set(true, forKey: "usesPersonalModel")
        try putPersonalModel(base: String(repeating: "b", count: 64))
        let (state, engine) = try await started()
        XCTAssertEqual(state.personalModel, .outdated)
        XCTAssertFalse(PersonalModelRow.isOn(state).wrappedValue, "the switch shows what recognizes")

        let directory = try putPersonalModel()
        try Data("noise".utf8).write(to: directory.appending(path: "voice.gguf"))
        await state.refreshModelState()
        XCTAssertEqual(state.personalModel, .damaged)
        XCTAssertFalse(usedPersonal(engine))
        XCTAssertTrue(state.modelState.isReady)
    }

    /// A version the engine can't open costs no dictation: the standard model
    /// takes over by itself, and the row says why.
    func testAVersionTheEngineRefusesHandsBackToTheStandardModel() async throws {
        try putPersonalModel()
        harness.defaults.set(true, forKey: "usesPersonalModel")
        harness.engineWarmupRetryDelay = .milliseconds(5)
        let engine = RefusingEngine(refuses: "/Personal/")
        let state = try await started(with: engine)

        try assertTheStandardModelServes(state, engine)
        XCTAssertTrue(state.usesPersonalModel, "the next version is used without asking again")
    }

    /// The version was fine and was in use. The engine rested, and the file
    /// broke in the meantime: the take that wakes the engine gets its words.
    func testAVersionThatBreaksWhileTheEngineRestsCostsNoTake() async throws {
        let (state, engine) = try await restedWithABrokenVersion()

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        try assertTheStandardModelServes(state, engine)
    }

    /// The key is up before the engine has said no, so the take itself hears
    /// the refusal.
    func testATakeThatHearsTheRefusalItselfStillGetsItsWords() async throws {
        let (state, engine) = try await restedWithABrokenVersion()
        engine.holdLoads(true)

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && engine.isLoadWaiting }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState != .listening }
        try await Task.sleep(for: .milliseconds(50))
        engine.holdLoads(false)
        try await waitUntil { state.dictationState == .idle }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        try assertTheStandardModelServes(state, engine)
    }

    func testAVersionThatBreaksWhileTheEngineRestsCostsNoRecording() async throws {
        let (state, engine) = try await restedWithABrokenVersion()

        state.startRecording()
        if state.isSystemAudioIntroPresented { state.confirmSystemAudioIntro(includeSystemAudio: false) }
        try await waitUntil { state.meetingState == .recording && state.isEngineReady }
        try assertTheStandardModelServes(state, engine)

        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
        XCTAssertTrue(state.modelState.isReady)
    }

    /// An imported file has an engine of its own, which finds out by itself.
    func testAnImportedFileIsReadWithTheStandardModelWhenTheVersionIsRefused() async throws {
        try putPersonalModel()
        harness.defaults.set(true, forKey: "usesPersonalModel")
        await harness.importEngine.refuse("/Personal/")
        let (state, _) = try await started()
        let file = harness.root.appending(path: "Interview.wav")
        try SpeechLikeAudio.write(to: file, seconds: 5)

        state.importFiles([file])
        try await waitUntil { state.importActivity.isIdle && state.recordings.first?.transcriptionState == .complete }

        let prepared = await harness.importEngine.prepared
        XCTAssertEqual(prepared.count, 1)
        XCTAssertTrue(try XCTUnwrap(prepared.first).path.contains("openramble-voice-v5"))
    }

    // MARK: Helpers

    private func started() async throws -> (AppState, DirectoryRecordingEngine) {
        let engine = DirectoryRecordingEngine()
        return (try await started(with: engine), engine)
    }

    private func started(with engine: any ASREngineAdapting) async throws -> AppState {
        try harness.installModelMarker()
        harness.warmUpEngine = engine
        let state = harness.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        return state
    }

    /// The personal version served, the engine went to rest, and from here it
    /// refuses that version.
    private func restedWithABrokenVersion() async throws -> (AppState, RefusingEngine) {
        try putPersonalModel()
        harness.defaults.set(true, forKey: "usesPersonalModel")
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.idleUnloadDelayOverride = .milliseconds(60)
        harness.engineWarmupRetryDelay = .milliseconds(5)
        let engine = RefusingEngine(refuses: nil)
        let state = try await started(with: engine)
        try await waitUntil { !state.isEngineReady }
        XCTAssertTrue(try XCTUnwrap(engine.loadedDirectories.last).path.contains("/Personal/"))
        engine.refuse("/Personal/")
        return (state, engine)
    }

    private func assertTheStandardModelServes(
        _ state: AppState,
        _ engine: RefusingEngine,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(state.personalModel, .damaged, file: file, line: line)
        XCTAssertTrue(state.modelState.isReady, "the standard model is not to blame", file: file, line: line)
        XCTAssertTrue(
            try XCTUnwrap(engine.loadedDirectories.last).path.contains("openramble-voice-v5"), file: file, line: line
        )
    }

    /// A small file stands for the model: the engine under test only notes
    /// which folder it is given.
    @discardableResult
    private func putPersonalModel(base: String? = nil) throws -> URL {
        let data = Data("voice".utf8)
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let standard = try XCTUnwrap(try ModelManifest.bundled().files.first).sha256
        let personal = try AppPaths(root: harness.root).models().appending(path: "Personal", directoryHint: .isDirectory)
        let directory = personal.appending(path: String(sum.prefix(12)), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "voice.gguf"))
        try Data(#"{"base": "\#(base ?? standard)", "sha256": "\#(sum)", "byteCount": \#(data.count)}"#.utf8)
            .write(to: personal.appending(path: "voice.json"))
        return directory
    }

    private func usedPersonal(_ engine: DirectoryRecordingEngine) -> Bool {
        engine.loadedDirectories.contains { $0.path.contains("/Personal/") }
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 where !condition() {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    private func waitForLoad(
        of name: String,
        _ engine: DirectoryRecordingEngine,
        _ state: AppState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        try await waitUntil(
            { state.isEngineReady && engine.loadedDirectories.last?.path.contains(name) == true }, file: file, line: line
        )
    }
}

/// Opens every folder but one, the way the engine answers a file it can't read.
private final class RefusingEngine: ASREngineAdapting, @unchecked Sendable {
    private let lock = NSLock()
    private var refused: String?
    private var directories: [URL] = []
    private var isHolding = false
    private var waiting = 0

    init(refuses refused: String?) { self.refused = refused }

    var loadedDirectories: [URL] { lock.withLock { directories } }
    var isLoadWaiting: Bool { lock.withLock { waiting > 0 } }

    func refuse(_ part: String) { lock.withLock { refused = part } }
    /// While held, a load takes its time over the answer.
    func holdLoads(_ held: Bool) { lock.withLock { isHolding = held } }

    func loadModels(from directory: URL) async throws {
        lock.withLock { waiting += 1 }
        defer { lock.withLock { waiting -= 1 } }
        while lock.withLock({ isHolding }) { try await Task.sleep(for: .milliseconds(2)) }
        if let refused = lock.withLock({ refused }), directory.path.contains(refused) {
            throw ASREngineError.modelsUnavailable("the model file could not be opened")
        }
        lock.withLock { directories.append(directory) }
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func unload() async {}
}

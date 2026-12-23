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
        XCTAssertTrue(harness.makeState().usesPersonalModel)

        PersonalModelRow.isOn(state).wrappedValue = false
        try await waitForLoad(of: "openramble-voice-v5", engine, state)
        XCTAssertFalse(harness.makeState().usesPersonalModel)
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
        let (state, _) = try await started(with: engine, DirectoryRecordingEngine())

        XCTAssertEqual(state.personalModel, .damaged)
        XCTAssertTrue(state.modelState.isReady)
        XCTAssertTrue(try XCTUnwrap(engine.loadedDirectories.last).path.contains("openramble-voice-v5"))
        XCTAssertTrue(state.usesPersonalModel, "the next version is used without asking again")
    }

    // MARK: Helpers

    private func started() async throws -> (AppState, DirectoryRecordingEngine) {
        let engine = DirectoryRecordingEngine()
        return try await started(with: engine, engine)
    }

    private func started<Recorder>(with engine: any ASREngineAdapting, _ recorder: Recorder) async throws -> (AppState, Recorder) {
        try harness.installModelMarker()
        harness.warmUpEngine = engine
        let state = harness.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        return (state, recorder)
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
        for _ in 0..<1500 where !condition() {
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
    private let refused: String
    private let lock = NSLock()
    private var directories: [URL] = []

    init(refuses refused: String) { self.refused = refused }

    var loadedDirectories: [URL] { lock.withLock { directories } }

    func loadModels(from directory: URL) async throws {
        if directory.path.contains(refused) { throw ASREngineError.modelsUnavailable("the model file could not be opened") }
        lock.withLock { directories.append(directory) }
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func unload() async {}
}

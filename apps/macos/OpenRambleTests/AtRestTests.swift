@testable import DictationCore
@testable import LocalASR
import os
import XCTest

/// What a version does that leaves the MacBook's three microphones and "Read my lips" at rest.
/// Nobody gets them, whatever they switched on before, and with the version that has them again
/// everything is as they left it. Which ones rest now is said in `Experiment.atRest`.
@MainActor
final class AtRestTests: XCTestCase {
    private var harness: AppHarness!
    private let camera = ShutCamera()

    override func setUp() async throws {
        harness = try AppHarness()
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.screenCameraPermission = .granted
        harness.makeLipCameraOverride = { [camera] in
            camera.asked()
            return camera
        }
        // Somebody who had switched all of it on.
        EarlyAccess(isOn: true, choices: Self.wanted).save(in: harness.defaults)
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        harness.defaults.set(true, forKey: AppState.knowsYourMouthKey)
        let reader = harness.root.appending(path: "reader.gguf")
        try Data("reader".utf8).write(to: reader)
        harness.defaults.set(reader.path, forKey: AppState.lipReadingModelPathKey)
    }

    override func tearDown() async throws {
        harness.downloader.release()
        harness.tearDown()
    }

    /// The microphones hold no hole any more, so whoever had them on has them again, and Home
    /// has both switches.
    func testNothingRestsNow() async throws {
        XCTAssertEqual(Experiment.atRest, [])
        XCTAssertTrue(AppEnvironment.defaultLipReadingBuildEnabled)
        let state = harness.makeState()
        for experiment in Self.resting { XCTAssertEqual(state.isTrying(experiment), EarlyAccess.isOffered, experiment.id) }
        XCTAssertTrue(state.has(.lips))
    }

    /// The recording gets nothing that could open them, so a take goes the way it went
    /// before there were three.
    func testNoTakeGetsTheThreeMicrophones() async throws {
        XCTAssertNil(AppEnvironment.threeMicrophones(isEnabled: { true }, atRest: Self.atRest), "whatever was switched on by hand")
        XCTAssertNotNil(AppEnvironment.threeMicrophones(isEnabled: { true }, atRest: []))
        XCTAssertFalse(AppEnvironment.readsLips(whileAtRest: Self.atRest), "the lips are only asked about what those heard")

        let state = try await makeState()
        for experiment in Self.resting { XCTAssertFalse(state.isTrying(experiment), experiment.id) }
        XCTAssertNil(state.secondEarSource()?.sureEnglish)
        XCTAssertNil(state.secondEarSource()?.followingEnglish)
        XCTAssertNil(state.whisperOwnerSource(microphone: "mic"))
    }

    func testWhatWasChosenIsBackWithTheNextVersion() async throws {
        let state = try await makeState()
        XCTAssertFalse(state.readsMyLips)
        // Something else is switched, and all choices are saved again.
        state.early.choices[Experiment.otherWhispers.id] = false
        state.voiceLockEnabled = false
        state.voiceLockEnabled = true
        var kept = Self.wanted
        kept[Experiment.otherWhispers.id] = false
        XCTAssertEqual(EarlyAccess(in: harness.defaults).choices, kept)
        XCTAssertTrue(harness.defaults.bool(forKey: AppState.lipReadingEnabledKey))

        (harness.atRest, harness.lipReadingBuildEnabled) = ([], true)
        let next = harness.makeState()
        XCTAssertTrue(next.readsMyLips)
        XCTAssertTrue(next.knowsYourMouth)
        for experiment in Self.resting {
            XCTAssertEqual(next.isTrying(experiment), EarlyAccess.isOffered, experiment.id)
        }
    }

    func testNothingShowsThem() async throws {
        let state = try await makeState()
        state.voicePack.isMacBook = true
        XCTAssertEqual(state.early.rows(of: Self.resting, isMacBook: true).map(\.id), [])
        let found = Setting.matching(
            Experiment.aimAtMe.title(.english), showsReadsMyLips: state.showsReadsMyLipsSetting,
            atRest: Set(Self.resting.map(\.id)), language: .english
        )
        XCTAssertFalse(found.contains(.tryEarly), "Settings doesn't find them either")
        let letter = EarlyFeedback.letter(version: "1", system: "27.3", early: state.early, experiments: Self.resting)
        XCTAssertFalse(letter.absoluteString.contains("Aim"))

        XCTAssertFalse(state.has(.lips))
        XCTAssertFalse(state.showsReadsMyLipsSetting)
        XCTAssertFalse(state.showsLearnMyLipsSetting)
        XCTAssertFalse(state.voicePack.canHave(.lipReader), "nobody fetches it for nothing")
        XCTAssertEqual(state.switchMarks.map(\.one), [.onlyMe])
        XCTAssertFalse(MenuSections.sections(for: state).joined().contains(.turn(.lips)))
        XCTAssertFalse(state.lipsAreReady)
        XCTAssertFalse(state.mayTryLips)
        XCTAssertEqual(state.lipsHelp, .nothing)
    }

    /// Neither a dictation nor the page with the lines, neither with "Only me" nor without,
    /// and not once the voice was deleted.
    func testNothingOpensTheCamera() async throws {
        let state = try await makeState()
        func staysShut(_ why: String, line: UInt = #line) async throws {
            XCTAssertNil(state.lipReadingSource(), why, line: line)
            XCTAssertFalse(state.isReadingForLips, why, line: line)
            try await say("Hello there", to: state)
            XCTAssertEqual(camera.calls, 0, why, line: line)
        }
        try await staysShut("with “Only me”")
        XCTAssertNil(state.turn(.onlyMe, on: false))
        try await staysShut("with everyone")

        state.readingLesson = try ReadingLesson(XCTUnwrap(OneReading(known: nil)), knowsMouth: false, surroundings: .init(
            voice: { _ in nil }, microphone: { nil }, measured: { voice, _ in voice }, keepVoice: { _, _ in true },
            keepWhisper: { _ in true }, lips: { _, _ in nil }, meetMouth: {}
        ))
        XCTAssertTrue(state.isReadingLines)
        XCTAssertNil(state.lipReadingSource(), "on the page with the lines")
        XCTAssertFalse(state.isReadingForLips)
        state.leaveReading()

        _ = state.resetVoiceLockProfile()
        XCTAssertFalse(state.knowsVoice)
        XCTAssertFalse(state.isOn(.lips))
        try await staysShut("after “Delete my voice”")

        try await say("Ramble, read my lips.", to: state)
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written.last, "Ramble, read my lips.", "there is nothing it could mean")
        XCTAssertNil(state.requestedPlace)
        XCTAssertEqual(camera.calls, 0)
        XCTAssertTrue(harness.defaults.bool(forKey: AppState.lipReadingEnabledKey), "and the switch stays as it was left")
    }

    // MARK: Helpers

    private static let resting: [Experiment] = [.aimAtMe, .whisperOwner]
    private static let atRest = Set(resting.map(\.id))
    private static let wanted = Dictionary(uniqueKeysWithValues: resting.map { ($0.id, true) })
    private static let voice = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)

    private func makeState() async throws -> AppState {
        harness.atRest = Self.atRest
        harness.lipReadingBuildEnabled = AppEnvironment.readsLips(whileAtRest: Self.atRest)
        let state = harness.makeState()
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: Self.voice, enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        return state
    }

    private func say(_ words: String, to state: AppState) async throws {
        harness.transcription.text = words
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 2, seed: 7))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", file: file, line: line)
    }
}

/// Counts who wants it, and never opens.
private final class ShutCamera: LipCameraCapturing {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var calls: Int { count.withLock { $0 } }
    func asked() { count.withLock { $0 += 1 } }
    func startCapture(session _: DictationSessionID, audioStartTimestamp _: Double) async -> (any LipCameraTake)? {
        asked()
        return nil
    }

    func cancelAll() {}
}

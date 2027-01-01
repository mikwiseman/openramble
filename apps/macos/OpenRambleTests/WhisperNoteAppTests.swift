@testable import DictationCore
import XCTest

/// The line under whispered words, in the app. Which words it names and when it stays away
/// is tested in DictationCore: `WhisperNoteTests` and `WhisperNoteControllerTests`.
@MainActor
final class WhisperNoteAppTests: XCTestCase {
    private var harness: AppHarness!
    private let claude = TargetApplication(
        bundleIdentifier: "com.anthropic.claudefordesktop", processIdentifier: 46, localizedName: "Claude"
    )

    override func setUp() async throws { harness = try AppHarness() }

    override func tearDown() async throws { harness.tearDown() }

    private func until(
        _ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out waiting", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testItIsOffUntilAnAppIsPickedAndThatIsKept() throws {
        let state = harness.makeState()
        XCTAssertEqual(state.whisperNotePolicy, WhisperNotePolicy())
        XCTAssertFalse(state.whisperNotes().isWanted(claude))
        XCTAssertNil(harness.defaults.object(forKey: RoadmapKeys.whisperNotePolicy))
        XCTAssertEqual(
            SendItWords.value(on: state.whisperNotePolicy.bundleIdentifiers, of: WhisperNotePolicy.apps, terminals: false),
            L10n.tr("Off")
        )

        state.setWhisperNote(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        XCTAssertTrue(state.whisperNotes().isWanted(claude))
        XCTAssertFalse(state.sendItPolicy.isEnabled(for: claude), "the two switches are two")
        XCTAssertEqual(harness.makeState().whisperNotePolicy, state.whisperNotePolicy, "after a restart")
        let offered = SendItWords.offered(on: state.whisperNotePolicy.bundleIdentifiers, of: WhisperNotePolicy.apps)
        XCTAssertEqual(offered.map(\.id), WhisperNotePolicy.apps.map(\.bundleIdentifier))
        XCTAssertEqual(offered.filter(\.isOn).map(\.id), ["com.anthropic.claudefordesktop"])

        harness.defaults.set(Data("broken".utf8), forKey: RoadmapKeys.whisperNotePolicy)
        XCTAssertEqual(harness.makeState().whisperNotePolicy, WhisperNotePolicy(), "a damaged preference picks nobody")
    }

    func testOnlyTheAppGetsTheNote() async throws {
        harness.permissions.microphoneGranted = true
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        try harness.installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        harness.inserter.frontmost = claude
        let state = harness.makeState()
        state.appendsTrailingSpace = false
        state.setWhisperNote(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        try await until { state.isEngineReady }
        let controller = try XCTUnwrap(state.controller)
        // The app's own source, but for the sound: "My toes are numb" was whispered.
        let own = try XCTUnwrap(controller.whisperNotes)
        controller.whisperNotes = WhisperNoteSource(
            isWanted: own.isWanted,
            listen: { _ in WhisperedParts(parts: [0.7...1.75], isWhole: false) },
            line: own.line
        )
        let text = "It was cold. My toes are numb. Bye."
        let words = text.split(separator: " ").enumerated().map { at, word in
            ASRResult.Word(text: String(word), start: Double(at) / 4, end: Double(at) / 4 + 0.2)
        }
        await harness.capture.setBufferedSamples((0..<32_000).map { sin(Float($0) / 20) * 0.1 })
        await recognizer.setNextSamples([ASRResult(text: text, words: words, audioDuration: 2, processingDuration: 0)])
        await recognizer.holdNextSample()

        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until { await recognizer.isSampleWaiting }
        let sound = await controller.whispers?.waitUntilResolved()
        XCTAssertNotNil(sound ?? nil, "the take was listened to")
        await recognizer.finishSample()
        try await until { state.dictationState == .idle && !state.history.isEmpty }

        let plain = state.makePipeline(for: claude).run(text).output.text
        let line = AppState.line(for: try XCTUnwrap(WhisperNote(
            text: plain, words: words, sound: WhisperedParts(parts: [0.7...1.75], isWhole: false)
        )), language: .english)
        XCTAssertTrue(line.contains("My toes are numb"), line)
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written, [plain + "\n" + line + "\n"])
        XCTAssertEqual(state.history.first?.text, plain)
        XCTAssertEqual(state.lastWordsToCopy, plain)
    }

    func testTheLineIsInTheLanguageOfTheWords() throws {
        let text = "Давай завтра созвонимся и обсудим план"
        let words = [ASRResult.Word(text: "завтра", start: 0, end: 1), ASRResult.Word(text: "план", start: 2, end: 3)]
        let note = try XCTUnwrap(WhisperNote(text: text, words: words, sound: WhisperedParts(parts: [0...1], isWhole: false)))
        XCTAssertEqual(harness.makeState().whisperNotes().line(note, text), AppState.line(for: note, language: .russian))
        let lines = AppLanguage.allCases.map { AppState.line(for: note, language: $0) }
        for (language, line) in zip(AppLanguage.allCases, lines) {
            XCTAssertTrue(line.contains("завтра"), "\(language.rawValue): \(line)")
            XCTAssertFalse(line.contains(where: \.isNewline), language.rawValue)
        }
        XCTAssertFalse(lines.dropFirst().contains(lines[0]), "one has no words of its own")
    }
}

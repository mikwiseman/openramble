import DictationCore
import LocalASR
import XCTest

/// The first load of the engine can take half a minute, and it
/// happens after the first run has let the person through. A key press is
/// refused for as long as it lasts, so the app says what it is doing, and it
/// says nothing any more the moment the load has ended by itself.
@MainActor
final class FirstLoadTests: XCTestCase {
    /// The recognizer here holds its first `prepare` open, as a cold start of
    /// the real one does.
    func testTheMenuNarratesTheFirstLoadAndStopsWhenItEnds() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        let recognizer = SlowFirstLoadRecognizer()
        harness.recognizer = recognizer
        try harness.installModelMarker()

        let state = harness.makeState()
        try await waitUntil("the first load is visibly running") { state.isPreparingEngine }
        XCTAssertFalse(state.hasEngineBeenReady, "this is the load that has never finished")
        XCTAssertFalse(
            state.isDictationReady,
            "a key press right now is refused, and that is what has to be said"
        )

        XCTAssertEqual(
            line(of: state),
            "Preparing the speech model · Step 1 of 2 · \(state.enginePreparation.title)"
        )
        XCTAssertTrue(state.modelState.isReady, "Start is open meanwhile: the files are all it waits for")

        // Nothing is asked of the person: the load finishes on its own.
        await recognizer.finishLoading()
        try await waitUntil("the engine finishes loading") { state.isEngineReady }

        XCTAssertNil(line(of: state), "a loaded engine is nothing to narrate")
        XCTAssertTrue(state.isDictationReady)
    }

    /// The line of the menu, asked for as `MenuContent` asks for it.
    private func line(of state: AppState) -> String? {
        ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .settings,
            downloadMegabytes: state.remainingDownloadMegabytes,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine
        ).setupLine
    }

    private func waitUntil(
        _ what: String,
        timeout: Duration = .seconds(60),
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting until \(what)", file: file, line: line)
    }
}

/// A recognizer whose first load lasts as long as the test wants it to.
///
/// The one cost a first run cannot avoid is the one-time compile, and no
/// existing fake spends it: they all answer instantly, so every test so far has
/// measured a first run in which the engine is ready before the person has
/// finished reading the screen.
private actor SlowFirstLoadRecognizer: DictationRecognizing {
    private var prepared = false
    private var loadFinished = false
    private var observer: AsyncStream<Bool>.Continuation?

    var isPrepared: Bool { prepared }
    var isBusy: Bool { false }

    func readinessChanges() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            observer = continuation
            continuation.yield(prepared)
        }
    }

    func finishLoading() { loadFinished = true }

    func prepare(modelDirectory: URL) async throws {
        while !loadFinished {
            try await Task.sleep(for: .milliseconds(5))
        }
    }


    func transcribe(fileURL: URL) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func warmUpInference() async throws {
        prepared = true
        observer?.yield(true)
    }

    func unload() async {
        prepared = false
        observer?.yield(false)
    }

    func unloadIfIdle() async -> Bool {
        await unload()
        return true
    }
}

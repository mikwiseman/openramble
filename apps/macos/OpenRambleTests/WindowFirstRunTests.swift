import DictationCore
import XCTest

/// Welcome comes by itself only to somebody who is new.
@MainActor
final class WindowFirstRunTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testWhoeverHasSaidSomethingIsPastTheFirstRun() {
        func isOver(_ isFinished: Bool, _ dictations: Int, _ recordings: Int, _ counted: Int) -> Bool {
            FirstRun.isOver(isFinished: isFinished, dictations: dictations, recordings: recordings, counted: counted)
        }
        XCTAssertFalse(isOver(false, 0, 0, 0))
        XCTAssertTrue(isOver(true, 0, 0, 0))
        XCTAssertTrue(isOver(false, 1, 0, 0))
        XCTAssertTrue(isOver(false, 0, 1, 0))
        XCTAssertTrue(isOver(false, 0, 0, 1), "nothing is kept, and it was said all the same")
    }

    func testANewPersonIsWelcomedUntilTheyAreDone() {
        let state = harness.makeState()
        XCTAssertFalse(state.isPastTheFirstRun())
        XCTAssertFalse(state.hasCompletedOnboarding, "asking alone finishes nothing")
        state.finishOnboarding()
        XCTAssertTrue(state.isPastTheFirstRun())
    }

    /// Version 0.66 closed on its second step, and used ever since.
    func testASetupLeftHalfWayDoesNotBringWelcomeBack() throws {
        harness.defaults.set(1, forKey: AppState.onboardingSavedStepKey)
        let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        _ = try DictationHistoryStore(directory: folder).record(text: "First words.", audio: nil, limit: 10)

        let state = harness.makeState()
        XCTAssertTrue(state.isPastTheFirstRun(), "the list is there as soon as the app is")
        XCTAssertTrue(state.hasCompletedOnboarding)
        XCTAssertNil(harness.defaults.object(forKey: AppState.onboardingSavedStepKey))

        state.clearHistory()
        XCTAssertTrue(state.isPastTheFirstRun(), "it stays over when everything is deleted")
    }

    func testARecordingIsSomethingSaidAsWell() throws {
        try MeetingStore(root: AppPaths(root: harness.root).recordings()).write(MeetingRecordingMetadata(
            startedAt: Date(), duration: 5, title: "Plans", systemAudio: SystemAudioSummary(wasRequested: false)
        ))
        XCTAssertTrue(harness.makeState().isPastTheFirstRun())
    }
}

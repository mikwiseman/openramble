import DictationCore
import XCTest

/// Welcome comes by itself only to somebody who is new.
@MainActor
final class WindowFirstRunTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testOnlyAnUnusedFeatureGetsAHomeExample() {
        func first(_ taught: Bool, _ recorded: Bool, canTeach: Bool = true, canType: Bool = true) -> HomeExample? {
            HomeExample.suggestion(canTeach: canTeach, knowsVoice: taught, hasRecording: recorded, canType: canType)
        }
        XCTAssertEqual(first(false, false), .voice)
        XCTAssertEqual(first(true, false), .recording)
        XCTAssertNil(first(true, true))
        XCTAssertEqual(first(false, true), .voice)
        XCTAssertEqual(first(false, false, canTeach: false), .recording)
        XCTAssertNil(first(false, true, canTeach: false))
        XCTAssertEqual(first(false, false, canType: false), .recording)
    }

    func testSetupGetsAQuietSessionAndHelpStillWorks() async throws {
        let world = try await WindowWorld(.firstDay)
        defer { world.close() }
        let state = world.state
        state.isHistoryInFront = { true }
        world.harness.defaults.removeObject(forKey: AppState.onboardingCompletedKey)
        XCTAssertFalse(state.isPastTheFirstRun())
        state.finishOnboarding()
        XCTAssertTrue(state.isPastTheFirstRun())
        state.introduceOnHome(need: nil)
        XCTAssertNil(state.homeExample)
        XCTAssertTrue(state.revisitHomeExample())
        XCTAssertEqual(state.homeExample, .voice)
    }

    func testHomeWaitsForThePersonAndHelpLeavesTheVoiceAlone() async throws {
        let world = try await WindowWorld(.firstDay)
        defer { world.close() }
        let state = world.state
        let defaults = world.harness.defaults
        let before = state.voiceLockEnabled
        XCTAssertTrue(state.isPastTheFirstRun())
        state.isHistoryInFront = { false }
        state.introduceOnHome(need: nil)
        XCTAssertNil(state.homeExample)
        state.isHistoryInFront = { true }
        for need in [HomeNeed.waitingWords, .interrupted(UUID()), .microphone(isRefused: true), .speechModel] {
            state.introduceOnHome(need: need)
            XCTAssertNil(state.homeExample)
        }
        state.introduceOnHome(need: nil)
        XCTAssertEqual(state.homeExample, .voice)
        XCTAssertEqual(defaults.integer(forKey: HomeExample.key), 0)
        state.rememberHomeExample()
        state.quietHomeExample()
        XCTAssertTrue(state.isPastTheFirstRun())
        state.introduceOnHome(need: nil)
        XCTAssertNil(state.homeExample)
        XCTAssertEqual(defaults.integer(forKey: HomeExample.key), HomeExample.edition)
        XCTAssertTrue(state.revisitHomeExample(.recording))
        XCTAssertEqual(state.homeExample, .recording)
        XCTAssertEqual(state.voiceLockEnabled, before)
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertEqual(state.voiceLockTeachingState, .idle)
        XCTAssertNil(state.onboardingLaunchRequest)
        XCTAssertFalse(world.harness.downloader.hasStarted)
        defaults.set(HomeExample.edition + 1, forKey: HomeExample.key)
        state.rememberHomeExample()
        XCTAssertEqual(defaults.integer(forKey: HomeExample.key), HomeExample.edition + 1)
    }

    func testRecordNeedsNoTypingAndCoverEndsTheInvitation() async throws {
        let world = try await WindowWorld(.firstDay)
        defer { world.close() }
        let state = world.state
        state.isHistoryInFront = { true }
        world.harness.permissions.accessibilityGranted = false
        state.refreshPermissions()
        XCTAssertTrue(state.isPastTheFirstRun())
        state.introduceOnHome(need: .typing)
        XCTAssertEqual(state.homeExample, .recording)
        XCTAssertFalse(state.accessibilityGranted)
        XCTAssertEqual(state.meetingState, .idle)
        state.coverHistoryText = true
        XCTAssertNil(state.homeExample)
        XCTAssertFalse(state.revisitHomeExample())
        state.coverHistoryText = false
        state.introduceOnHome(need: .typing)
        XCTAssertNil(state.homeExample)
        XCTAssertTrue(state.revisitHomeExample())
        XCTAssertEqual(state.homeExample, .recording)
        XCTAssertTrue(state.revisitHomeExample(.voice))
        XCTAssertEqual(state.homeExample, .voice)
        XCTAssertFalse(state.accessibilityGranted)
    }

    func testATakeEndsTheInvitationUntilAnotherLaunch() async throws {
        let world = try await WindowWorld(.firstDay)
        defer { world.close() }
        let state = world.state
        state.isHistoryInFront = { true }
        XCTAssertTrue(state.isPastTheFirstRun())
        state.introduceOnHome(need: nil)
        XCTAssertNotNil(state.homeExample)
        world.harness.monitor.onPress?()
        for _ in 0..<400 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)
        XCTAssertNil(state.homeExample)
        XCTAssertFalse(state.revisitHomeExample())
        world.harness.monitor.onRelease?()
        for _ in 0..<600 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .idle)
        state.introduceOnHome(need: nil)
        XCTAssertNil(state.homeExample)
        XCTAssertTrue(state.revisitHomeExample())
    }

    func testARecordingClosesTheExampleEvenWhenPaused() async throws {
        let recognizer = ReadinessControlledRecognizer()
        let world = try await WindowWorld(.firstDay, recognizer: recognizer)
        defer { world.close() }
        let state = world.state
        state.isHistoryInFront = { true }
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertTrue(state.revisitHomeExample(.recording))
        try await world.startRecording(with: recognizer)
        XCTAssertEqual(state.meetingState, .recording)
        XCTAssertNil(state.homeExample)
        XCTAssertFalse(state.revisitHomeExample())
        state.pauseRecording()
        for _ in 0..<400 where state.meetingState != .paused {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.meetingState, .paused)
        XCTAssertFalse(state.revisitHomeExample())
        try await world.endRecording()
        XCTAssertEqual(state.meetingState, .idle)
        state.introduceOnHome(need: nil)
        XCTAssertNil(state.homeExample)
    }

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

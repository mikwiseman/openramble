import DictationCore
import LocalASR
import XCTest

/// The bar a first run has to clear, written down so a machine can check it.
///
/// A person installs OpenRamble, and without ever quitting it reaches working
/// dictation — however long they take, in whatever order they grant the two
/// permissions, and whatever the residency policy decides about memory while
/// they are away in System Settings.
///
/// So with everything given, the page is at every instant allowed to be in
/// exactly two conditions:
///
///   A. it can advance, or
///   B. it is blocked by something genuinely in motion, which will finish on
///      its own and then let it advance.
///
/// These tests check A and B with one measurement, because in this harness
/// every real cost is instant: the recognizer answers immediately, the retry
/// ladder waits ten milliseconds, and the model is already on disk. Anything
/// genuinely in motion therefore finishes inside the budget, and a screen still
/// blocked at the end of it was waiting for work nobody was doing. That is the
/// failure the person photographed — "Model ready" over "Getting the model
/// ready…", with the Continue button greyed out and only ⌘Q to fix it.
///
/// Nothing here mocks the thing under test. The screen is assembled from the
/// same calls `WelcomePage` makes — `WelcomeModel` for the row of the speech
/// model and `WelcomeExit` for Start — over a real `AppState` driven through
/// the real first-run sequence.
@MainActor
final class SetupScreenBarTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
    }

    // MARK: - The photographed failure

    /// The same picture with no residency decision behind it: the worker died.
    ///
    /// A 2.4 GB child process on a Mac that has just written 586 MB is a jetsam
    /// candidate, and the worker is the authority on readiness — when it stops
    /// being ready the app hears about it. Nobody decided to rest here; the app
    /// still wants a loaded engine. The setup screen must not be the place
    /// where that want goes unheard.
    func testSetupAdvancesAfterTheWorkerStopsBeingReadyDuringSetup() async throws {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = false
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        try harness.installModelMarker()

        let state = harness.makeState()
        let screen = SetupScreen(state: state)
        try await waitUntil("the install-time preparation finishes") { state.isEngineReady }

        // The worker process is gone. No policy chose this.
        await recognizer.setReady(false)
        try await waitUntil("the app hears the readiness drop") { !state.isEngineReady }

        // Accessibility is granted afterwards, which is the common order.
        harness.permissions.accessibilityGranted = true
        state.refreshPermissions()

        await assertSetupClearsTheBar(screen)
    }

    // MARK: - Awkward orderings

    /// The long stay: the setup window is open longer than the idle timer.
    ///
    /// Reopened setup is ordinary — "Finish Setting Up…" in the menu, or
    /// Window ▸ Welcome, both of which put this exact screen back in front of a
    /// person whose defaults already say onboarding was completed once. The
    /// idle-unload countdown runs against a screen where nobody dictates, so it
    /// always wins, and the engine's stated comeback is a key press that this
    /// screen is the reason nobody makes.
    ///
    /// Only the countdown is shortened here. The decision that ends it is the
    /// product's own.
    func testSetupAdvancesAfterTheIdleTimerUnloadsTheEngineOnTheSetupScreen() async throws {
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.idleUnloadDelayOverride = .milliseconds(20)
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        try harness.installModelMarker()

        let state = harness.makeState()
        let screen = SetupScreen(state: state)
        try await waitUntil("the engine loads") { state.isEngineReady }

        // The person is reading the setup screen. Nothing is dictated.
        try await waitUntil("the idle timer gives the memory back") { !state.isEngineReady }

        await assertSetupClearsTheBar(screen)
    }

    /// Both permissions granted first, the model afterwards — the other order.
    ///
    /// Readiness does not only arrive from the two events that start
    /// preparation. It also arrives from a plain look at the disk: the Settings
    /// window refreshes model state whenever it opens, and a finished install
    /// whose terminal state the app re-reads lands the same way. The standing
    /// rule the app documents — files ready, engine cold, nothing running,
    /// so start — has to hold for readiness however it arrives, or the screen
    /// is left waiting on a rule that only fires at launch and at the end of
    /// one particular install path.
    func testSetupAdvancesWhenReadinessArrivesFromADiskRefresh() async throws {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        // Nothing on disk: this run starts before the download, exactly as a
        // wiped Mac does.

        let state = harness.makeState()
        let screen = SetupScreen(state: state)
        try await settleLaunch(state: state, recognizer: recognizer)
        XCTAssertFalse(state.modelState.isReady, "the run starts with no model on disk")
        XCTAssertEqual(screen.card.setupLine, "Speech model not installed")

        // The model becomes usable, and the app learns it the same way the
        // Settings window does.
        try harness.installModelMarker()
        await state.refreshModelState()
        XCTAssertTrue(state.modelState.isReady, "the files are usable now")

        await assertSetupClearsTheBar(screen)
    }

    /// The whole first run in one sequence, in the order it actually happens.
    ///
    /// Launch with nothing on disk; the model arrives; the microphone is
    /// granted; a long trip to System Settings for Accessibility, during which
    /// the machine runs short of memory and the engine is unloaded; and then
    /// the person comes back. Each step is legitimate. The end of the sequence
    /// must be a screen that lets them through.
    func testTheWholeFirstRunReachesAnAdvancingSetupScreen() async throws {
        harness.permissions.microphoneGranted = false
        harness.permissions.accessibilityGranted = false
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer

        let state = harness.makeState()
        let screen = SetupScreen(state: state)
        try await settleLaunch(state: state, recognizer: recognizer)

        // The download finishes and the app reads the result.
        try harness.installModelMarker()
        await state.refreshModelState()

        // The microphone is granted first.
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()

        // The trip to System Settings for Accessibility is long. Nothing must
        // have moved the setup screen into a state it cannot leave while the
        // person was away.
        try? await Task.sleep(for: .milliseconds(50))

        harness.permissions.accessibilityGranted = true
        state.refreshPermissions()

        await assertSetupClearsTheBar(screen)
    }

    /// The one way out of a rejected model has to name what it will cost.
    ///
    /// Core ML refusing the model is a legitimate block: the screen says so and
    /// offers a button, and the person can press it — condition B, with a person
    /// rather than a timer as the thing in motion. But the button was labelled
    /// "Redownload Model · 0 MB", because the number is computed from what is
    /// missing from disk and nothing is missing: the files are intact, the model
    /// would not load, and the repair redownloads both models anyway. Nobody
    /// decides about hotel Wi-Fi with a 0.
    func testTheRepairOfferedOnTheSetupScreenNamesItsRealDownload() async throws {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        harness.warmUpEngine = FailingASREngine()
        try harness.installModelMarker()

        let state = harness.makeState()
        let screen = SetupScreen(state: state)
        try await waitUntil("Core ML rejects the intact files") {
            state.modelState.requiresRepair
        }

        XCTAssertEqual(screen.card.actions, [.repair], "one control, and it is the way out")
        XCTAssertEqual(
            screen.card.title(for: .repair),
            "Download again · 908 MB",
            "the repair fetches the model again, and the button says how much that is"
        )
    }

    // MARK: - The menu says the same

    /// The menu is a first-run surface too, and it must not contradict the card.
    ///
    /// `setupHints` is shown exactly while a permission is still missing — the
    /// setup phase, the same minutes the screenshot was taken in. The menu used
    /// to decide this line for itself, from a ready model and a cold engine
    /// alone, and so it announced "Preparing the model for dictation…" about an
    /// engine residency had put to rest with nothing running: the photographed
    /// defect, one file away from where it was fixed. Whatever the menu says
    /// about the model is now said by the card type, which is handed all three
    /// facts and has told the truth since 0.8.2.
    func testTheMenuNeverNarratesPreparationThatIsNotHappening() {
        let ready = ModelState.ready(directory: URL(fileURLWithPath: "/tmp/model"))

        let resting = ModelStatus.make(
            state: ready,
            preparation: .make(phase: .idle, elapsed: 0),
            place: .settings,
            isEngineReady: false,
            isPreparingEngine: false
        )
        XCTAssertNil(
            resting.setupLine,
            """
            The menu says “\(resting.setupLine ?? "")” about an engine that is \
            resting with nothing running, while the card next to it says \
            “\(resting.title)” — “\(resting.detail ?? "")”.
            """
        )

        let loaded = ModelStatus.make(
            state: ready,
            place: .settings,
            isEngineReady: true,
            isPreparingEngine: false
        )
        XCTAssertNil(loaded.setupLine, "a loaded engine asks nothing of anyone")

        // The one moment the menu does speak about preparation is the one where
        // preparation is running, and then it names the step it is on.
        let preparing = ModelStatus.make(
            state: ready,
            preparation: .make(phase: .loadingRecognizer, elapsed: 1),
            place: .settings,
            isEngineReady: false,
            isPreparingEngine: true
        )
        XCTAssertEqual(
            preparing.setupLine,
            "Preparing the speech model · Step 1 of 2 · Getting ready · 1 s"
        )

        // Everything the person must act on still has its line and its button.
        let missing = ModelStatus.make(state: .notInstalled, place: .settings, downloadMegabytes: 586)
        XCTAssertEqual(missing.setupLine, "Speech model not installed")
        XCTAssertEqual(missing.actions, [.install])
    }

    // MARK: - The bar itself

    /// Condition A or condition B, measured as one thing.
    private func assertSetupClearsTheBar(
        _ screen: SetupScreen,
        within budget: Duration = .seconds(3),
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now + budget
        while clock.now < deadline {
            // Both, in one wait. The screen can open the way through the instant
            // the files become usable while the first engine load is still
            // running — which is legitimate, the menu says so in words and it
            // ends by itself — so waiting only for the button would time the two
            // halves of the first run against different clocks.
            if screen.canAdvance, screen.state.isDictationReady { break }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(
            screen.canAdvance,
            """
            The setup screen spent \(budget) unable to advance, waiting for work \
            nobody is doing. Only quitting the app clears this.
            \(screen.report)
            """,
            file: file,
            line: line
        )

        XCTAssertTrue(
            screen.model.isDone,
            """
            Start is open and the row of the speech model above it is not ticked.
            \(screen.report)
            """,
            file: file,
            line: line
        )

        // Letting them past the screen is only half of a first run. The next
        // thing they do is hold the key, and the app's own readiness — the same
        // predicate that decides whether the menu still shows setup hints — has
        // to accept it. Otherwise the deadlock simply moved one screen later.
        XCTAssertTrue(
            screen.state.isDictationReady,
            """
            The setup screen let them through to a key press that will be refused.
            \(screen.report)
            """,
            file: file,
            line: line
        )
    }

    // MARK: - Helpers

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

    /// Let the launch task finish before the test changes the world under it.
    ///
    /// Launch reads the disk and then applies the standing preparation rule
    /// once. A test that installs the model while that is still in flight would
    /// be measuring the launch path instead of the one it means to measure.
    private func settleLaunch(
        state: AppState,
        recognizer: ReadinessControlledRecognizer
    ) async throws {
        for _ in 0..<60 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(state.isEngineReady, "nothing to prepare before the model exists")
        let prepares = await recognizer.prepares
        XCTAssertEqual(prepares, 0, "the engine was not asked to load a model that is not there")
    }
}

/// Welcome as the person sees it: the row of the speech model, and Start.
///
/// Built from the calls `WelcomePage` makes, so the test cannot pass on a
/// screen the app would not actually draw.
@MainActor
private struct SetupScreen {
    let state: AppState

    var card: ModelStatus {
        ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .onboarding,
            downloadMegabytes: state.remainingDownloadMegabytes,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine
        )
    }

    var model: WelcomeModel { WelcomeModel(state.modelState, status: card) }

    /// Start waits for what the person gives and for the files, and never for
    /// the engine: waiting for it is what stranded 0.8.1 and 0.8.2.
    var canAdvance: Bool {
        WelcomeExit(
            isAgain: false,
            hearsYou: state.microphoneGranted,
            typesForYou: state.accessibilityGranted,
            knowsTheWords: state.modelState.isReady
        ) == .tryDictation
    }

    var report: String {
        """
        model:  “\(model.hint)”  \(model.isDone ? "done" : "not done")
        Start \(canAdvance ? "enabled" : "disabled")
        modelState=\(String(describing: state.modelState)) \
        isEngineReady=\(state.isEngineReady) \
        isPreparingEngine=\(state.isPreparingEngine) \
        hasEngineBeenReady=\(state.hasEngineBeenReady) \
        microphone=\(state.microphoneGranted) accessibility=\(state.accessibilityGranted) \
        preparation=\(String(describing: state.enginePreparation.phase))
        """
    }
}

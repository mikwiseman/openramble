import DictationCore
import LocalASR
import SwiftUI
import XCTest

/// First-start onboarding (including live Try-It beat), versioned What's New
/// for updating users, hardware filtering, and ungated Sleeping Goose whisper check.
@MainActor
final class WindowFirstRunTests: XCTestCase {
    private var harness: AppHarness!
    private var language = AppLanguage.english

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        L10n.shared.language = language
    }

    // MARK: - Fresh install vs. updating user

    func testFreshInstallInitializesMilestoneSoNewUsersAreNotDoubleOnboarded() {
        let state = harness.makeState()
        XCTAssertFalse(state.isPastTheFirstRun())
        XCTAssertEqual(harness.defaults.string(forKey: WhatsNew.key), WhatsNew.currentMilestone)
        XCTAssertTrue(state.pendingTries.isEmpty)

        state.finishOnboarding()
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertTrue(state.pendingTries.isEmpty)

        // Next launch as a returning user still does not show What's New for this same milestone.
        let relaunched = harness.makeState()
        XCTAssertTrue(relaunched.isPastTheFirstRun())
        XCTAssertTrue(relaunched.pendingTries.isEmpty)
    }

    func testNewUserFlowReachesAndCompletesLiveFirstSentenceTryItStepDuringSetup() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertFalse(state.isPastTheFirstRun())

        // With mic + Accessibility + speech model ready, WelcomeExit advances into Try-It.
        XCTAssertEqual(
            WelcomeExit(
                isAgain: false,
                hearsYou: state.microphoneGranted,
                typesForYou: state.accessibilityGranted,
                knowsTheWords: state.modelState.isReady
            ),
            .tryDictation
        )
        let window = WindowModel()
        window.go(to: .welcome)
        XCTAssertEqual(window.welcomeStage, .setup)

        // Advance to live Try-It beat inside setup.
        window.welcomeStage = .tryIt
        XCTAssertEqual(WelcomeTrialRules.mode(accessibilityGranted: state.accessibilityGranted), .dictation)
        XCTAssertFalse(WelcomeTrialRules.hasFirstSentence(window.welcomeTrialText))

        // Real dictation runs while inside setup and produces the first sentence.
        harness.transcription.text = "Hello Ramble, this is my first sentence."
        harness.monitor.onPress?()
        try await wait("dictation starts") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await wait("first sentence lands") {
            state.dictationState == .idle && state.lastDictation?.insertedText.isEmpty == false
        }

        let landed = try XCTUnwrap(state.lastDictation?.insertedText)
        window.welcomeTrialText = landed
        XCTAssertTrue(WelcomeTrialRules.hasFirstSentence(window.welcomeTrialText))

        // Finishing setup lands on Home with onboarding complete and no What's New card.
        state.finishOnboarding()
        window.go(to: .home)
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertTrue(state.pendingTries.isEmpty)
        XCTAssertEqual(window.welcomeStage, .setup, "leaving Welcome resets its stage")
        XCTAssertEqual(window.welcomeTrialText, "")
    }

    func testNewUserCanTryInSetupVoiceNoteWhenAccessibilityWasSkipped() async throws {
        try harness.installModelMarker()
        harness.permissions.accessibilityGranted = false
        let state = harness.makeState()
        state.refreshPermissions()
        await state.refreshModelState()

        XCTAssertTrue(state.microphoneGranted)
        XCTAssertFalse(state.accessibilityGranted)
        XCTAssertTrue(state.modelState.isReady)

        let exit = WelcomeExit(
            isAgain: false,
            hearsYou: state.microphoneGranted,
            typesForYou: state.accessibilityGranted,
            knowsTheWords: state.modelState.isReady
        )
        XCTAssertEqual(exit, .tryWithoutTyping)
        XCTAssertTrue(exit.canEnterTryIt)
        XCTAssertEqual(WelcomeTrialRules.mode(accessibilityGranted: false), .voiceNote)

        let leadBefore = WelcomeTrialRules.lead(
            mode: .voiceNote, hasSentence: false, dictationState: .idle,
            isHandsFree: false, hotkeyInSentence: "Right Command", hotkeyShort: "Right ⌘"
        )
        let leadAfter = WelcomeTrialRules.lead(
            mode: .voiceNote, hasSentence: true, dictationState: .idle,
            isHandsFree: false, hotkeyInSentence: "Right Command", hotkeyShort: "Right ⌘"
        )
        XCTAssertTrue(leadBefore.contains("Accessibility"))
        XCTAssertTrue(leadAfter.contains("That is how it works"))
    }

    func testWelcomeTrialTakeRejectsOtherAppsAndUnfocusedStarts() {
        let ownPID: Int32 = 420
        let otherPID: Int32 = 999
        let otherSession = DictationSessionID()
        let unfocusedSession = DictationSessionID()
        let voiceNoteSession = DictationSessionID()
        let scratchpadSession = DictationSessionID()
        let lateOtherSession = DictationSessionID()
        let followUpOtherSession = DictationSessionID()

        var tracker = WelcomeTrialTake()

        // Dictating into another app while Welcome is visible must not be treated
        // as a scratchpad take, even if SwiftUI still reports the editor focused.
        tracker.observe(
            state: .listening, session: otherSession, mode: .dictation,
            padFocused: true, targetPID: otherPID, ownPID: ownPID
        )
        XCTAssertFalse(tracker.isActive(dictationState: .listening, currentSession: otherSession))
        XCTAssertFalse(tracker.acceptsCompletion(session: otherSession, targetPID: otherPID, ownPID: ownPID))

        // Dictating in Ramble outside the scratchpad does not qualify either.
        tracker.observe(
            state: .listening, session: unfocusedSession, mode: .dictation,
            padFocused: false, targetPID: ownPID, ownPID: ownPID
        )
        XCTAssertFalse(tracker.isActive(dictationState: .listening, currentSession: unfocusedSession))
        XCTAssertFalse(tracker.acceptsCompletion(session: unfocusedSession, targetPID: ownPID, ownPID: ownPID))

        // Accessibility-off voice-note mode does not mirror hotkey dictations.
        tracker.observe(
            state: .listening, session: voiceNoteSession, mode: .voiceNote,
            padFocused: true, targetPID: ownPID, ownPID: ownPID
        )
        XCTAssertFalse(tracker.isActive(dictationState: .listening, currentSession: voiceNoteSession))
        XCTAssertFalse(tracker.acceptsCompletion(session: voiceNoteSession, targetPID: ownPID, ownPID: ownPID))

        // A take that genuinely began in the focused scratchpad is accepted.
        tracker.observe(
            state: .preparing, session: scratchpadSession, mode: .dictation,
            padFocused: true, targetPID: ownPID, ownPID: ownPID
        )
        XCTAssertTrue(tracker.isActive(dictationState: .listening, currentSession: scratchpadSession))
        XCTAssertFalse(tracker.isActive(dictationState: .idle, currentSession: nil))
        XCTAssertTrue(tracker.acceptsCompletion(session: scratchpadSession, targetPID: ownPID, ownPID: ownPID))

        // A later take in another app cannot reuse the earlier scratchpad session.
        XCTAssertFalse(tracker.acceptsCompletion(session: followUpOtherSession, targetPID: otherPID, ownPID: ownPID))

        // A late target correction to another app revokes the scratchpad claim.
        tracker.observe(
            state: .preparing, session: lateOtherSession, mode: .dictation,
            padFocused: true, targetPID: ownPID, ownPID: ownPID
        )
        XCTAssertTrue(tracker.isActive(dictationState: .preparing, currentSession: lateOtherSession))
        tracker.observe(
            state: .inserting, session: lateOtherSession, mode: .dictation,
            padFocused: true, targetPID: otherPID, ownPID: ownPID
        )
        XCTAssertFalse(tracker.isActive(dictationState: .inserting, currentSession: lateOtherSession))
        XCTAssertFalse(tracker.acceptsCompletion(session: lateOtherSession, targetPID: otherPID, ownPID: ownPID))
    }

    func testWelcomeTrialTakeRevokesWhenFocusLeavesScratchpad() {
        let ownPID: Int32 = 420
        let session = DictationSessionID()
        var tracker = WelcomeTrialTake()

        tracker.observe(
            state: .preparing, session: session, mode: .dictation,
            padFocused: true, targetPID: ownPID, ownPID: ownPID
        )
        XCTAssertTrue(tracker.isActive(dictationState: .listening, currentSession: session))

        tracker.observe(
            state: .listening, session: session, mode: .dictation,
            padFocused: false, targetPID: ownPID, ownPID: ownPID
        )
        XCTAssertFalse(tracker.isActive(dictationState: .listening, currentSession: session))
        XCTAssertFalse(tracker.acceptsCompletion(session: session, targetPID: ownPID, ownPID: ownPID))
    }

    func testCardAndScreenNoteShareTheDayAcrossLaunches() async throws {
        harness.permissions.microphoneGranted = true
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set("0.80", forKey: WhatsNew.key)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let state = harness.makeState()
        state.voiceOfferClock = { now }
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertEqual(state.pendingTries, [.screen, .lips])
        state.showedRelease(.screen)
        state.dismissWhatsNewCard()
        XCTAssertEqual(state.screenRecordingHint, .done, "The same invitation must not return beside Record.")
        XCTAssertFalse(state.canShowScreenTip)
        let next = harness.makeState()
        next.voiceOfferClock = { now + 60 }
        XCTAssertTrue(next.isPastTheFirstRun())
        XCTAssertEqual(next.pendingTries, [.lips])
        XCTAssertEqual(next.screenRecordingHint, .done)
        XCTAssertFalse(next.voiceOfferState.canSuggest(at: now + 60))
        XCTAssertTrue(next.voiceOfferState.canSuggest(at: now + 86_400))
        let model = WindowModel()
        model.carryOut(.whatsNew)
        XCTAssertTrue(model.isWhatsNewPresented)
        model.pendingAfterWhatsNew = .voiceControl
        model.isWhatsNewPresented = false
        model.finishWhatsNewDismissal()
        XCTAssertTrue(model.isVoiceControlPresented)
        XCTAssertNil(model.pendingAfterWhatsNew)
    }

    /// In a small window 143 points are left for it under the sentence, and its
    /// button is what it is there for.
    func testTheCardIsLowEnoughForASmallWindow() {
        let state = harness.makeState(), window = WindowModel()
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            let card = WhatsNewCard(state: state, window: window, feature: .screen).frame(width: 620)
            let height = NSHostingView(rootView: card).fittingSize.height
            XCTAssertGreaterThan(height, 60)
            XCTAssertLessThanOrEqual(height, 143, language.rawValue)
        }
    }

    func testMilestoneComparisonAndDowngradeSafety() {
        XCTAssertTrue(ReleaseTry.isOlder(nil, than: "0.70"))
        XCTAssertTrue(ReleaseTry.isOlder("", than: "0.70"))
        XCTAssertTrue(ReleaseTry.isOlder("0.69", than: "0.70"))
        XCTAssertTrue(ReleaseTry.isOlder("0.69.9", than: "0.70"))
        XCTAssertFalse(ReleaseTry.isOlder("0.70", than: "0.70"))
        XCTAssertFalse(ReleaseTry.isOlder("0.70.0", than: "0.70"))
        XCTAssertFalse(ReleaseTry.isOlder("0.71", than: "0.70"))
        XCTAssertFalse(ReleaseTry.isOlder("0.100", than: "0.70"))

        // Returning to an older build must not re-show or downgrade a higher milestone.
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set("0.99", forKey: WhatsNew.key)
        let state = harness.makeState()
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertTrue(state.pendingTries.isEmpty)
        XCTAssertEqual(harness.defaults.string(forKey: WhatsNew.key), "0.99")
    }

    func testUnavailableTriesAndPermissionRoutes() {
        XCTAssertEqual(Situation.rows(voices: false, systemAudio: false, controls: false),
                       [.quiet, .screen, .languages, .name, .file])
        XCTAssertEqual(Situation.rows(voices: true, systemAudio: true, controls: true).count, 8)
        var facts = AroundFacts()
        XCTAssertEqual(facts.trying(.whisper), .setting(.permissions))
        facts.hearsYou = true
        XCTAssertEqual(facts.trying(.languages), .setting(.speechModel))
        facts.knowsTheWords = true
        XCTAssertEqual(facts.trying(.whisper), .tryIt(.whisper))
        XCTAssertEqual(facts.trying(.languages), .tryIt(.languages))
    }

    // MARK: - Existing FirstRun invariants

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

    func testRestoredWordsWithoutPreferencesOrHistorySkipWelcome() throws {
        let words = [DictionaryReplacement(spoken: "red reed", written: "RedReed")]
        try harness.makeState().write(words: words, snippets: nil)
        let restored = harness.makeState()
        XCTAssertFalse(restored.hasCompletedOnboarding)
        XCTAssertTrue(restored.isPastTheFirstRun())
        XCTAssertEqual(harness.defaults.string(forKey: WhatsNew.key), WhatsNew.currentMilestone)
        XCTAssertEqual(restored.replacements, words)
        XCTAssertTrue(restored.hasCompletedOnboarding)
    }

    func testARecordingIsSomethingSaidAsWell() throws {
        try MeetingStore(root: AppPaths(root: harness.root).recordings()).write(MeetingRecordingMetadata(
            startedAt: Date(), duration: 5, title: "Plans", systemAudio: SystemAudioSummary(wasRequested: false)
        ))
        XCTAssertTrue(harness.makeState().isPastTheFirstRun())
    }

    private func wait(
        _ what: String, seconds: Int = 3, file: StaticString = #filePath, line: UInt = #line, until isDone: () -> Bool
    ) async throws {
        for _ in 0..<200 * seconds {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }
}

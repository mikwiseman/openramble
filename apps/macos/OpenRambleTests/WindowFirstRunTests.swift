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
        XCTAssertFalse(state.showsWhatsNewCard)

        state.finishOnboarding()
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertFalse(state.showsWhatsNewCard)

        // Next launch as a returning user still does not show What's New for this same milestone.
        let relaunched = harness.makeState()
        XCTAssertTrue(relaunched.isPastTheFirstRun())
        XCTAssertFalse(relaunched.showsWhatsNewCard)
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
        XCTAssertFalse(state.showsWhatsNewCard)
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

    func testUpdatingUserSeesWhatsNewOnceDismissPersistsMilestoneAndHelpReopensIt() {
        // Returning user from an older release (no stored milestone yet).
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let state = harness.makeState()
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertTrue(state.showsWhatsNewCard)
        XCTAssertNil(
            harness.defaults.string(forKey: WhatsNew.key),
            "must NOT persist milestone automatically before explicit dismiss or viewing the sheet"
        )

        // Explicit dismiss persists milestone and hides card.
        state.dismissWhatsNewCard()
        XCTAssertFalse(state.showsWhatsNewCard)
        XCTAssertEqual(harness.defaults.string(forKey: WhatsNew.key), WhatsNew.currentMilestone)

        // Subsequent launch does NOT show the card again for the same milestone.
        let nextLaunch = harness.makeState()
        XCTAssertTrue(nextLaunch.isPastTheFirstRun())
        XCTAssertFalse(nextLaunch.showsWhatsNewCard)

        // Help → What's New in Ramble permanently reopens WhatsNewSheet.
        let window = WindowModel()
        XCTAssertFalse(window.isWhatsNewPresented)
        window.carryOut(.whatsNew)
        XCTAssertTrue(window.isWhatsNewPresented)
        XCTAssertEqual(window.page, .home)
    }

    /// In a small window 143 points are left for it under the sentence, and its
    /// button is what it is there for.
    func testTheCardIsLowEnoughForASmallWindow() {
        harness.defaults.set("/lips/mouth.eyes", forKey: AppState.eyesModelPathKey)
        let state = harness.makeState(), window = WindowModel()
        XCTAssertTrue(state.aroundFacts.readsLips, "the longer one")
        for language in [AppLanguage.english, .russian] {
            L10n.shared.language = language
            let card = WhatsNewCard(state: state, window: window, offer: .tryWhisper).frame(width: 620)
            let height = NSHostingView(rootView: card).fittingSize.height
            XCTAssertGreaterThan(height, 60)
            XCTAssertLessThanOrEqual(height, 143, language.rawValue)
        }
    }

    /// One press leads to the whisper itself, where this Mac can do it. What was
    /// new before stands in the sheet, and whoever saw that isn't asked again.
    func testTheCardLeadsToTheWhisperAndOnlyOnce() async throws {
        let sheet: [WhatsNew.Feature] = [.voiceNoteVsMeeting]
        XCTAssertEqual(WhatsNew.offer(lastSeen: "0.72", canWhisper: true, features: sheet), .tryWhisper)
        XCTAssertNil(WhatsNew.offer(lastSeen: "0.72", canWhisper: false, features: sheet))
        XCTAssertEqual(WhatsNew.offer(lastSeen: "0.71", canWhisper: false, features: sheet), .sheet)
        XCTAssertNil(WhatsNew.offer(lastSeen: "0.71", canWhisper: false, features: []))
        XCTAssertNil(WhatsNew.offer(lastSeen: WhatsNew.currentMilestone, canWhisper: true, features: sheet))

        harness.permissions.microphoneGranted = true
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set("0.72", forKey: WhatsNew.key)
        try harness.installModelMarker()
        let state = harness.makeState()
        XCTAssertTrue(state.isPastTheFirstRun())
        state.refreshPermissions()
        await state.refreshModelState()
        XCTAssertEqual(state.whatsNewOffer, .tryWhisper)
        let speaks = L10n.shared.language
        L10n.shared.language = .german
        XCTAssertNil(state.whatsNewOffer, "the goose doesn't sleep there yet")
        L10n.shared.language = speaks

        state.markWhatsNewSeen()
        XCTAssertNil(state.whatsNewOffer)
        let next = harness.makeState()
        XCTAssertTrue(next.isPastTheFirstRun())
        next.refreshPermissions()
        await next.refreshModelState()
        XCTAssertNil(next.whatsNewOffer)
    }

    func testViewingWhatsNewSheetMarksMilestoneSeenAndSupportsCleanSheetHandoffToVoiceControls() {
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set("0.69", forKey: WhatsNew.key)
        let state = harness.makeState()
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertTrue(state.showsWhatsNewCard)

        // Viewing the sheet marks the milestone seen.
        state.markWhatsNewSeen()
        XCTAssertFalse(state.showsWhatsNewCard)
        XCTAssertEqual(harness.defaults.string(forKey: WhatsNew.key), WhatsNew.currentMilestone)

        // Launching Voice Controls from inside What's New hands off cleanly on sheet dismiss.
        let window = WindowModel()
        window.carryOut(.whatsNew)
        XCTAssertTrue(window.isWhatsNewPresented)
        window.pendingAfterWhatsNew = .voiceControl
        window.isWhatsNewPresented = false
        window.finishWhatsNewDismissal()
        XCTAssertTrue(window.isVoiceControlPresented)
        XCTAssertNil(window.pendingAfterWhatsNew)
    }

    func testMilestoneComparisonAndDowngradeSafety() {
        XCTAssertTrue(WhatsNew.isOlder(nil, than: "0.70"))
        XCTAssertTrue(WhatsNew.isOlder("", than: "0.70"))
        XCTAssertTrue(WhatsNew.isOlder("0.69", than: "0.70"))
        XCTAssertTrue(WhatsNew.isOlder("0.69.9", than: "0.70"))
        XCTAssertFalse(WhatsNew.isOlder("0.70", than: "0.70"))
        XCTAssertFalse(WhatsNew.isOlder("0.70.0", than: "0.70"))
        XCTAssertFalse(WhatsNew.isOlder("0.71", than: "0.70"))
        XCTAssertFalse(WhatsNew.isOlder("0.100", than: "0.70"))

        // Returning to an older build must not re-show or downgrade a higher milestone.
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set("0.99", forKey: WhatsNew.key)
        let state = harness.makeState()
        XCTAssertTrue(state.isPastTheFirstRun())
        XCTAssertFalse(state.showsWhatsNewCard)
        state.markWhatsNewSeen()
        XCTAssertEqual(harness.defaults.string(forKey: WhatsNew.key), "0.99")
    }

    func testWhatsNewCardsAreHardwareAndLanguageFiltered() {
        let fullEnglish = WhatsNew.Context(
            language: .english, canTellVoices: true, knowsVoice: false, voiceModelReady: false,
            speechModelReady: true, hasSystemAudio: true, hasMicrophone: true, canVisitCafe: false
        )
        XCTAssertEqual(
            WhatsNew.features(for: fullEnglish),
            [.cafeVoiceLock, .sleepingGooseWhisper, .voiceControls, .voiceNoteVsMeeting]
        )

        var fullRussian = fullEnglish
        fullRussian.language = .russian
        XCTAssertEqual(
            WhatsNew.features(for: fullRussian),
            [.cafeVoiceLock, .sleepingGooseWhisper, .voiceControls, .voiceNoteVsMeeting]
        )

        // Mac without diarization hardware hides Café Voice Lock.
        var noVoiceLock = fullEnglish
        noVoiceLock.canTellVoices = false
        XCTAssertEqual(
            WhatsNew.features(for: noVoiceLock),
            [.sleepingGooseWhisper, .voiceControls, .voiceNoteVsMeeting]
        )

        // The café speaks no Hebrew, and the whisper check and voice controls know
        // English and Russian only.
        var hebrew = fullEnglish
        hebrew.language = .hebrew
        XCTAssertEqual(WhatsNew.features(for: hebrew), [.voiceNoteVsMeeting])
        var german = fullEnglish
        german.language = .german
        XCTAssertEqual(WhatsNew.features(for: german), [.cafeVoiceLock, .voiceNoteVsMeeting])

        // The model of a language comes first, and only where it can be had and isn't yet.
        var canHaveMore = german
        canHaveMore.models = [.russian, .english]
        XCTAssertEqual(
            WhatsNew.features(for: canHaveMore), [.russianModel, .englishModel, .cafeVoiceLock, .voiceNoteVsMeeting]
        )
        XCTAssertEqual(WhatsNew.cardSummary(for: [.englishModel, .cafeVoiceLock]), SecondEarWords.writesEnglish)

        // Before macOS 14.2 nothing records this Mac's sound.
        for language in AppLanguage.allCases {
            let note = WhatsNew.Feature.voiceNoteVsMeeting
            XCTAssertTrue(note.summary(language: language, hasSystemAudio: false).contains("⌘N"))
            XCTAssertNotEqual(
                note.summary(language: language, hasSystemAudio: false), note.summary(language: language, hasSystemAudio: true)
            )
            XCTAssertNotEqual(
                note.title(language: language, hasSystemAudio: false), note.title(language: language, hasSystemAudio: true)
            )
        }
        XCTAssertFalse(WhatsNew.Feature.voiceNoteVsMeeting.summary(language: .english, hasSystemAudio: false).contains("meeting"))
        XCTAssertFalse(WhatsNew.Feature.voiceNoteVsMeeting.title(language: .english, hasSystemAudio: false).localizedCaseInsensitiveContains("meeting"))

        XCTAssertEqual(WhatsNewSheet.RecordDryRunMode.modes(hasSystemAudio: false), [.voiceNote])
        XCTAssertEqual(WhatsNewSheet.RecordDryRunMode.modes(hasSystemAudio: true), [.voiceNote, .meeting])

        // Declined or unheard Mac sound links to Permissions; unsupported Macs stay on voice notes and Recordings.
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.voiceNote.settingsDestination(onlyMe: false, systemAudio: .declined),
            .setting(.permissions)
        )
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.voiceNote.settingsDestination(onlyMe: false, systemAudio: .unheard),
            .setting(.permissions)
        )
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.voiceNote.settingsDestination(onlyMe: false, systemAudio: .unsupported),
            .settings(.recordings)
        )
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.voiceNote.settingsDestination(onlyMe: false, systemAudio: .notChecked),
            .settings(.recordings)
        )
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.voiceNote.settingsDestination(onlyMe: true, systemAudio: .declined),
            .setting(.whoIsHeard)
        )
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.voiceNote.permissionsSettings(onlyMe: true, systemAudio: .declined),
            .setting(.permissions)
        )
        XCTAssertNil(
            WhatsNewSheet.RecordDryRunMode.voiceNote.permissionsSettings(onlyMe: false, systemAudio: .declined)
        )
        XCTAssertNil(
            WhatsNewSheet.RecordDryRunMode.voiceNote.permissionsSettings(onlyMe: true, systemAudio: .unsupported)
        )
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.meeting.settingsDestination(onlyMe: true, systemAudio: .unheard),
            .setting(.permissions)
        )
        XCTAssertEqual(
            WhatsNewSheet.RecordDryRunMode.meeting.settingsDestination(onlyMe: true, systemAudio: .working),
            .settings(.recordings)
        )

        // Card hides cleanly during active dictation, recording, or critical NeedCard.
        for taking in [false, true] {
            for recording in [false, true] {
                for needsHelp in [false, true] {
                    XCTAssertEqual(
                        WhatsNew.cardVisible(isOffered: true, isTaking: taking, isRecording: recording, needsHelp: needsHelp),
                        !taking && !recording && !needsHelp
                    )
                }
            }
        }
    }

    func testSleepingGooseWhisperOneLineCheckIsUngatedWithoutVoiceLock() async throws {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        // No Voice Lock profile, no diarization model: full noisy game stays gated,
        // while the Sleeping Goose 1-line whisper check is ungated and ready.
        XCTAssertFalse(state.knowsVoice)
        XCTAssertFalse(state.canPlayGame)
        XCTAssertTrue(state.canTryWhisperOneLine)

        let runner = try XCTUnwrap(state.prepareWhisperOneLineCheck())
        XCTAssertEqual(runner.round, .whisper)
        XCTAssertEqual(runner.availableRounds, [.whisper])
        XCTAssertFalse(runner.usesVoiceLock)
        XCTAssertNotNil(state.game, "ungated whisper runner is served while active")
        XCTAssertNotNil(WhisperPair(set: runner.whisperSets.first))

        runner.leave()
        XCTAssertNil(state.game, "leaving ungated whisper check restores normal gating")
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
        XCTAssertNil(harness.defaults.string(forKey: WhatsNew.key))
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

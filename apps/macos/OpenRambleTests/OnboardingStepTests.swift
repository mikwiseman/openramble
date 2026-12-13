import AppKit
import DictationCore
import LocalASR
import SwiftUI
import XCTest

/// Onboarding is the only way for a new person to get to a working product,
/// and the place any existing user can return to from Settings to see what
/// the app does. Its rules are pure types, so every gate, button and sentence
/// is held here rather than discovered on a live screen.
@MainActor
final class OnboardingStepTests: XCTestCase {
    private let ready = ModelState.ready(directory: URL(fileURLWithPath: "/tmp/model"))

    private var everyModelState: [ModelState] {
        [
            .notInstalled,
            .downloading(receivedBytes: 0, totalBytes: 1),
            .verifying(checked: 0, total: 1),
            .repairRequired("damaged"),
            .failed(.cancelled),
            .deleting,
            ready,
        ]
    }

    private func conditions(
        microphone: Bool = true,
        accessibility: Bool = true,
        model: ModelState? = nil,
        dictationBusy: Bool = false,
        trialSucceeded: Bool = true,
        isReplay: Bool = false
    ) -> OnboardingConditions {
        OnboardingConditions(
            microphoneGranted: microphone,
            accessibilityGranted: accessibility,
            modelState: model ?? ready,
            isDictationBusy: dictationBusy,
            trialSucceeded: trialSucceeded,
            isReplay: isReplay
        )
    }

    private func reason(
        _ step: OnboardingStep,
        microphone: Bool = true,
        accessibility: Bool = true,
        model: ModelState? = nil,
        dictationBusy: Bool = false,
        trialSucceeded: Bool = true,
        isReplay: Bool = false
    ) -> String? {
        OnboardingGate.blockReason(
            step: step,
            conditions: conditions(
                microphone: microphone,
                accessibility: accessibility,
                model: model,
                dictationBusy: dictationBusy,
                trialSucceeded: trialSucceeded,
                isReplay: isReplay
            )
        )
    }

    private let keys = OnboardingTourKeys(
        dictation: "KEY-D",
        dictationKeyCap: "KEY-D-CAP",
        editSelection: "KEY-E",
        recording: "KEY-R",
        screenRecording: "KEY-S",
        lastTake: "KEY-L"
    )

    // MARK: - Steps

    func testFiveStepsAdvanceInOrder() {
        XCTAssertEqual(OnboardingStep.allCases, [.welcome, .setup, .tryIt, .tour, .ready])
        XCTAssertEqual(OnboardingStep.welcome.next, .setup)
        XCTAssertEqual(OnboardingStep.setup.next, .tryIt)
        XCTAssertEqual(OnboardingStep.tryIt.next, .tour)
        XCTAssertEqual(OnboardingStep.tour.next, .ready)
        XCTAssertNil(OnboardingStep.ready.next)
    }

    /// There is no Back button at all on the first step.
    ///
    /// A disabled button looks like it is broken, and pressing it would lead nowhere.
    func testPreviousStepsMirrorForwardOrder() {
        XCTAssertFalse(OnboardingStep.welcome.hasPrevious)
        XCTAssertNil(OnboardingStep.welcome.previous)

        XCTAssertTrue(OnboardingStep.setup.hasPrevious)
        XCTAssertEqual(OnboardingStep.setup.previous, .welcome)
        XCTAssertEqual(OnboardingStep.tryIt.previous, .setup)
        XCTAssertEqual(OnboardingStep.tour.previous, .tryIt)
        XCTAssertEqual(OnboardingStep.ready.previous, .tour)
    }

    func testTheButtonSaysWhereItLeads() {
        XCTAssertEqual(OnboardingStep.welcome.nextButtonTitle, "Get Started")
        XCTAssertEqual(OnboardingStep.setup.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.tryIt.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.tour.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.ready.nextButtonTitle, "Done")
    }

    func testProgressTextAndAccessibilityLabels() {
        XCTAssertEqual(OnboardingStep.welcome.progressText, "1 of 5")
        XCTAssertEqual(OnboardingStep.tour.progressText, "4 of 5")
        XCTAssertEqual(OnboardingStep.ready.progressText, "5 of 5")
        // "1 of 5" without the word "step" VoiceOver reads like a couple of numbers out of nowhere.
        XCTAssertEqual(OnboardingStep.welcome.progressAccessibilityLabel, "Step 1 of 5")
        XCTAssertEqual(OnboardingStep.ready.progressAccessibilityLabel, "Step 5 of 5")
    }

    /// The first button starts the download and says what it costs: it then
    /// runs while the person answers the two permission questions. A size
    /// alone tells nobody what they are agreeing to, so a line under the
    /// button says what the megabytes are.
    func testWelcomeStartsTheDownloadAndSaysWhatItIs() throws {
        XCTAssertEqual(
            OnboardingStep.welcome.continueTitle(modelState: .notInstalled, downloadMegabytes: 486),
            "Get Started · 486 MB"
        )
        XCTAssertTrue(OnboardingStep.welcome.downloadsOnContinue(modelState: .notInstalled))
        let note = try XCTUnwrap(OnboardingStep.welcome.continueNote(modelState: .notInstalled))
        XCTAssertTrue(note.contains("speech model"))
        XCTAssertTrue(note.contains("once"))
    }

    /// Only a model that is not there yet: never a second download, and never
    /// from any other step.
    func testOnlyAMissingModelIsDownloadedFromWelcome() {
        let downloading = ModelState.downloading(receivedBytes: 1, totalBytes: 2)
        for state in [ready, downloading, .verifying(checked: 1, total: 2)] {
            XCTAssertFalse(OnboardingStep.welcome.downloadsOnContinue(modelState: state))
            XCTAssertEqual(OnboardingStep.welcome.continueTitle(modelState: state, downloadMegabytes: 486), "Get Started")
            XCTAssertNil(OnboardingStep.welcome.continueNote(modelState: state))
        }
        for step in OnboardingStep.allCases where step != .welcome {
            XCTAssertFalse(step.downloadsOnContinue(modelState: .notInstalled))
            XCTAssertEqual(step.continueTitle(modelState: .notInstalled, downloadMegabytes: 486), step.nextButtonTitle)
            XCTAssertNil(step.continueNote(modelState: .notInstalled))
        }
    }

    /// A relaunch mid-setup resumes at the setup step rather than replaying the
    /// welcome step. A grant is the evidence: it survives the relaunch, and
    /// only setup produces one.
    func testSetupResumesWhereItWasLeft() {
        XCTAssertEqual(OnboardingStep.first(microphoneGranted: false, accessibilityGranted: false), .welcome)
        XCTAssertEqual(OnboardingStep.first(microphoneGranted: true, accessibilityGranted: false), .setup)
        XCTAssertEqual(OnboardingStep.first(microphoneGranted: false, accessibilityGranted: true), .setup)
    }

    // MARK: - The demo promises only what ships

    /// Hesitations and spoken corrections are removed for English and Russian
    /// speech and for no other. A demo that shows them vanishing in Greek
    /// would be showing something the app does not do.
    func testOnlyEnglishAndRussianShowWordsBeingCleanedUp() {
        for language in AppLanguage.allCases {
            XCTAssertEqual(
                OnboardingDemo.cleansUp(language),
                language == .english || language == .russian,
                "\(language)"
            )
        }
    }

    /// The sentence on the first screen is not an illustration: the shipping
    /// text pipeline, given what the demo says was spoken, produces exactly
    /// what the demo says was typed.
    func testTheShippingPipelineDoesWhatTheDemoShows() {
        // The screen sets its apostrophe as a typographer would; the pipeline
        // writes the keyboard's. The words are what is being compared.
        func keyboardApostrophes(_ text: String) -> String {
            text.replacingOccurrences(of: "’", with: "'")
        }
        for language in [AppLanguage.english, .russian] {
            let typed = TextPipeline().process(OnboardingDemo.spoken(language: language)).text
            XCTAssertEqual(
                keyboardApostrophes(typed),
                keyboardApostrophes(OnboardingDemo.typed(language: language)),
                "\(language)"
            )
        }
    }

    /// The guide's examples are held to the same rule: each pair is what the
    /// pipeline really makes of the sentence, in both languages it cleans.
    func testTheGuideShowsOnlyWhatThePipelineDoes() {
        for language in [AppLanguage.english, .russian] {
            for example in CleanUpExample.all(language: language) {
                XCTAssertEqual(
                    TextPipeline().process(example.raw).text,
                    example.cleaned,
                    "\(language): \(example.tag)"
                )
            }
        }
    }

    /// And the sentence the try-out suggests comes out visibly cleaner than
    /// it went in, which is the whole point of suggesting it.
    func testTheSuggestedSentenceComesOutCleaner() {
        for language in [AppLanguage.english, .russian] {
            let suggestion = OnboardingDemo.suggestion(language: language)
                .trimmingCharacters(in: CharacterSet(charactersIn: "“”«»„\""))
            let typed = TextPipeline().process(suggestion).text
            XCTAssertLessThan(typed.count, suggestion.count, "\(language)")
            XCTAssertFalse(typed.localizedCaseInsensitiveContains("scratch"), "\(language)")
            XCTAssertFalse(typed.contains("ээ"), "\(language)")
        }
    }

    /// Everywhere else the demo shows what holds in every language: the same
    /// words, with the punctuation nobody said. A question, so the mark is one
    /// a person can see arrive, whatever their language writes it as.
    func testOtherLanguagesShowPunctuationArrivingByItself() {
        for language in AppLanguage.allCases where !OnboardingDemo.cleansUp(language) {
            let spoken = OnboardingDemo.spoken(language: language)
            let typed = OnboardingDemo.typed(language: language)
            XCTAssertNotEqual(spoken, typed, "\(language)")
            XCTAssertEqual(spoken.last?.isPunctuation, false, "\(language): speech has no punctuation")
            XCTAssertEqual(typed.last?.isPunctuation, true, "\(language): what is typed has it")
            let letters: (String) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
            XCTAssertEqual(letters(spoken), letters(typed), "\(language): the words themselves must not change")
            XCTAssertFalse(OnboardingDemo.note(language: language).isEmpty)
            XCTAssertFalse(OnboardingDemo.suggestion(language: language).isEmpty)
        }
    }

    // MARK: - Setup: one question at a time

    func testSetupAsksForTheMicrophoneThenTypingThenTheModel() {
        XCTAssertEqual(
            OnboardingSetupTask.current(conditions(microphone: false, accessibility: false, model: .notInstalled)),
            .microphone
        )
        XCTAssertEqual(
            OnboardingSetupTask.current(conditions(microphone: true, accessibility: false, model: .notInstalled)),
            .typing
        )
        XCTAssertEqual(
            OnboardingSetupTask.current(conditions(microphone: false, accessibility: true, model: .notInstalled)),
            .microphone
        )
        XCTAssertEqual(OnboardingSetupTask.current(conditions(model: .notInstalled)), .voice)
        XCTAssertNil(OnboardingSetupTask.current(conditions()))
    }

    /// The button on the setup screen is the task in hand. Before macOS shows
    /// its own question the button says "Continue", never "Allow": the answer
    /// is given in the system's alert, not on ours.
    func testTheSetupButtonIsTheTaskInHand() {
        func action(
            _ facts: OnboardingConditions,
            asked: Bool = false,
            repairFailed: Bool = false
        ) -> OnboardingSetupAction {
            OnboardingSetupAction.current(facts, microphoneAsked: asked, typingRepairFailed: repairFailed, downloadMegabytes: 486)
        }
        let noMicrophone = conditions(microphone: false, accessibility: false, model: .notInstalled)
        XCTAssertEqual(action(noMicrophone), .askMicrophone)
        XCTAssertEqual(action(noMicrophone).title, "Continue")
        // macOS asks once. After a no, only System Settings can change the answer.
        XCTAssertEqual(action(noMicrophone, asked: true), .openMicrophoneSettings)
        XCTAssertEqual(action(noMicrophone, asked: true).title, "Open System Settings")

        let noTyping = conditions(accessibility: false, model: .notInstalled)
        XCTAssertEqual(action(noTyping), .openTypingSettings)
        XCTAssertEqual(action(noTyping).title, "Open System Settings")
        XCTAssertEqual(action(noTyping, repairFailed: true), .repairTyping)

        XCTAssertEqual(action(conditions(model: .notInstalled)), .download(megabytes: 486))
        XCTAssertEqual(action(conditions(model: .notInstalled)).title, "Download · 486 MB")
        XCTAssertEqual(action(conditions(model: .repairRequired("damaged"))), .download(megabytes: 486))
        XCTAssertEqual(action(conditions(model: .failed(.cancelled))), .retryDownload)
        XCTAssertEqual(action(conditions(model: .downloading(receivedBytes: 1, totalBytes: 2))), .wait)
        XCTAssertEqual(action(conditions(model: .verifying(checked: 1, total: 2))), .wait)
        XCTAssertEqual(action(conditions(model: .deleting)), .wait)
        XCTAssertEqual(action(conditions()), .next)
    }

    /// The button moves on only when setup is complete, and is dead only
    /// while work is in motion, with a sentence that says so.
    func testTheSetupButtonIsOnlyDeadWhileSomethingIsInMotion() {
        for microphone in [true, false] {
            for accessibility in [true, false] {
                for model in everyModelState {
                    for asked in [true, false] {
                        let facts = conditions(microphone: microphone, accessibility: accessibility, model: model)
                        let action = OnboardingSetupAction.current(
                            facts,
                            microphoneAsked: asked,
                            typingRepairFailed: false,
                            downloadMegabytes: 486
                        )
                        let reason = OnboardingGate.buttonBlockReason(
                            step: .setup,
                            conditions: facts,
                            setupAction: action,
                            isRepairingTyping: false
                        )
                        XCTAssertEqual(
                            action == .next,
                            OnboardingGate.canAdvance(step: .setup, conditions: facts),
                            "the button moves on exactly when setup is complete"
                        )
                        XCTAssertEqual(reason != nil, action == .wait, "\(facts)")
                        if let reason { XCTAssertFalse(reason.isEmpty) }
                    }
                }
            }
        }
    }

    func testARepairInProgressHoldsTheButtonAndSaysSo() {
        let facts = conditions(accessibility: false)
        XCTAssertEqual(
            OnboardingGate.buttonBlockReason(
                step: .setup,
                conditions: facts,
                setupAction: .openTypingSettings,
                isRepairingTyping: true
            ),
            "Removing the old entry and relaunching OpenRamble."
        )
    }

    /// Setup moves on by itself only when it completes under the person's eyes.
    func testSetupLeavesByItselfOnlyWhenItCompletesInFrontOfThePerson() {
        func leaves(
            step: OnboardingStep = .setup,
            was: Bool = false,
            now: Bool = true,
            replay: Bool = false,
            offer: Bool = false
        ) -> Bool {
            OnboardingGate.leavesSetupByItself(step: step, wasComplete: was, isComplete: now, isReplay: replay, hasOffer: offer)
        }
        XCTAssertTrue(leaves())
        XCTAssertFalse(leaves(was: true), "walking back to a finished screen must not throw the person forward")
        XCTAssertFalse(leaves(now: false))
        XCTAssertFalse(leaves(replay: true), "a replay is stepped through by hand")
        XCTAssertFalse(leaves(offer: true), "the Hebrew model is still on offer on this screen")
        XCTAssertFalse(leaves(step: .welcome), "a grant that lands on another screen moves nothing")
    }

    // MARK: - The typing permission, on every macOS

    /// macOS 27.3 added a second question after the switch. Earlier systems
    /// have the switch alone.
    func testTheTypingStepsFollowTheSystem() {
        func flow(_ major: Int, _ minor: Int) -> TypingPermissionFlow {
            TypingPermissionFlow.on(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
        }
        XCTAssertEqual(flow(14, 2), .oneSwitch)
        XCTAssertEqual(flow(26, 4), .oneSwitch)
        XCTAssertEqual(flow(27, 0), .oneSwitch)
        XCTAssertEqual(flow(27, 2), .oneSwitch)
        XCTAssertEqual(flow(27, 3), .switchThenScope)
        XCTAssertEqual(flow(27, 4), .switchThenScope)
        XCTAssertEqual(flow(28, 0), .switchThenScope)
        XCTAssertEqual(TypingPermissionFlow.oneSwitch.steps().count, 3)
        XCTAssertEqual(TypingPermissionFlow.switchThenScope.steps().count, 4)
    }

    /// The steps never name the pane. System Settings speaks the Mac's
    /// language, which need not be the app's, and Apple has renamed the pane
    /// twice; a name printed here would be wrong for someone.
    func testTheTypingStepsNeverNameAPaneOfSystemSettings() {
        for flow in [TypingPermissionFlow.oneSwitch, .switchThenScope] {
            for step in flow.steps(language: .english) {
                for name in ["Accessibility", "Device Control", "Privacy", "Protection"] {
                    XCTAssertFalse(step.contains(name), step)
                }
            }
            XCTAssertEqual(flow.steps().last, "This window comes back by itself.")
        }
    }

    // MARK: - The tour

    func testEveryTourTopicBelongsToExactlyOneGroup() {
        let grouped = OnboardingTourTopic.Group.allCases.flatMap(\.topics)
        XCTAssertEqual(grouped, OnboardingTourTopic.allCases)
        XCTAssertEqual(OnboardingTourTopic.allCases.count, 10)
    }

    /// Every sentence that names a shortcut names the person's own, in every
    /// language: a translation that dropped the placeholder would send people
    /// looking for a key that is not there.
    func testTheTourNamesThePersonsOwnShortcutsInEveryLanguage() {
        for language in AppLanguage.allCases {
            func detail(_ topic: OnboardingTourTopic) -> String { topic.detail(keys, language: language) }
            XCTAssertTrue(detail(.handsFree).contains("KEY-D"), "\(language)")
            XCTAssertTrue(detail(.editByVoice).contains("KEY-E"), "\(language)")
            XCTAssertTrue(detail(.calls).contains("KEY-R"), "\(language)")
            XCTAssertTrue(detail(.screen).contains("KEY-S"), "\(language)")
            XCTAssertTrue(detail(.history).contains("KEY-L"), "\(language)")
            XCTAssertTrue(detail(.history).contains("⌘K"), "\(language)")
            for topic in OnboardingTourTopic.allCases {
                XCTAssertFalse(topic.title(language: language).isEmpty, "\(language) \(topic)")
                XCTAssertFalse(detail(topic).isEmpty, "\(language) \(topic)")
                XCTAssertFalse(detail(topic).contains("%"), "\(language) \(topic): an unfilled placeholder")
            }
            for group in OnboardingTourTopic.Group.allCases {
                XCTAssertFalse(group.title(language: language).isEmpty)
            }
            for step in OnboardingStep.allCases {
                XCTAssertFalse(step.title(language: language).isEmpty)
            }
            for task in OnboardingSetupTask.allCases {
                XCTAssertFalse(task.title(language: language).isEmpty)
            }
        }
    }

    func testClearedShortcutsLeadToSettingsInsteadOfShowingInactiveKeys() {
        var cleared = keys
        cleared.editSelection = nil
        cleared.recording = nil
        cleared.screenRecording = nil
        cleared.lastTake = nil
        for language in AppLanguage.allCases {
            for topic in [OnboardingTourTopic.calls, .screen, .history, .editByVoice] {
                let hint = topic.detail(cleared, language: language)
                XCTAssertTrue(hint.contains(L10n.tr("Shortcuts", language: language)), "\(language) \(topic)")
                XCTAssertTrue(hint.contains(language.isRightToLeft ? "←" : "→"))
                XCTAssertFalse(hint.contains("KEY-"))
                XCTAssertFalse(hint.contains("%@"))
            }
        }
    }

    /// "Send it" and "scratch that" are spoken commands, and those exist for
    /// English and Russian speech only. The tour says so by not saying it.
    func testTheTourPromisesSpokenCommandsOnlyWhereTheyExist() {
        XCTAssertTrue(OnboardingTourTopic.cleanUp.detail(keys, language: .english).contains("scratch that"))
        XCTAssertTrue(OnboardingTourTopic.developers.detail(keys, language: .english).contains("send it"))
        for language in AppLanguage.allCases where !OnboardingDemo.cleansUp(language) {
            let cleanUp = OnboardingTourTopic.cleanUp.detail(keys, language: language)
            let developers = OnboardingTourTopic.developers.detail(keys, language: language)
            XCTAssertEqual(
                cleanUp,
                L10n.tr("Just talk. Punctuation and capital letters arrive by themselves, and your wording stays yours.", language: language)
            )
            XCTAssertEqual(
                developers,
                L10n.tr("One click lets Claude, Codex or Antigravity learn your names and publish finished recordings.", language: language)
            )
        }
    }

    /// Where the app lives is said for the place the person chose, and a
    /// Dock-only app is never said to be in the menu bar.
    func testTheLastScreenSaysWhereTheAppActuallyLives() {
        XCTAssertTrue(OnboardingHome.sentence(for: .both, language: .english).contains("menu bar"))
        XCTAssertTrue(OnboardingHome.sentence(for: .both, language: .english).contains("Dock"))
        XCTAssertTrue(OnboardingHome.sentence(for: .menuBar, language: .english).contains("menu bar"))
        XCTAssertFalse(OnboardingHome.sentence(for: .menuBar, language: .english).contains("Dock"))
        XCTAssertFalse(OnboardingHome.sentence(for: .dock, language: .english).contains("menu bar"))
        for presence in AppPresence.allCases {
            // The menu bar's end follows the language; "right" would be wrong in Hebrew.
            XCTAssertFalse(OnboardingHome.sentence(for: presence, language: .english).contains("right"))
        }
    }

    // MARK: - Replay from Settings

    /// Starting onboarding again from Settings always opens at Step 1 (.welcome)
    /// in replay mode, even when permissions and the model are already ready.
    func testReplayFromSettingsStartsAtWelcomeWithUniqueRequests() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        let state = harness.makeState()

        XCTAssertNil(state.onboardingLaunchRequest)

        state.startOnboardingReplay()
        let first = try XCTUnwrap(state.onboardingLaunchRequest)
        XCTAssertEqual(first.step, .welcome)
        XCTAssertTrue(first.isReplay)

        state.startOnboardingReplay()
        let second = try XCTUnwrap(state.onboardingLaunchRequest)
        XCTAssertEqual(second.step, .welcome)
        XCTAssertTrue(second.isReplay)
        XCTAssertNotEqual(first.id, second.id, "repeated clicks must produce a fresh request")
    }

    /// In replay mode, returning users can step past the try-out without
    /// speaking again, and can jump straight to any screen via the progress blocks.
    func testReplayModeAllowsFreeNavigationAcrossAllSteps() {
        let replayReady = conditions(trialSucceeded: false, isReplay: true)
        XCTAssertNil(OnboardingGate.blockReason(step: .tryIt, conditions: replayReady))
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .tour, conditions: replayReady))
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .ready, conditions: replayReady))
        XCTAssertTrue(OnboardingGate.canJump(from: .ready, to: .welcome, conditions: replayReady))
        XCTAssertFalse(OnboardingGate.canJump(from: .tour, to: .tour, conditions: replayReady))
    }

    /// On first launch, jumping forward past an incomplete setup or unfinished
    /// try-out is prevented, while jumping back is always allowed when idle.
    func testFirstRunJumpingRespectsGates() {
        let fresh = conditions(microphone: false, accessibility: false, model: .notInstalled, trialSucceeded: false)
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .setup, conditions: fresh))
        XCTAssertFalse(OnboardingGate.canJump(from: .welcome, to: .tryIt, conditions: fresh))
        XCTAssertFalse(OnboardingGate.canJump(from: .welcome, to: .tour, conditions: fresh))
        XCTAssertTrue(OnboardingGate.canJump(from: .setup, to: .welcome, conditions: fresh))

        let readyBeforeTry = conditions(trialSucceeded: false, isReplay: false)
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .tryIt, conditions: readyBeforeTry))
        XCTAssertFalse(OnboardingGate.canJump(from: .tryIt, to: .tour, conditions: readyBeforeTry))
        XCTAssertTrue(OnboardingGate.canJump(from: .tryIt, to: .welcome, conditions: readyBeforeTry))

        let busy = conditions(dictationBusy: true, isReplay: true)
        XCTAssertFalse(OnboardingGate.canJump(from: .tryIt, to: .welcome, conditions: busy))
        XCTAssertFalse(OnboardingGate.canJump(from: .tryIt, to: .tour, conditions: busy))
    }

    // MARK: - Who lets in next

    func testUnblockedStepsNeverRefuseAdvanceWhenIdle() {
        for step in [OnboardingStep.welcome, .tour, .ready] {
            XCTAssertNil(reason(step, microphone: false, accessibility: false, model: .notInstalled, trialSucceeded: false))
        }
    }

    /// The sentence names the way out by the word on its button.
    func testTryItRequiresTrialOrSkipOnFirstRun() {
        XCTAssertEqual(
            reason(.tryIt, trialSucceeded: false),
            "Say a few words first, or press “Skip”."
        )
        XCTAssertNil(reason(.tryIt, trialSucceeded: true))
    }

    // MARK: - Permissions, in the person's words

    /// "Typing", never "Accessibility": the person is told what the
    /// permission is for, in a word that is the same on every macOS.
    func testMissingPermissionsAreExplainedByWhatTheyAreFor() {
        XCTAssertEqual(
            reason(.setup, microphone: false, accessibility: false),
            "Two permissions to go: the microphone, then typing."
        )
        XCTAssertEqual(
            reason(.setup, microphone: false, accessibility: true),
            "The microphone is still off for OpenRamble."
        )
        XCTAssertEqual(reason(.setup, microphone: true, accessibility: false), "One permission to go: typing.")
    }

    func testSetupPassesWhenPermissionsAndModelAreReady() {
        XCTAssertNil(reason(.setup, microphone: true, accessibility: true))
        XCTAssertTrue(
            OnboardingGate.canAdvance(step: .setup, conditions: conditions())
        )
    }

    // MARK: - A running take

    /// A running take is the one thing that speaks over the step's own reason.
    ///
    /// It ends by itself, or by the "Cancel Dictation" button standing next to
    /// the disabled one, so it is a legitimate thing to be held by.
    func testARunningDictationOutranksEveryStepsOwnReason() {
        for step in OnboardingStep.allCases {
            for replay in [false, true] {
                XCTAssertEqual(
                    reason(step, dictationBusy: true, isReplay: replay),
                    "Finish or cancel the current dictation first."
                )
                XCTAssertEqual(
                    OnboardingGate.buttonBlockReason(
                        step: step,
                        conditions: conditions(dictationBusy: true, isReplay: replay),
                        setupAction: .next,
                        isRepairingTyping: false
                    ),
                    "Finish or cancel the current dictation first."
                )
            }
        }
    }

    // MARK: - Model

    func testModelStatesExplainBlockReason() {
        XCTAssertEqual(
            reason(.setup, model: .notInstalled),
            "Download the speech model first. Without it OpenRamble cannot understand speech."
        )
        XCTAssertEqual(
            reason(.setup, model: .downloading(receivedBytes: 1, totalBytes: 2)),
            "The speech model is still downloading."
        )
        XCTAssertEqual(
            reason(.setup, model: .verifying(checked: 1, total: 12)),
            "The download is being checked."
        )
        XCTAssertEqual(
            reason(.setup, model: .repairRequired("damaged")),
            "The speech model is damaged. Download it again."
        )
        XCTAssertEqual(
            reason(.setup, model: .failed(.download("no network"))),
            "The download stopped. Try again."
        )
        XCTAssertEqual(reason(.setup, model: .deleting), "The speech model is being removed.")
    }

    /// Usable files are the whole model requirement.
    func testReadyModelPassesSetup() {
        XCTAssertNil(reason(.setup, model: ready))
    }

    /// At no point is a disabled button left without explanation.
    func testEveryDisabledContinueButtonExplainsWhy() {
        for step in OnboardingStep.allCases {
            for microphone in [true, false] {
                for accessibility in [true, false] {
                    for model in everyModelState {
                        for replay in [false, true] {
                            let facts = conditions(
                                microphone: microphone,
                                accessibility: accessibility,
                                model: model,
                                isReplay: replay
                            )
                            let blocked = !OnboardingGate.canAdvance(step: step, conditions: facts)
                            let text = OnboardingGate.blockReason(step: step, conditions: facts)
                            XCTAssertEqual(
                                blocked,
                                text?.isEmpty == false,
                                "step \(step) (replay=\(replay)) must explain why it doesn't let in"
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Layout

    /// The height a screen asks for at the window's width.
    private func naturalHeight(_ view: OnboardingView) -> CGFloat {
        let controller = NSHostingController(
            rootView: view
                .fixedSize(horizontal: false, vertical: true)
                .followingInterfaceLanguage()
        )
        return controller.sizeThatFits(in: CGSize(width: OnboardingView.windowSize.width, height: 10_000)).height
    }

    /// The window is a fixed 780 × 680, so a screen that asks for more is cut
    /// off. Every step, every state of setup and every tour topic has to fit,
    /// in every language: German and Finnish run long, Greek runs wide, and
    /// nobody checks all twenty-six by eye.
    func testEveryScreenFitsTheWindowInEveryLanguage() async throws {
        defer { L10n.shared.language = .english }
        var harnesses: [AppHarness] = []
        defer { harnesses.forEach { $0.tearDown() } }
        func makeState(microphone: Bool, accessibility: Bool, model: Bool) async throws -> AppState {
            let harness = try AppHarness()
            harnesses.append(harness)
            harness.permissions.microphoneGranted = microphone
            harness.permissions.accessibilityGranted = accessibility
            if model { try harness.installModelMarker() }
            let state = harness.makeState()
            await state.refreshModelState()
            state.refreshPermissions()
            return state
        }
        let fresh = try await makeState(microphone: false, accessibility: false, model: false)
        let refused = try await makeState(microphone: false, accessibility: false, model: false)
        harnesses.last?.microphonePermissionFlow.requestResult = false
        refused.requestMicrophone()
        for _ in 0..<200 where !refused.microphoneRefused {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(refused.microphoneRefused)
        let typing = try await makeState(microphone: true, accessibility: false, model: false)
        let voice = try await makeState(microphone: true, accessibility: true, model: false)
        let ready = try await makeState(microphone: true, accessibility: true, model: true)

        for language in AppLanguage.allCases {
            L10n.shared.language = language
            var screens: [(String, OnboardingView)] = [
                ("welcome", OnboardingView(state: fresh, step: .welcome, height: nil, onFinish: {})),
                ("microphone", OnboardingView(state: fresh, step: .setup, height: nil, onFinish: {})),
                ("microphone refused", OnboardingView(state: refused, step: .setup, height: nil, onFinish: {})),
                ("typing", OnboardingView(state: typing, step: .setup, height: nil, onFinish: {})),
                ("speech model", OnboardingView(state: voice, step: .setup, height: nil, onFinish: {})),
                ("setup done", OnboardingView(state: ready, step: .setup, isReplay: true, height: nil, onFinish: {})),
                ("try it", OnboardingView(state: ready, step: .tryIt, height: nil, onFinish: {})),
                ("ready", OnboardingView(state: ready, step: .ready, height: nil, onFinish: {})),
            ]
            for topic in OnboardingTourTopic.allCases {
                screens.append((
                    "tour \(topic)",
                    OnboardingView(state: ready, step: .tour, isReplay: true, topic: topic, height: nil, onFinish: {})
                ))
            }
            for (name, screen) in screens {
                XCTAssertLessThanOrEqual(
                    naturalHeight(screen),
                    OnboardingView.windowSize.height,
                    "\(language.rawValue): \(name) is taller than the window"
                )
            }
        }
    }

    /// A mark is not text. Shapes mirror in a language written from the right
    /// unless they say otherwise, and the mark in the window has to be the one
    /// on the Dock.
    func testTheMarkIsTheSameInEveryLanguage() {
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        for (index, height) in Skyline.peak.enumerated() {
            let bar = BrandMarkShape(column: index, height: CGFloat(height))
            XCTAssertEqual(bar.layoutDirectionBehavior, .fixed)
            let bounds = bar.path(in: rect).boundingRect
            XCTAssertEqual(bounds.minX, CGFloat(index * 6))
            XCTAssertEqual(bounds.maxY, 16)
            XCTAssertEqual(bounds.width, 4)
            XCTAssertEqual(bounds.height, CGFloat(height * 2))
            let listening = BrandMarkShape(column: index, height: CGFloat(height), centered: true)
            XCTAssertEqual(listening.path(in: rect).boundingRect.midY, 8)
        }
    }
}

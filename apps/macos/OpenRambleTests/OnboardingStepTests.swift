import AppKit
import LocalASR
import SwiftUI
import XCTest

/// Onboarding is the only way for a new person to get to a working product,
/// and the place any existing user can return to from Settings to see how
/// dictation, meetings, screen recordings, and menu bar tools work.
@MainActor
final class OnboardingStepTests: XCTestCase {
    private let ready = ModelState.ready(directory: URL(fileURLWithPath: "/tmp/model"))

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

    // MARK: - Steps

    func testFiveStepsAdvanceInOrder() {
        XCTAssertEqual(OnboardingStep.allCases, [.welcome, .setup, .tryIt, .meetings, .ready])
        XCTAssertEqual(OnboardingStep.welcome.next, .setup)
        XCTAssertEqual(OnboardingStep.setup.next, .tryIt)
        XCTAssertEqual(OnboardingStep.tryIt.next, .meetings)
        XCTAssertEqual(OnboardingStep.meetings.next, .ready)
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
        XCTAssertEqual(OnboardingStep.meetings.previous, .tryIt)
        XCTAssertEqual(OnboardingStep.ready.previous, .meetings)
    }

    func testContinueAndDoneButtonTitles() {
        XCTAssertEqual(OnboardingStep.welcome.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.setup.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.tryIt.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.meetings.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.ready.nextButtonTitle, "Done")
    }

    func testProgressTextAndAccessibilityLabels() {
        XCTAssertEqual(OnboardingStep.welcome.progressText, "1 of 5")
        XCTAssertEqual(OnboardingStep.meetings.progressText, "4 of 5")
        XCTAssertEqual(OnboardingStep.ready.progressText, "5 of 5")
        // "1 of 5" without the word "step" VoiceOver reads like a couple of numbers out of nowhere.
        XCTAssertEqual(OnboardingStep.welcome.progressAccessibilityLabel, "Step 1 of 5")
        XCTAssertEqual(OnboardingStep.meetings.progressAccessibilityLabel, "Step 4 of 5")
        XCTAssertEqual(OnboardingStep.ready.progressAccessibilityLabel, "Step 5 of 5")
    }

    /// The first button starts the download and says so: it then runs while the
    /// person makes the two System Settings round-trips, instead of starting
    /// only once they find the button on the next screen.
    func testWelcomeStartsTheDownload() {
        XCTAssertEqual(
            OnboardingStep.welcome.continueTitle(modelState: .notInstalled, downloadMegabytes: 486),
            "Continue and download 486 MB"
        )
        XCTAssertTrue(OnboardingStep.welcome.downloadsOnContinue(modelState: .notInstalled))
    }

    /// Only a model that is not there yet: never a second download, and never
    /// from any other step.
    func testOnlyAMissingModelIsDownloadedFromWelcome() {
        let ready = ModelState.ready(directory: URL(fileURLWithPath: "/tmp"))
        let downloading = ModelState.downloading(receivedBytes: 1, totalBytes: 2)
        for state in [ready, downloading, .verifying(checked: 1, total: 2)] {
            XCTAssertFalse(OnboardingStep.welcome.downloadsOnContinue(modelState: state))
            XCTAssertEqual(OnboardingStep.welcome.continueTitle(modelState: state, downloadMegabytes: 486), "Continue")
        }
        XCTAssertFalse(OnboardingStep.setup.downloadsOnContinue(modelState: .notInstalled))
        XCTAssertEqual(OnboardingStep.setup.continueTitle(modelState: .notInstalled, downloadMegabytes: 486), "Continue")
        XCTAssertEqual(OnboardingStep.tryIt.continueTitle(modelState: .notInstalled, downloadMegabytes: 486), "Continue")
        XCTAssertEqual(OnboardingStep.meetings.continueTitle(modelState: .notInstalled, downloadMegabytes: 486), "Continue")
        XCTAssertEqual(OnboardingStep.ready.continueTitle(modelState: .notInstalled, downloadMegabytes: 486), "Done")
    }

    /// The try-out suggests one sentence that shows Clean Verbatim at work:
    /// what lands is visibly cleaner than what was said. "Scratch that" is
    /// English only, and Russian speech heard "Зачеркни" as "Зачерпни" in 2 of
    /// 2 runs, so the Russian interface suggests a hesitation instead.
    func testTheTryOutSuggestsASentenceThatShowsTheCleanup() {
        XCTAssertEqual(
            OnboardingStep.tryOutSuggestion(language: .english),
            "“Let’s meet Tuesday. Scratch that. Let’s meet Wednesday.”"
        )
        let russian = OnboardingStep.tryOutSuggestion(language: .russian)
        XCTAssertFalse(russian.localizedCaseInsensitiveContains("scratch"))
        XCTAssertTrue(russian.contains(", ээ,"), "a hesitation Clean Verbatim removes with its commas")
    }

    /// Every step, try-out prompt, recording showcase tab, and feature guide topic
    /// provides localized English and Russian copy.
    func testLocalizedOnboardingCopyCoversEnglishAndRussian() {
        for language in [AppLanguage.english, AppLanguage.russian] {
            for step in OnboardingStep.allCases {
                XCTAssertFalse(step.title(language: language).isEmpty)
            }
            for prompt in OnboardingTryOutPrompt.allCases {
                XCTAssertFalse(prompt.title(language: language).isEmpty)
                XCTAssertFalse(prompt.phrase(language: language).isEmpty)
                let note = prompt.note(hotkeyTitle: "Right Command", language: language)
                XCTAssertFalse(note.isEmpty)
                if prompt == .handsFree {
                    XCTAssertTrue(note.contains("Right Command"))
                }
            }
            for tab in OnboardingRecordingTab.allCases {
                XCTAssertFalse(tab.title(language: language).isEmpty)
                XCTAssertFalse(tab.headline(language: language).isEmpty)
            }
            for topic in FeatureGuideTopic.allCases {
                XCTAssertFalse(topic.title(language: language).isEmpty)
                XCTAssertFalse(topic.summary(language: language).isEmpty)
            }
        }
        XCTAssertEqual(OnboardingRecordingTab.allCases, [.meetings, .screen, .files])
        XCTAssertEqual(FeatureGuideTopic.allCases.count, 6)
    }

    /// A relaunch mid-setup resumes at the setup step rather than replaying the
    /// welcome step. A grant is the evidence: it survives the relaunch, and
    /// only setup produces one.
    func testSetupResumesWhereItWasLeft() {
        XCTAssertEqual(OnboardingStep.first(microphoneGranted: false, accessibilityGranted: false), .welcome)
        XCTAssertEqual(OnboardingStep.first(microphoneGranted: true, accessibilityGranted: false), .setup)
        XCTAssertEqual(OnboardingStep.first(microphoneGranted: false, accessibilityGranted: true), .setup)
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

    /// In replay mode, returning users can step past Try Dictating without
    /// speaking again, and can jump straight to Meetings or Menu bar via the
    /// progress blocks.
    func testReplayModeAllowsFreeNavigationAcrossAllSteps() {
        let replayReady = conditions(trialSucceeded: false, isReplay: true)
        XCTAssertNil(OnboardingGate.blockReason(step: .tryIt, conditions: replayReady))
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .meetings, conditions: replayReady))
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .ready, conditions: replayReady))
        XCTAssertTrue(OnboardingGate.canJump(from: .ready, to: .welcome, conditions: replayReady))
        XCTAssertFalse(OnboardingGate.canJump(from: .meetings, to: .meetings, conditions: replayReady))
    }

    /// On first launch, jumping forward past an incomplete setup or unfinished
    /// try-out is prevented, while jumping back is always allowed when idle.
    func testFirstRunJumpingRespectsGates() {
        let fresh = conditions(microphone: false, accessibility: false, model: .notInstalled, trialSucceeded: false)
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .setup, conditions: fresh))
        XCTAssertFalse(OnboardingGate.canJump(from: .welcome, to: .tryIt, conditions: fresh))
        XCTAssertFalse(OnboardingGate.canJump(from: .welcome, to: .meetings, conditions: fresh))
        XCTAssertTrue(OnboardingGate.canJump(from: .setup, to: .welcome, conditions: fresh))

        let readyBeforeTry = conditions(trialSucceeded: false, isReplay: false)
        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .tryIt, conditions: readyBeforeTry))
        XCTAssertFalse(OnboardingGate.canJump(from: .tryIt, to: .meetings, conditions: readyBeforeTry))
        XCTAssertTrue(OnboardingGate.canJump(from: .tryIt, to: .welcome, conditions: readyBeforeTry))

        let busy = conditions(dictationBusy: true, isReplay: true)
        XCTAssertFalse(OnboardingGate.canJump(from: .tryIt, to: .welcome, conditions: busy))
        XCTAssertFalse(OnboardingGate.canJump(from: .tryIt, to: .meetings, conditions: busy))
    }

    // MARK: - Who lets in next

    func testUnblockedStepsNeverRefuseAdvanceWhenIdle() {
        for step in [OnboardingStep.welcome, .meetings, .ready] {
            XCTAssertNil(reason(step, microphone: false, accessibility: false, model: .notInstalled, trialSucceeded: false))
        }
    }

    func testTryItRequiresTrialOrSkipOnFirstRun() {
        XCTAssertEqual(
            reason(.tryIt, trialSucceeded: false),
            "Try dictation first, or press “Skip the try-out”."
        )
        XCTAssertNil(reason(.tryIt, trialSucceeded: true))
    }

    // MARK: - Permissions

    func testMissingBothPermissionsIsExplained() {
        let text = reason(.setup, microphone: false, accessibility: false)
        XCTAssertEqual(text, "Two permissions left to grant: Microphone and Accessibility.")
    }

    func testMissingMicrophoneIsExplained() {
        XCTAssertEqual(reason(.setup, microphone: false, accessibility: true), "Microphone is still needed.")
    }

    func testMissingAccessibilityIsExplained() {
        XCTAssertEqual(
            reason(.setup, microphone: true, accessibility: false),
            "Accessibility is still needed."
        )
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
            }
        }
    }

    // MARK: - Model

    func testModelStatesExplainBlockReason() {
        XCTAssertEqual(
            reason(.setup, model: .notInstalled),
            "Download the model first. Without it there is nothing to recognize with."
        )
        XCTAssertEqual(
            reason(.setup, model: .downloading(receivedBytes: 1, totalBytes: 2)),
            "Wait for the download to finish."
        )
        XCTAssertEqual(
            reason(.setup, model: .verifying(checked: 1, total: 12)),
            "The download is being verified."
        )
        XCTAssertEqual(
            reason(.setup, model: .failed(.download("no network"))),
            "The download failed. Try again."
        )
        XCTAssertEqual(reason(.setup, model: .deleting), "The model is being deleted.")
    }

    /// Usable files are the whole model requirement.
    func testReadyModelPassesSetup() {
        XCTAssertNil(reason(.setup, model: ready))
    }

    /// At no point is a disabled button left without explanation.
    func testEveryDisabledContinueButtonExplainsWhy() {
        let states: [ModelState] = [
            .notInstalled,
            .downloading(receivedBytes: 0, totalBytes: 1),
            .verifying(checked: 0, total: 1),
            .repairRequired("damaged"),
            .failed(.cancelled),
            .deleting,
            ready,
        ]

        for step in OnboardingStep.allCases {
            for microphone in [true, false] {
                for accessibility in [true, false] {
                    for model in states {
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

    /// Every onboarding step fits inside the fixed 780 × 680 window without growing it.
    func testEveryOnboardingStepFitsInsideTheWindow() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        let state = harness.makeState()

        for step in OnboardingStep.allCases {
            let view = OnboardingView(state: state, step: step, isReplay: true, onFinish: {})
            let controller = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: controller)
            defer { window.close() }
            window.setContentSize(OnboardingView.windowSize)
            window.layoutIfNeeded()
            controller.view.layoutSubtreeIfNeeded()

            XCTAssertEqual(
                window.contentLayoutRect.width,
                OnboardingView.windowSize.width,
                accuracy: 1,
                "step \(step) must not widen the onboarding window"
            )
            XCTAssertEqual(
                window.contentLayoutRect.height,
                OnboardingView.windowSize.height,
                accuracy: 1,
                "step \(step) must not expand the onboarding window height"
            )
        }
    }
}

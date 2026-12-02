import LocalASR
import XCTest

/// Onboarding is the only way for a new person to get to a working product.
///
/// It is not checked whether the step has been switched, but what a person will see at this step:
/// will the button allow him further and will he be told what is missing.
final class OnboardingStepTests: XCTestCase {
    private let ready = ModelState.ready(directory: URL(fileURLWithPath: "/tmp/model"))

    private func conditions(
        microphone: Bool = true,
        accessibility: Bool = true,
        model: ModelState? = nil,
        dictationBusy: Bool = false,
        trialSucceeded: Bool = true
    ) -> OnboardingConditions {
        OnboardingConditions(
            microphoneGranted: microphone,
            accessibilityGranted: accessibility,
            modelState: model ?? ready,
            isDictationBusy: dictationBusy,
            trialSucceeded: trialSucceeded
        )
    }

    private func reason(
        _ step: OnboardingStep,
        microphone: Bool = true,
        accessibility: Bool = true,
        model: ModelState? = nil,
        dictationBusy: Bool = false,
        trialSucceeded: Bool = true
    ) -> String? {
        OnboardingGate.blockReason(
            step: step,
            conditions: conditions(
                microphone: microphone,
                accessibility: accessibility,
                model: model,
                dictationBusy: dictationBusy,
                trialSucceeded: trialSucceeded
            )
        )
    }

    // MARK: - Steps

    func testScenario001() {
        XCTAssertEqual(OnboardingStep.allCases.count, 4)
        XCTAssertEqual(OnboardingStep.welcome.next, .setup)
        XCTAssertEqual(OnboardingStep.setup.next, .tryIt)
        XCTAssertEqual(OnboardingStep.tryIt.next, .guide)
        XCTAssertNil(OnboardingStep.guide.next)
    }

    /// There is no Back button at all on the first step.
    ///
    /// A disabled button looks like it is broken, and pressing it would lead nowhere.
    func testScenario002() {
        XCTAssertFalse(OnboardingStep.welcome.hasPrevious)
        XCTAssertNil(OnboardingStep.welcome.previous)

        XCTAssertTrue(OnboardingStep.setup.hasPrevious)
        XCTAssertEqual(OnboardingStep.setup.previous, .welcome)
        XCTAssertEqual(OnboardingStep.tryIt.previous, .setup)
        XCTAssertEqual(OnboardingStep.guide.previous, .tryIt)
    }

    func testScenario003() {
        XCTAssertEqual(OnboardingStep.welcome.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.setup.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.tryIt.nextButtonTitle, "Continue")
        XCTAssertEqual(OnboardingStep.guide.nextButtonTitle, "Done")
    }

    func testScenario004() {
        XCTAssertEqual(OnboardingStep.welcome.progressText, "1 of 4")
        XCTAssertEqual(OnboardingStep.guide.progressText, "4 of 4")
        // "1 of 4" without the word "step" VoiceOver reads like a couple of numbers out of nowhere.
        XCTAssertEqual(OnboardingStep.welcome.progressAccessibilityLabel, "Step 1 of 4")
        XCTAssertEqual(OnboardingStep.guide.progressAccessibilityLabel, "Step 4 of 4")
    }

    /// The first button starts the download and says so: it then runs while the
    /// person makes the two System Settings round-trips, instead of starting
    /// only once they find the button on the next screen.
    func testWelcomeStartsTheDownload() {
        XCTAssertEqual(
            OnboardingStep.welcome.continueTitle(modelState: .notInstalled, downloadMegabytes: 740),
            "Continue and download 740 MB"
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
            XCTAssertEqual(OnboardingStep.welcome.continueTitle(modelState: state, downloadMegabytes: 740), "Continue")
        }
        XCTAssertFalse(OnboardingStep.setup.downloadsOnContinue(modelState: .notInstalled))
        XCTAssertEqual(OnboardingStep.setup.continueTitle(modelState: .notInstalled, downloadMegabytes: 740), "Continue")
        XCTAssertEqual(OnboardingStep.tryIt.continueTitle(modelState: .notInstalled, downloadMegabytes: 740), "Continue")
        XCTAssertEqual(OnboardingStep.guide.continueTitle(modelState: .notInstalled, downloadMegabytes: 740), "Done")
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

    /// Every interactive try-out prompt provides non-empty localized copy and
    /// interpolates the active dictation key cleanly.
    func testTryOutPromptsAndGuideTopicsCoverEnglishAndRussian() {
        for language in [AppLanguage.english, AppLanguage.russian] {
            for prompt in OnboardingTryOutPrompt.allCases {
                XCTAssertFalse(prompt.title(language: language).isEmpty)
                XCTAssertFalse(prompt.phrase(language: language).isEmpty)
                let note = prompt.note(hotkeyTitle: "Right Command", language: language)
                XCTAssertFalse(note.isEmpty)
                if prompt == .handsFree {
                    XCTAssertTrue(note.contains("Right Command"))
                }
            }
            for topic in FeatureGuideTopic.allCases {
                XCTAssertFalse(topic.title(language: language).isEmpty)
                XCTAssertFalse(topic.summary(language: language).isEmpty)
            }
        }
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

    // MARK: - Who lets in next

    func testScenario005() {
        XCTAssertNil(reason(.welcome, microphone: false, accessibility: false, model: .notInstalled))
        XCTAssertNil(reason(.guide, microphone: false, accessibility: false, model: .notInstalled, trialSucceeded: false))
    }

    func testScenario006() {
        XCTAssertEqual(
            reason(.tryIt, trialSucceeded: false),
            "Try dictation first, or press “Skip the try-out”."
        )
        XCTAssertNil(reason(.tryIt, trialSucceeded: true))
    }

    // MARK: - Permissions

    func testScenario007() {
        let text = reason(.setup, microphone: false, accessibility: false)
        XCTAssertEqual(text, "Two permissions left to grant — Microphone and Accessibility.")
    }

    func testScenario008() {
        XCTAssertEqual(reason(.setup, microphone: false, accessibility: true), "Microphone is still needed.")
    }

    func testScenario009() {
        XCTAssertEqual(
            reason(.setup, microphone: true, accessibility: false),
            "Accessibility is still needed."
        )
    }

    func testScenario010() {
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
            XCTAssertEqual(
                reason(step, dictationBusy: true),
                "Finish or cancel the current dictation first."
            )
        }
    }

    // MARK: - Model

    func testScenario011() {
        XCTAssertEqual(
            reason(.setup, model: .notInstalled),
            "Download the model first — without it there is nothing to recognize with."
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
    func testScenario012() {
        XCTAssertNil(reason(.setup, model: ready))
    }

    /// At no point is a disabled button left without explanation.
    func testScenario014() {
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
                        let facts = conditions(
                            microphone: microphone,
                            accessibility: accessibility,
                            model: model
                        )
                        let blocked = !OnboardingGate.canAdvance(step: step, conditions: facts)
                        let text = OnboardingGate.blockReason(step: step, conditions: facts)
                        XCTAssertEqual(
                            blocked,
                            text?.isEmpty == false,
                            "step \(step) must explain why it doesn't let in"
                        )
                    }
                }
            }
        }
    }
}

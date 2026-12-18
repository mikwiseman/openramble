import DictationCore
import LocalASR
import XCTest

/// Pure logic tests for the three-screen macOS first run (`HANDOFF.md` §8).
final class OnboardingStepTests: XCTestCase {
    private let readyModel = ModelState.ready(directory: URL(fileURLWithPath: "/tmp/model"))

    private func conditions(
        microphone: Bool = true,
        accessibility: Bool = true,
        model: ModelState? = nil,
        busy: Bool = false,
        trialSucceeded: Bool = false,
        isReplay: Bool = false
    ) -> OnboardingConditions {
        OnboardingConditions(
            microphoneGranted: microphone,
            accessibilityGranted: accessibility,
            modelState: model ?? readyModel,
            isDictationBusy: busy,
            trialSucceeded: trialSucceeded,
            isReplay: isReplay
        )
    }

    func testThreeStepOrderAndTransitions() {
        XCTAssertEqual(OnboardingStep.allCases, [.welcome, .yourVoice, .tryIt])
        XCTAssertEqual(OnboardingStep.welcome.next, .yourVoice)
        XCTAssertEqual(OnboardingStep.yourVoice.next, .tryIt)
        XCTAssertNil(OnboardingStep.tryIt.next)

        XCTAssertFalse(OnboardingStep.welcome.hasPrevious)
        XCTAssertNil(OnboardingStep.welcome.previous)
        XCTAssertTrue(OnboardingStep.yourVoice.hasPrevious)
        XCTAssertEqual(OnboardingStep.yourVoice.previous, .welcome)
        XCTAssertTrue(OnboardingStep.tryIt.hasPrevious)
        XCTAssertEqual(OnboardingStep.tryIt.previous, .yourVoice)
    }

    func testTitlesButtonsAndProgressLabels() {
        L10n.shared.language = .english
        XCTAssertEqual(OnboardingStep.welcome.nextButtonTitle, "Get started")
        XCTAssertEqual(OnboardingStep.yourVoice.nextButtonTitle, "Not now")
        XCTAssertEqual(OnboardingStep.tryIt.nextButtonTitle, "Done")

        XCTAssertEqual(OnboardingStep.welcome.progressText, "1 of 3")
        XCTAssertEqual(OnboardingStep.yourVoice.progressText, "2 of 3")
        XCTAssertEqual(OnboardingStep.tryIt.progressText, "3 of 3")

        XCTAssertEqual(OnboardingStep.welcome.progressAccessibilityLabel, "Step 1 of 3")
        XCTAssertEqual(OnboardingStep.yourVoice.progressAccessibilityLabel, "Step 2 of 3")
        XCTAssertEqual(OnboardingStep.tryIt.progressAccessibilityLabel, "Step 3 of 3")
    }

    func testWelcomeStartsDownloadAndNamesCombinedMegabytesUnderGetStarted() throws {
        L10n.shared.language = .english
        XCTAssertTrue(OnboardingStep.welcome.downloadsOnContinue(modelState: .notInstalled))
        XCTAssertEqual(
            OnboardingStep.welcome.continueTitle(modelState: .notInstalled, downloadMegabytes: 500),
            "Get started"
        )
        XCTAssertEqual(
            OnboardingStep.welcome.continueNote(modelState: .notInstalled, downloadMegabytes: 500),
            "One 500 MB download. No account."
        )

        for state in [readyModel, .downloading(receivedBytes: 1, totalBytes: 2), .verifying(checked: 1, total: 2)] {
            XCTAssertFalse(OnboardingStep.welcome.downloadsOnContinue(modelState: state))
            XCTAssertNil(OnboardingStep.welcome.continueNote(modelState: state, downloadMegabytes: 500))
        }
        for step in OnboardingStep.allCases where step != .welcome {
            XCTAssertFalse(step.downloadsOnContinue(modelState: .notInstalled))
            XCTAssertNil(step.continueNote(modelState: .notInstalled, downloadMegabytes: 500))
        }
    }

    func testRelaunchResumesOnTheExactSavedScreen() {
        XCTAssertEqual(OnboardingStep.first(savedRawValue: nil, microphoneGranted: false, accessibilityGranted: false), .welcome)
        XCTAssertEqual(OnboardingStep.first(savedRawValue: OnboardingStep.welcome.rawValue), .welcome)
        XCTAssertEqual(OnboardingStep.first(savedRawValue: OnboardingStep.yourVoice.rawValue), .yourVoice)
        XCTAssertEqual(OnboardingStep.first(savedRawValue: OnboardingStep.tryIt.rawValue), .tryIt)
        // Legacy fallback when no saved step exists yet.
        XCTAssertEqual(OnboardingStep.first(savedRawValue: nil, microphoneGranted: true, accessibilityGranted: false), .yourVoice)
        XCTAssertEqual(OnboardingStep.first(savedRawValue: nil, microphoneGranted: true, accessibilityGranted: true), .tryIt)
    }

    func testNavigationBlocksOnlyWhileDictationIsBusy() {
        for step in OnboardingStep.allCases {
            XCTAssertNil(OnboardingGate.blockReason(step: step, conditions: conditions(microphone: false, accessibility: false, model: .notInstalled)))
            XCTAssertTrue(OnboardingGate.canAdvance(step: step, conditions: conditions()))
            XCTAssertNotNil(OnboardingGate.blockReason(step: step, conditions: conditions(busy: true)))
            XCTAssertFalse(OnboardingGate.canAdvance(step: step, conditions: conditions(busy: true)))
        }

        XCTAssertTrue(OnboardingGate.canJump(from: .welcome, to: .tryIt, conditions: conditions()))
        XCTAssertTrue(OnboardingGate.canJump(from: .tryIt, to: .welcome, conditions: conditions()))
        XCTAssertFalse(OnboardingGate.canJump(from: .yourVoice, to: .yourVoice, conditions: conditions()))
        XCTAssertFalse(OnboardingGate.canJump(from: .tryIt, to: .welcome, conditions: conditions(busy: true)))
    }

    func testTypingPermissionFlowMatchesMacOSVersion() {
        func flow(_ major: Int, _ minor: Int) -> TypingPermissionFlow {
            TypingPermissionFlow.on(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
        }
        XCTAssertEqual(flow(15, 0), .oneSwitch)
        XCTAssertEqual(flow(26, 4), .oneSwitch)
        XCTAssertEqual(flow(27, 2), .oneSwitch)
        XCTAssertEqual(flow(27, 3), .switchThenScope)
        XCTAssertEqual(flow(28, 0), .switchThenScope)

        XCTAssertEqual(TypingPermissionFlow.oneSwitch.steps().count, 3)
        XCTAssertEqual(TypingPermissionFlow.switchThenScope.steps().count, 4)
    }
}

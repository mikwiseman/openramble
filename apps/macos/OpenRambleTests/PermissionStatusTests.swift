import XCTest

/// The permission line is the only thing a person does in onboarding
/// with your hands.
final class PermissionStatusTests: XCTestCase {
    private func microphone(granted: Bool) -> PermissionStatus {
        PermissionStatus(title: "Microphone", detail: "To hear your speech.", granted: granted)
    }

    func testScenario001() {
        let status = microphone(granted: false)

        XCTAssertEqual(status.actionTitle, "Allow")
        XCTAssertEqual(status.accessibilityValue, "Permission not granted")

        let refused = PermissionStatus.microphone(
            granted: false,
            refused: true,
            detail: "To hear your speech."
        )
        XCTAssertEqual(refused.detail, "The microphone is off for Ramble.")
        XCTAssertEqual(refused.actionTitle, "Open System Settings")
        XCTAssertEqual(refused.actionAccessibilityLabel, "Open System Settings: Microphone")
    }

    /// The issued button resolution does not show: there is nothing more to press.
    func testScenario002() {
        let status = microphone(granted: true)

        XCTAssertNil(status.actionTitle)
        XCTAssertNil(status.actionAccessibilityLabel)
        XCTAssertEqual(status.accessibilityValue, "Permission granted")
    }

    /// The VoiceOver checkmark itself doesn't say anything.
    func testScenario003() {
        XCTAssertNotEqual(
            microphone(granted: true).accessibilityValue,
            microphone(granted: false).accessibilityValue
        )
    }

    /// Both buttons on the screen are called "Issue".
    ///
    /// Without a permission name, a blind person hears two identical buttons and does not
    /// knows which one is which.
    func testScenario004() {
        let microphone = microphone(granted: false)
        let accessibility = PermissionStatus(
            title: "Accessibility",
            detail: "To hear the hotkey.",
            granted: false
        )

        XCTAssertEqual(microphone.actionTitle, accessibility.actionTitle)
        XCTAssertEqual(microphone.actionAccessibilityLabel, "Allow: Microphone")
        XCTAssertEqual(accessibility.actionAccessibilityLabel, "Allow: Accessibility")
        XCTAssertNotEqual(microphone.actionAccessibilityLabel, accessibility.actionAccessibilityLabel)
    }

    /// Waiting keeps sending the person to System Settings; it never asks
    /// for a relaunch.
    func testScenario006() {
        let status = PermissionStatus.accessibility(
            state: .waitingForSettings,
            detail: "To hear the hotkey."
        )

        XCTAssertEqual(status.actionTitle, "Open System Settings")
        XCTAssertEqual(status.accessibilityValue, "Waiting for permission in System Settings")

        let returned = PermissionStatus.accessibility(
            state: .waitingForSettings,
            detail: "macOS opens System Settings. Switch Ramble on there.",
            returnedWithoutGrant: true
        )
        XCTAssertEqual(returned.detail, "macOS opens System Settings. Switch Ramble on there.")
        XCTAssertEqual(returned.actionTitle, "Open System Settings")
    }

    func testScenario007() {
        let status = PermissionStatus.accessibility(
            state: .failed("boom"),
            detail: "To hear the hotkey."
        )

        XCTAssertEqual(status.actionTitle, "Repair")
        XCTAssertEqual(status.accessibilityValue, "Permission repair failed")
    }

    /// "Already on? Repair" appears only after a return without the grant,
    /// and waits for the download: the repair relaunches the app, and a
    /// relaunch restarts a 740 MB download from zero.
    func testTheRepairLinkWaitsForAReturnAndForTheDownload() {
        XCTAssertFalse(AccessibilityRepairLink.isShown(state: .waitingForSettings, returnedWithoutGrant: false))
        XCTAssertTrue(AccessibilityRepairLink.isShown(state: .waitingForSettings, returnedWithoutGrant: true))
        XCTAssertFalse(AccessibilityRepairLink.isShown(state: .granted, returnedWithoutGrant: true))
        XCTAssertFalse(AccessibilityRepairLink.isShown(state: .repairing, returnedWithoutGrant: true))

        XCTAssertFalse(AccessibilityRepairLink.isEnabled(modelState: .downloading(receivedBytes: 1, totalBytes: 2)))
        XCTAssertFalse(AccessibilityRepairLink.isEnabled(modelState: .verifying(checked: 1, total: 2)))
        XCTAssertTrue(AccessibilityRepairLink.isEnabled(modelState: .notInstalled))
        XCTAssertTrue(AccessibilityRepairLink.isEnabled(modelState: .ready(directory: URL(fileURLWithPath: "/tmp"))))
    }

    func testScenario008() {
        let status = PermissionStatus.accessibility(
            state: .repairing,
            detail: "To hear the hotkey."
        )

        XCTAssertNil(status.actionTitle)
        XCTAssertEqual(status.accessibilityValue, "Repairing the permission")
    }

    /// The value is what the last recording found, never a guess: there is
    /// no API to ask whether the tap is permitted.
    func testSystemAudioRowSaysWhatWasFoundAndOffersTheOneUsefulAction() {
        XCTAssertEqual(PermissionStatus.systemAudio(mode: .working).accessibilityValue, "Working")
        XCTAssertNil(PermissionStatus.systemAudio(mode: .working).actionTitle)
        XCTAssertEqual(PermissionStatus.systemAudio(mode: .notChecked).accessibilityValue, "Not checked yet")
        XCTAssertEqual(PermissionStatus.systemAudio(mode: .unheard).actionTitle, "Open System Settings")
        XCTAssertTrue(PermissionStatus.systemAudio(mode: .unheard).detail.contains("relaunch"))
        XCTAssertEqual(PermissionStatus.systemAudio(mode: .declined).actionTitle, "Turn on")
        XCTAssertNil(PermissionStatus.systemAudio(mode: .unsupported).actionTitle)
        XCTAssertEqual(PermissionStatus.systemAudio(mode: .unsupported).accessibilityValue, "Not available on this macOS")
    }
}

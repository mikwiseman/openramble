import XCTest
@testable import DictationCore

final class AudioRoutingMediaTests: XCTestCase {
    // MARK: - AudioRoutingPolicy

    func testBluetoothA2DPShieldPrefersBuiltInMicOverAirPodsHFP() {
        let airPodsOut = AudioDeviceDescriptor(
            id: "bt-out", transport: .bluetoothA2DP, isDefault: true, hasInput: false, hasOutput: true
        )
        let airPodsMic = AudioDeviceDescriptor(
            id: "bt-mic", transport: .bluetoothHFP, isDefault: true, hasInput: true, hasOutput: false
        )
        let builtInMic = AudioDeviceDescriptor(
            id: "mac-mic", transport: .builtIn, isDefault: false, isBuiltIn: true, hasInput: true, hasOutput: false
        )

        let policy = AudioRoutingPolicy(protectBluetoothA2DP: true)
        let decision = policy.selectInput(availableInputs: [airPodsMic, builtInMic], activeOutput: airPodsOut)
        XCTAssertEqual(decision.selectedInputID, "mac-mic")
        XCTAssertEqual(decision.reason, .bluetoothA2DPShieldPreferBuiltIn)
        XCTAssertTrue(decision.preservesA2DP)
    }

    func testBluetoothA2DPShieldPrefersUSBMicOverBuiltInWhenAvailable() {
        let airPodsOut = AudioDeviceDescriptor(
            id: "bt-out", transport: .bluetoothA2DP, isDefault: true, hasInput: false, hasOutput: true
        )
        let airPodsMic = AudioDeviceDescriptor(
            id: "bt-mic", transport: .bluetoothHFP, isDefault: true, hasInput: true
        )
        let builtInMic = AudioDeviceDescriptor(
            id: "mac-mic", transport: .builtIn, isBuiltIn: true, hasInput: true
        )
        let usbMic = AudioDeviceDescriptor(
            id: "usb-mic", transport: .usb, hasInput: true
        )

        let policy = AudioRoutingPolicy(protectBluetoothA2DP: true, preferExternalMicOverBuiltIn: true)
        let decision = policy.selectInput(availableInputs: [airPodsMic, builtInMic, usbMic], activeOutput: airPodsOut)
        XCTAssertEqual(decision.selectedInputID, "usb-mic")
        XCTAssertEqual(decision.reason, .bluetoothA2DPShieldPreferExternalUSB)
        XCTAssertTrue(decision.preservesA2DP)
    }

    func testHeadphonesLeaveADefaultMicrophoneAlone() {
        let airPodsOut = AudioDeviceDescriptor(
            id: "bt-out", transport: .bluetoothA2DP, isDefault: true, hasInput: false, hasOutput: true
        )
        let airPodsMic = AudioDeviceDescriptor(id: "bt-mic", transport: .bluetoothHFP, hasInput: true)
        let builtInMic = AudioDeviceDescriptor(
            id: "mac-mic", transport: .builtIn, isDefault: true, isBuiltIn: true, hasInput: true
        )
        let webcam = AudioDeviceDescriptor(id: "webcam", transport: .usb, hasInput: true)

        let policy = AudioRoutingPolicy(protectBluetoothA2DP: true, preferExternalMicOverBuiltIn: true)
        let decision = policy.selectInput(
            availableInputs: [airPodsMic, webcam, builtInMic], activeOutput: airPodsOut
        )
        XCTAssertEqual(decision.selectedInputID, "mac-mic")
        XCTAssertEqual(decision.reason, .systemDefaultNonBluetooth)
        XCTAssertTrue(decision.preservesA2DP)
    }

    func testPinnedInputWinsEvenWhenBluetoothIsActive() {
        let airPodsOut = AudioDeviceDescriptor(
            id: "bt-out", transport: .bluetoothA2DP, isDefault: true, hasInput: false, hasOutput: true
        )
        let airPodsMic = AudioDeviceDescriptor(id: "bt-mic", transport: .bluetoothHFP, isDefault: true, hasInput: true)
        let builtInMic = AudioDeviceDescriptor(id: "mac-mic", transport: .builtIn, isBuiltIn: true, hasInput: true)

        let policy = AudioRoutingPolicy(protectBluetoothA2DP: true, pinnedInputDeviceID: "bt-mic")
        let decision = policy.selectInput(availableInputs: [airPodsMic, builtInMic], activeOutput: airPodsOut)
        XCTAssertEqual(decision.selectedInputID, "bt-mic")
        XCTAssertEqual(decision.reason, .userPinnedDevice)
        XCTAssertFalse(decision.preservesA2DP)
    }

    func testBluetoothOnlyInputFallsBackGracefully() {
        let airPodsOut = AudioDeviceDescriptor(
            id: "bt-out", transport: .bluetoothA2DP, isDefault: true, hasInput: false, hasOutput: true
        )
        let airPodsMic = AudioDeviceDescriptor(id: "bt-mic", transport: .bluetoothHFP, isDefault: true, hasInput: true)

        let policy = AudioRoutingPolicy(protectBluetoothA2DP: true)
        let decision = policy.selectInput(availableInputs: [airPodsMic], activeOutput: airPodsOut)
        XCTAssertEqual(decision.selectedInputID, "bt-mic")
        XCTAssertEqual(decision.reason, .bluetoothOnlyAvailable)
        XCTAssertFalse(decision.preservesA2DP)
    }

    // MARK: - MediaAutoPausePolicy

    func testMediaAutoPauseOnlyResumesMediaItActuallyPaused() {
        var policy = MediaAutoPausePolicy()

        // Case 1: Media NOT playing on start -> never pause, never resume.
        XCTAssertEqual(policy.onDictationStarted(isMediaActivelyPlaying: false, outputRoute: .speakers), .none)
        XCTAssertFalse(policy.didPauseMediaForCurrentSession)
        XCTAssertEqual(policy.onDictationEnded(), .none)

        // Case 2: Media playing on speakers -> pause on start, resume on end.
        XCTAssertEqual(policy.onDictationStarted(isMediaActivelyPlaying: true, outputRoute: .speakers), .pauseMedia)
        XCTAssertTrue(policy.didPauseMediaForCurrentSession)
        XCTAssertEqual(policy.onDictationEnded(), .resumeMedia)
        XCTAssertFalse(policy.didPauseMediaForCurrentSession)

        // Subsequent end without new start must never double-resume.
        XCTAssertEqual(policy.onDictationEnded(), .none)
    }

    func testMediaAutoPauseRespectsPerOutputRulesAndManualOverride() {
        var policy = MediaAutoPausePolicy(rules: MediaAutoPauseRules(
            pauseOnSpeakers: true,
            pauseOnBluetooth: true,
            pauseOnWired: false,
            resumeAfterDictation: true
        ))

        // Wired headphones configured to stay playing
        XCTAssertEqual(policy.onDictationStarted(isMediaActivelyPlaying: true, outputRoute: .wired), .none)
        XCTAssertEqual(policy.onDictationEnded(), .none)

        // Bluetooth pauses, but user manually resumes mid-ramble -> do not toggle again on end.
        XCTAssertEqual(policy.onDictationStarted(isMediaActivelyPlaying: true, outputRoute: .bluetooth), .pauseMedia)
        policy.onExternalMediaStateChanged(isNowPlaying: true)
        XCTAssertEqual(policy.onDictationEnded(isMediaCurrentlyPlaying: true), .none)
    }
}

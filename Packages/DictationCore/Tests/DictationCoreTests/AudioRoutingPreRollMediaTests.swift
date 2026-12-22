import XCTest
@testable import DictationCore

final class AudioRoutingPreRollMediaTests: XCTestCase {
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

    // MARK: - PreRollRingBuffer

    func testPreRollDefaultCapacityIs400msAt16kHz() {
        let buffer = PreRollRingBuffer()
        XCTAssertEqual(buffer.capacity, 6_400)
        XCTAssertEqual(buffer.sampleRate, 16_000)
        XCTAssertEqual(buffer.count, 0)
    }

    func testPreRollWrapsAndPrependsChronologically() {
        let buffer = PreRollRingBuffer(capacity: 5, sampleRate: 16_000)
        buffer.append([1, 2, 3])
        XCTAssertEqual(buffer.count, 3)
        XCTAssertEqual(buffer.snapshot(), [1, 2, 3])

        // Wrap around capacity 5
        buffer.append([4, 5, 6, 7])
        XCTAssertEqual(buffer.count, 5)
        XCTAssertEqual(buffer.totalWrittenSamples, 7)
        XCTAssertEqual(buffer.snapshot(), [3, 4, 5, 6, 7])

        // Prepend consumes buffer and prepends cleanly
        let combined = buffer.prepend(to: [8, 9])
        XCTAssertEqual(combined, [3, 4, 5, 6, 7, 8, 9])
        XCTAssertEqual(buffer.count, 0)
    }

    func testPreRollHandlesOversizedSingleWriteAndConcurrentAccess() async {
        let buffer = PreRollRingBuffer(capacity: 4, sampleRate: 16_000)
        buffer.append([10, 20, 30, 40, 50, 60])
        XCTAssertEqual(buffer.snapshot(), [30, 40, 50, 60])

        let concurrent = PreRollRingBuffer(capacity: 256, sampleRate: 16_000)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let chunk = [Float](repeating: 0.25, count: 64)
                for _ in 0..<200 {
                    concurrent.append(chunk)
                }
            }
            group.addTask {
                for _ in 0..<200 {
                    _ = concurrent.snapshot()
                }
            }
        }
        XCTAssertEqual(concurrent.count, 256)
        XCTAssertEqual(concurrent.totalWrittenSamples, 12_800)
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

import CoreAudio
import XCTest

/// Choosing a microphone, and what happens when it is gone.
@MainActor
final class AudioInputDevicesTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    /// The default is the system's, which is what the app did before this
    /// setting existed and what almost everyone wants.
    func testScenario001() {
        let state = harness.makeState()
        XCTAssertNil(state.inputDeviceUID)
        XCTAssertNil(state.preferredInputDeviceID)
        XCTAssertNil(state.inputDeviceNotice)
    }

    /// Enumeration answers with real devices on a real Mac, and every one it
    /// reports can be resolved back — a device in the list that cannot be
    /// selected would be a picker entry that silently does nothing.
    func testScenario002() {
        for device in AudioInputDevices.available() {
            XCTAssertFalse(device.uid.isEmpty)
            XCTAssertFalse(device.name.isEmpty)
            XCTAssertNotNil(
                AudioInputDevices.deviceID(forUID: device.uid),
                "listed \(device.name) but could not resolve it"
            )
        }
    }

    /// The name a silent take reports is read by the device's own id, not by
    /// enumerating every device - and it is the name the picker shows.
    func testAMicrophoneIsNamedByItsIDAsThePickerNamesIt() {
        for device in AudioInputDevices.available() {
            XCTAssertEqual(
                AudioInputDevices.recordingName(of: AudioInputDevices.deviceID(forUID: device.uid)),
                device.name
            )
        }
    }

    /// A microphone that is not on this machine says so rather than being
    /// swapped in silence. Someone who chose a headset and quietly got the
    /// laptop lid would only find out from the transcript.
    func testScenario003() {
        let state = harness.makeState()
        state.inputDeviceUID = "a-device-that-is-not-here"
        XCTAssertNil(state.preferredInputDeviceID)
        XCTAssertNotNil(state.inputDeviceNotice)
    }

    /// It survives a relaunch, or it is not a setting.
    func testScenario004() {
        harness.defaults.set("some-uid", forKey: "inputDeviceUID")
        XCTAssertEqual(harness.makeState().inputDeviceUID, "some-uid")
    }

    /// The setting reaches the next take, not the next launch. Choosing the
    /// built-in microphone is how someone wearing AirPods avoids the slow
    /// Bluetooth start and keeps their music out of call quality.
    func testAMicrophoneChosenInSettingsIsTheOneTheNextTakeOpens() throws {
        let microphones = FakeMicrophones()
        microphones.plug("desk", as: 41)
        microphones.plug("headset", as: 42)
        harness.inputDevices = { microphones.device($0) }
        let state = harness.makeState()
        let nextTake = try XCTUnwrap(harness.captureInputDevice)
        XCTAssertNil(nextTake())

        state.inputDeviceUID = "headset"
        XCTAssertEqual(nextTake(), 42)
        state.inputDeviceUID = "desk"
        XCTAssertEqual(nextTake(), 41)
        state.inputDeviceUID = nil
        XCTAssertNil(nextTake())
    }

    /// Chosen, then not plugged in at launch: the default records until it
    /// arrives, and from then on it does.
    func testAChosenMicrophoneThatConnectsAfterLaunchIsUsedOnceItIsThere() throws {
        let microphones = FakeMicrophones()
        harness.inputDevices = { microphones.device($0) }
        harness.defaults.set("headset", forKey: "inputDeviceUID")
        let state = harness.makeState()
        let nextTake = try XCTUnwrap(harness.captureInputDevice)
        XCTAssertNil(nextTake())
        XCTAssertNotNil(state.inputDeviceNotice)

        microphones.plug("headset", as: 42)
        XCTAssertEqual(nextTake(), 42)
        XCTAssertNil(state.inputDeviceNotice)
    }

    /// Pulled out after launch: Settings says the default is recording, and
    /// the take does exactly that rather than failing on a device that is gone.
    func testAChosenMicrophoneThatDisconnectsHandsTheTakeToTheDefault() throws {
        let microphones = FakeMicrophones()
        microphones.plug("headset", as: 42)
        harness.inputDevices = { microphones.device($0) }
        harness.defaults.set("headset", forKey: "inputDeviceUID")
        let state = harness.makeState()
        let nextTake = try XCTUnwrap(harness.captureInputDevice)
        XCTAssertEqual(nextTake(), 42)

        microphones.unplug("headset")
        XCTAssertNotNil(state.inputDeviceNotice)
        XCTAssertNil(nextTake())
    }
}

/// Microphones a test plugs in and pulls out, by UID.
final class FakeMicrophones: @unchecked Sendable {
    private let lock = NSLock()
    private var plugged: [String: AudioDeviceID] = [:]

    func plug(_ uid: String, as device: AudioDeviceID) { lock.withLock { plugged[uid] = device } }
    func unplug(_ uid: String) { lock.withLock { _ = plugged.removeValue(forKey: uid) } }
    func device(_ uid: String) -> AudioDeviceID? { lock.withLock { plugged[uid] } }
}

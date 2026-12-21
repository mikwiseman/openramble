import DictationCore
import XCTest

/// The revert arrow and the value the app starts with must be the same value.
@MainActor
final class SettingsDefaultsTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    /// A fresh app is already at its defaults, so every arrow starts inactive.
    ///
    /// This is the whole contract of the arrow: if a default declared here
    /// differed from what the app actually reads at launch, the arrow would
    /// move the setting somewhere the person never chose — and it would look
    /// like a reset while doing it.
    func testScenario001() {
        let state = harness.makeState()
        XCTAssertEqual(state.hotkey, SettingsDefaults.hotkey)
        XCTAssertEqual(state.lastTakeShortcut, SettingsDefaults.lastTakeShortcut)
        XCTAssertEqual(state.recordingShortcut, SettingsDefaults.recordingShortcut)
        XCTAssertEqual(state.soundsEnabled, SettingsDefaults.soundsEnabled)
        XCTAssertEqual(state.appendsTrailingSpace, SettingsDefaults.appendsTrailingSpace)
        XCTAssertEqual(state.overlayPlacement, SettingsDefaults.overlayPlacement)
        XCTAssertEqual(state.voiceLockEnabled, SettingsDefaults.voiceLockEnabled)
        XCTAssertFalse(state.voiceLockEnabled)
    }

    func testVoiceLockDefaultsOffPersistsAndResetClearsProfile() throws {
        let state = harness.makeState()
        XCTAssertFalse(state.voiceLockEnabled)
        XCTAssertNil(state.voiceLockProfile)

        state.voiceLockEnabled = true
        XCTAssertTrue(harness.defaults.bool(forKey: "voiceLockEnabled"))

        let supportDir = try AppPaths(root: harness.root).support()
        let store = VoiceLockProfileStore(fileURL: supportDir.appending(path: "voice-lock-profile.json"))
        let vector = [Float](repeating: 1.0 / sqrt(256.0), count: VoiceLockGate.embeddingDimension)
        try store.save(VoiceLockProfile(
            embedding: vector,
            enrolledSeconds: 12.0,
            sampleCount: 3,
            enrolledDeviceUID: "BuiltInMicrophoneDevice"
        ))

        let reloaded = harness.makeState()
        XCTAssertTrue(reloaded.voiceLockEnabled)
        XCTAssertEqual(reloaded.voiceLockProfile?.isReady, true)

        reloaded.resetVoiceLockProfile()
        XCTAssertFalse(reloaded.voiceLockEnabled)
        XCTAssertNil(reloaded.voiceLockProfile)
        XCTAssertNil(store.load())
    }

    func testVoiceLockActiveStateDependsOnCurrentMicrophone() throws {
        let supportDir = try AppPaths(root: harness.root).support()
        let store = VoiceLockProfileStore(fileURL: supportDir.appending(path: "voice-lock-profile.json"))
        let vector = [Float](repeating: 1.0 / sqrt(256.0), count: VoiceLockGate.embeddingDimension)
        try store.save(VoiceLockProfile(
            embedding: vector,
            enrolledSeconds: 12.0,
            sampleCount: 3,
            enrolledDeviceUID: "BuiltInMic"
        ))
        harness.defaults.set(true, forKey: "voiceLockEnabled")

        // When current microphone differs from the enrolled microphone, active profile must be nil.
        harness.activeInputDeviceUIDOverride = { _ in "HeadsetMic" }
        let onHeadset = harness.makeState()
        XCTAssertNotNil(onHeadset.voiceLockProfile)
        XCTAssertNil(onHeadset.voiceLockProfileForActiveDevice)
        XCTAssertFalse(onHeadset.isVoiceLockActiveForCurrentMicrophone)

        // When current microphone matches the enrolled microphone, active profile is found.
        harness.activeInputDeviceUIDOverride = { _ in "BuiltInMic" }
        let onBuiltIn = harness.makeState()
        XCTAssertEqual(onBuiltIn.voiceLockProfileForActiveDevice?.enrolledDeviceUID, "BuiltInMic")
    }

    /// "Only me" before the voice is known here opens the page that teaches it;
    /// "Everyone here" only turns the lock off.
    func testOnlyMeAsksForTheVoiceWhenItIsNotKnownHere() {
        let state = harness.makeState()
        XCTAssertTrue(state.writeOnlyMe(true), "the voice is still to be taught")
        XCTAssertFalse(state.voiceLockEnabled, "The lock stays off until teaching succeeds")
        XCTAssertNil(state.requestedSettingsPane, "The menu must go straight to teaching")

        XCTAssertFalse(state.writeOnlyMe(false))
        XCTAssertFalse(state.voiceLockEnabled)
        XCTAssertNil(state.requestedSettingsPane)
    }

    func testExistingDiagnosticsOptOutIsRespectedAtLaunch() {
        harness.defaults.set(false, forKey: "detailedLogging")
        let state = harness.makeState()
        XCTAssertFalse(state.detailedLogging)
        XCTAssertFalse(state.diagnostics.isEnabled)
        XCTAssertTrue(state.diagnostics.snapshot().data.isEmpty)
        state.detailedLogging = true
        XCTAssertTrue(state.diagnostics.isEnabled)
        state.detailedLogging = false
        XCTAssertTrue(state.diagnostics.snapshot().data.isEmpty)
    }

    /// Changing a setting and reverting it returns exactly the start value.
    func testScenario002() {
        let state = harness.makeState()
        state.appendsTrailingSpace = true
        state.overlayPlacement = .bottom
        XCTAssertNotEqual(state.appendsTrailingSpace, SettingsDefaults.appendsTrailingSpace)

        state.appendsTrailingSpace = SettingsDefaults.appendsTrailingSpace
        state.overlayPlacement = SettingsDefaults.overlayPlacement
        XCTAssertEqual(state.appendsTrailingSpace, SettingsDefaults.appendsTrailingSpace)
        XCTAssertEqual(state.overlayPlacement, SettingsDefaults.overlayPlacement)
    }

}

final class RecordingControlsTests: XCTestCase {
    func testLockCanAlwaysBeTurnedOffEvenAfterChangingMicrophones() {
        XCTAssertEqual(VoiceLockShortcut(enabled: true, modelReady: true, profileReady: true), .turnOff)
        XCTAssertEqual(VoiceLockShortcut(enabled: true, modelReady: false, profileReady: false), .turnOff)
    }

    func testLockCanOnlyBeTurnedOnForATaughtMicrophone() {
        XCTAssertEqual(VoiceLockShortcut(enabled: false, modelReady: true, profileReady: true), .turnOn)
        XCTAssertEqual(VoiceLockShortcut(enabled: false, modelReady: false, profileReady: true), .teach)
        XCTAssertEqual(VoiceLockShortcut(enabled: false, modelReady: true, profileReady: false), .teach)
    }

    func testAppearanceFollowsSystemByDefaultAndRestoresExplicitChoice() {
        XCTAssertNil(RambleAppearance.system.scheme)
        XCTAssertEqual(RambleAppearance(rawValue: "light")?.scheme, .light)
        XCTAssertEqual(RambleAppearance(rawValue: "dark")?.scheme, .dark)
    }
}

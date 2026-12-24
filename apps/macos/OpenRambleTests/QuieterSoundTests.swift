import DictationCore
import XCTest

/// The Mac's own sound goes down while the person dictates, and comes back.
/// `QuieterSoundPolicyTests` says when and how far.
final class QuieterSoundTests: XCTestCase {
    /// Loudspeakers whose control stands 100 decibels above nothing.
    private final class FakeVolume: SoundVolumeDriving, @unchecked Sendable {
        var device = "speakers"
        var route = MediaOutputRoute.speakers
        var volumes = ["speakers": 0.8, "headphones": 0.5]
        var isMusicPaused: Bool?
        var inCall = false
        /// The steps that the device has.
        var step = 0.0
        /// How often it will not do what it is told.
        var refusals = 0
        var missedReads = 0
        var delayLowering = false
        var pending: Double?
        var manualLevel: Double?
        var onRestore: (() -> Void)?
        var captureNoteAtWrite: URL?
        var firstNote: Data?

        func output(isMusicPaused: Bool) -> SoundOutput? {
            self.isMusicPaused = isMusicPaused
            return volumes[device].map {
                SoundOutput(device: device, volume: $0, sound: PlayingSound(
                    route: route, isPlaying: true, isInCall: inCall, volume: $0 * 100 - 100, softest: -100
                ))
            }
        }
        func volume(of device: String) -> Double? {
            if missedReads > 0 {
                missedReads -= 1
                return nil
            }
            // Report the previous value once, then let the write take effect.
            let reported = volumes[device]
            if let pending {
                volumes[device] = pending
                self.pending = nil
            }
            return reported
        }
        func levels(at position: Double, of device: String) -> (volume: Double, softest: Double)? {
            guard volumes[device] != nil else { return nil }
            return (position * 100 - 100, -100)
        }
        func volume(at decibels: Double, of _: String) -> Double? { decibels / 100 + 1 }
        func setVolume(_ volume: Double, of device: String) {
            if let captureNoteAtWrite, firstNote == nil {
                firstNote = try? Data(contentsOf: captureNoteAtWrite)
            }
            guard refusals == 0 else {
                refusals -= 1
                return
            }
            if volume == 0.8 { onRestore?() }
            let taken = step > 0 ? (volume / step).rounded() * step : volume
            if delayLowering, volume < 0.8 {
                pending = taken
            } else {
                volumes[device] = taken
                if let manualLevel {
                    volumes[device] = manualLevel
                    self.manualLevel = nil
                }
            }
        }
    }

    private var note: URL!

    override func setUp() {
        note = FileManager.default.temporaryDirectory.appending(path: "volume-\(UUID().uuidString).json")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: note) }

    private func makeController(_ driver: FakeVolume, delay: DispatchTimeInterval = .seconds(0)) -> QuieterSoundController {
        QuieterSoundController(driver: driver, note: note, delay: delay)
    }

    private func end(_ controller: QuieterSoundController) {
        controller.dictationEnded()
        // Once for the end, and once for what it put off.
        controller.settleForTests()
        controller.settleForTests()
    }

    private var isNoteThere: Bool { FileManager.default.fileExists(atPath: note.path) }

    func testTheSoundGoesDownAndComesBack() throws {
        let driver = FakeVolume()
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: true)
        controller.settleForTests()
        XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001)
        XCTAssertEqual(driver.isMusicPaused, true)
        XCTAssertTrue(isNoteThere)

        end(controller)
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
        end(controller)
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
    }

    func testAVolumeMovedDuringTheDictationStays() {
        let driver = FakeVolume()
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        driver.volumes["speakers"] = 0.3
        end(controller)
        XCTAssertEqual(driver.volumes["speakers"], 0.3)
        XCTAssertFalse(isNoteThere)
    }

    func testLoweringCanArriveAfterTheFirstRead() {
        let driver = FakeVolume()
        driver.delayLowering = true
        let restored = expectation(description: "the late change was ours")
        driver.onRestore = { restored.fulfill() }
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.dictationEnded()
        wait(for: [restored], timeout: 2)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    func testAFloatRoundingErrorDoesNotStrandTheVolume() {
        let driver = FakeVolume()
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        driver.volumes["speakers"] = Double(Float(0.65).nextUp)
        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    func testAHandJustAfterLoweringWinsEvenAcrossTwoTakes() {
        for level in [0.0, 0.3, 0.652, 0.6875] {
            let driver = FakeVolume()
            driver.manualLevel = level
            let controller = makeController(driver, delay: .seconds(60))
            controller.dictationStarted(isMusicPaused: false)
            controller.dictationEnded()
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            XCTAssertEqual(driver.volumes["speakers"], level)
            controller.appQuits()
            XCTAssertEqual(driver.volumes["speakers"], level)
            XCTAssertFalse(isNoteThere)
        }
    }

    /// The nearest step of the device is not the person's hand.
    func testADeviceWithStepsGetsItsVolumeBack() {
        let driver = FakeVolume()
        driver.step = 1.0 / 16
        driver.volumes["speakers"] = 13.0 / 16
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 11.0 / 16)
        end(controller)
        XCTAssertEqual(driver.volumes["speakers"], 13.0 / 16)
    }

    func testHeadphonesPluggedInMeanwhileAreNotTouched() {
        let driver = FakeVolume()
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        driver.device = "headphones"
        driver.route = .wired
        end(controller)
        XCTAssertEqual(driver.volumes, ["speakers": 0.8, "headphones": 0.5])

        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["headphones"], 0.5)
    }

    /// The second dictation comes before the sound is back: it stays down, and
    /// comes back to where it was before the first.
    func testTwoDictationsCloseTogether() throws {
        let driver = FakeVolume()
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.dictationEnded()
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001)
        controller.appQuits()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
    }

    func testALateLoweringIsStillHeldForTheSecondTake() throws {
        let driver = FakeVolume()
        driver.delayLowering = true
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.dictationEnded()
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        _ = driver.volume(of: "speakers")
        controller.macWoke()
        controller.settleForTests()
        XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001)
        controller.appQuits()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
    }

    func testACallBetweenCloseTakesGetsTheVolumeBackAtOnce() throws {
        let driver = FakeVolume()
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.dictationEnded()
        controller.settleForTests()
        XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001)

        driver.inCall = true
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
        controller.appQuits()
    }

    func testAfterACrashTheNextLaunchGivesTheVolumeBack() {
        let driver = FakeVolume()
        let crashed = makeController(driver)
        crashed.dictationStarted(isMusicPaused: false)
        crashed.settleForTests()

        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    func testFirstNoteSufficesAfterACrashOnASteppedDevice() throws {
        let driver = FakeVolume()
        driver.step = 1.0 / 16
        driver.volumes["speakers"] = 13.0 / 16
        driver.captureNoteAtWrite = note
        let crashed = makeController(driver)
        crashed.dictationStarted(isMusicPaused: false)
        crashed.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 11.0 / 16)

        // Only the bytes already on disk when the setter ran survived.
        let data = try XCTUnwrap(driver.firstNote)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["device", "before"])
        XCTAssertEqual(fields["device"] as? String, "speakers")
        XCTAssertEqual(fields["before"] as? Double, 13.0 / 16)
        try data.write(to: note)
        driver.device = "headphones"
        driver.route = .wired
        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes, ["speakers": 13.0 / 16, "headphones": 0.5])
        XCTAssertFalse(isNoteThere)
    }

    func testAMissingDeviceKeepsItsNoteAcrossAnotherTakeAndQuit() throws {
        let driver = FakeVolume()
        let crashed = makeController(driver)
        crashed.dictationStarted(isMusicPaused: false)
        crashed.settleForTests()
        let saved = try Data(contentsOf: note)
        let quiet = try XCTUnwrap(driver.volumes.removeValue(forKey: "speakers"))
        driver.device = "other"
        driver.volumes["other"] = 0.9

        let next = makeController(driver)
        next.appLaunched()
        next.dictationStarted(isMusicPaused: false)
        next.appQuits()
        XCTAssertEqual(driver.volumes["other"], 0.9)
        XCTAssertEqual(try Data(contentsOf: note), saved)

        driver.volumes["speakers"] = quiet
        let last = makeController(driver)
        last.appLaunched()
        last.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    func testCrashRecoveryLeavesAManualStepAlone() {
        let driver = FakeVolume()
        driver.step = 1.0 / 16
        driver.volumes["speakers"] = 13.0 / 16
        let crashed = makeController(driver)
        crashed.dictationStarted(isMusicPaused: false)
        crashed.settleForTests()
        driver.volumes["speakers"] = 10.0 / 16
        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 10.0 / 16)
        XCTAssertFalse(isNoteThere)
    }

    /// A device can refuse its old volume, or be gone just then. No dictation
    /// comes after this one, so nothing else would bring the sound back.
    func testAWayBackThatFailsIsTriedAgain() {
        for isGone in [false, true] {
            let driver = FakeVolume()
            let controller = makeController(driver)
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            if isGone { driver.missedReads = 1 } else { driver.refusals = 1 }
            let restored = expectation(description: "retry without another take")
            driver.onRestore = { [note = note!] in
                XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
                restored.fulfill()
            }
            controller.dictationEnded()
            wait(for: [restored], timeout: 2)
            controller.settleForTests()
            XCTAssertEqual(driver.volumes["speakers"], 0.8, "gone: \(isGone)")
            XCTAssertFalse(isNoteThere)
        }
    }

    func testWakeOnlyBringsForwardAnOutstandingRestore() throws {
        let driver = FakeVolume()
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.macWoke()
        controller.settleForTests()
        XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001)
        controller.dictationEnded()
        controller.macWoke()
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    /// An app that quits has no time to try again. The next launch does it.
    func testAWayBackThatFailedAtQuittingIsLeftToTheNextLaunch() {
        let driver = FakeVolume()
        let quits = makeController(driver)
        quits.dictationStarted(isMusicPaused: false)
        quits.settleForTests()
        driver.refusals = 1
        quits.appQuits()
        XCTAssertTrue(isNoteThere)

        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    func testAWriteThatHasNotReachedTheOldLevelIsNotConfirmation() {
        let driver = FakeVolume()
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        driver.step = 1.0 / 16
        controller.appQuits()
        XCTAssertEqual(driver.volumes["speakers"], 13.0 / 16)
        XCTAssertTrue(isNoteThere)
    }

    @MainActor
    func testOnePauseCannotSilenceTwoPlayers() {
        let music = AudioProcess(bundleID: "com.apple.Music", isPlaying: true, isUsingMicrophone: false)
        let player = AudioProcess(bundleID: "com.spotify.client", isPlaying: true, isUsingMicrophone: false)
        let helper = AudioProcess(bundleID: "com.spotify.client.helper", isPlaying: true, isUsingMicrophone: false)
        XCTAssertEqual(PausableMedia.activePlayerCount([music, player, helper]), 2)
        XCTAssertEqual(PausableMedia.activePlayerCount([helper, player]), 1)
        XCTAssertTrue(PausableMedia.isHeard([music, player], isMusicPaused: true))
        XCTAssertFalse(PausableMedia.isHeard([helper, player], isMusicPaused: true))

        // The first player may disappear before the microphone opens.
        final class TwoPlayers: MediaTransportDriving, @unchecked Sendable {
            var count = 2
            func activePlayerCount() -> Int { count }
            func isMediaActivelyPlaying() -> Bool { count > 0 }
            func activeOutputRoute() -> MediaOutputRoute { .speakers }
            func sendPause() { count -= 1 }
            func sendResume() { count += 1 }
        }

        let driver = TwoPlayers()
        let media = MediaPlaybackController(driver: driver, rules: MediaAutoPauseRules(resumeDelaySeconds: 0),
                                            isEnabled: true)
        media.handleDictationStarted()
        XCTAssertEqual(driver.count, 1)
        XCTAssertTrue(PausableMedia.isHeard([player], isMusicPaused: media.didPauseMediaForCurrentSession))
        media.handleDictationEnded()
        XCTAssertEqual(driver.count, 2)
    }

    @MainActor
    func testTheSoundSwitchNeedsProcessInformation() {
        let rows = SettingsPlan.rows(of: .dictation)
        XCTAssertEqual(rows.filter { SettingsPage.supports($0, hasAudioProcesses: false) },
                       rows.filter { $0 != .quieterSound })
        XCTAssertEqual(rows.filter { SettingsPage.supports($0, hasAudioProcesses: true) }, rows)
        if #available(macOS 14.2, *) {
            XCTAssertTrue(SettingsPage.supports(.quieterSound))
        } else {
            XCTAssertFalse(SettingsPage.supports(.quieterSound))
        }
    }

    /// Music that was just paused goes on sending silence. A browser does not.
    func testPausedMusicIsNotHeard() {
        let music = AudioProcess(bundleID: "com.spotify.client.helper", isPlaying: true, isUsingMicrophone: false)
        let browser = AudioProcess(bundleID: "com.apple.WebKit.GPU", isPlaying: true, isUsingMicrophone: false)
        let quiet = AudioProcess(bundleID: "com.apple.Notes", isPlaying: false, isUsingMicrophone: true)
        XCTAssertTrue(PausableMedia.isHeard([music], isMusicPaused: false))
        XCTAssertFalse(PausableMedia.isHeard([music, quiet], isMusicPaused: true))
        XCTAssertTrue(PausableMedia.isHeard([music, browser], isMusicPaused: true))
    }
}

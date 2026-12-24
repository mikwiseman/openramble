import DictationCore
import XCTest
@testable import OpenRamble

/// The Mac's own sound goes down while the person dictates, and comes back.
/// `QuieterSoundPolicyTests` says when and how far.
final class QuieterSoundTests: XCTestCase {
    /// Loudspeakers whose control stands 100 decibels above nothing.
    private final class FakeVolume: SoundVolumeDriving, @unchecked Sendable {
        var device = "speakers"
        var route = MediaOutputRoute.speakers
        var volumes = ["speakers": 0.8, "headphones": 0.5]
        var isMusicPaused: Bool?
        /// The steps that the device has.
        var step = 0.0

        func output(isMusicPaused: Bool) -> SoundOutput? {
            self.isMusicPaused = isMusicPaused
            return volumes[device].map {
                SoundOutput(device: device, volume: $0, sound: PlayingSound(
                    route: route, isPlaying: true, isInCall: false, volume: $0 * 100 - 100, softest: -100
                ))
            }
        }
        func volume(of device: String) -> Double? { volumes[device] }
        func volume(at decibels: Double, of _: String) -> Double? { decibels / 100 + 1 }
        func setVolume(_ volume: Double, of device: String) {
            volumes[device] = step > 0 ? (volume / step).rounded() * step : volume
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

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
        private let callLock = NSLock()
        private var call = false
        var isInCall: Bool {
            get { callLock.withLock { call } }
            set { callLock.withLock { call = newValue } }
        }
        /// The steps that the device has.
        var step = 0.0
        var decibelStep = 0.0
        var writes: [Double] = []
        var onSettledRead: (() -> Void)?
        /// How often it will not do what it is told.
        var refusals = 0
        var missedReads = 0
        var missedLevels = 0
        var delayLowering = false
        var delayRaising = false
        var pending: Double?
        var levelDuringConversion: Double?
        var manualLevel: Double?
        var onRestore: (() -> Void)?
        var captureNoteAtWrite: URL?
        var firstNote: Data?

        func output(isMusicPaused: Bool) -> SoundOutput? {
            self.isMusicPaused = isMusicPaused
            return volumes[device].map {
                SoundOutput(device: device, volume: $0, sound: PlayingSound(
                    route: route, isPlaying: true, isInCall: isInCall, volume: decibels(at: $0), softest: -100
                ))
            }
        }
        func stillCurrent(_ output: SoundOutput) -> Bool {
            device == output.device && isSpeakerOutput(device) && volumes[device] == output.volume
        }
        func isSpeakerOutput(_ device: String) -> Bool {
            device == self.device ? route == .speakers : device == "speakers"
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
            } else {
                onSettledRead?()
                onSettledRead = nil
            }
            // The hand moves just after the synchronous read, before the next event.
            if let manualLevel {
                volumes[device] = manualLevel
                self.manualLevel = nil
            }
            return reported
        }
        func levels(at position: Double, of device: String) -> (volume: Double, softest: Double)? {
            if missedLevels > 0 {
                missedLevels -= 1
                return nil
            }
            guard volumes[device] != nil else { return nil }
            return (decibels(at: position), -100)
        }
        private func decibels(at position: Double) -> Double {
            (decibelStep > 0 ? position * position : position) * 100 - 100
        }
        func volume(at decibels: Double, of device: String) -> Double? {
            if let levelDuringConversion { volumes[device] = levelDuringConversion }
            let fraction = decibels / 100 + 1
            return decibelStep > 0 ? fraction.squareRoot() : fraction
        }
        func rounded(_ volume: Double) -> Double {
            if decibelStep > 0 {
                let level = (decibels(at: volume) + 100) / decibelStep
                return (level.rounded() * decibelStep / 100).squareRoot()
            }
            return step > 0 ? (volume / step).rounded() * step : volume
        }
        func setVolume(_ volume: Double, of device: String) {
            writes.append(volume)
            if let captureNoteAtWrite, firstNote == nil {
                firstNote = try? Data(contentsOf: captureNoteAtWrite)
            }
            guard refusals == 0 else {
                refusals -= 1
                return
            }
            if volume == 0.8 { onRestore?() }
            let taken = rounded(volume)
            if volume < 0.8 ? delayLowering : delayRaising {
                pending = taken
            } else {
                volumes[device] = taken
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

    /// Halfway up, the speakers of a Mac stand at -18.6 decibels. Asked for
    /// the decibels there they say -31.75, and the sound went down twice as far.
    func testTheLevelIsSearchedOnTheCurveThatTheSpeakersFollow() throws {
        func position(_ decibels: Double) -> Double? {
            let share = decibels / 63.5 + 1
            return share * share
        }
        for step in 1...16 {
            let place = Double(step) / 16
            let level = try XCTUnwrap(SystemSoundVolumeDriver.decibels(
                at: place, softest: -63.5, loudest: 0, position: position
            ))
            XCTAssertEqual(level, 63.5 * (place.squareRoot() - 1), accuracy: 0.01)
        }
        XCTAssertNil(SystemSoundVolumeDriver.decibels(at: 0.5, softest: -63.5, loudest: 0, position: { _ in nil }))
    }

    /// The same on the speakers of this Mac, if it has any. It only asks them.
    /// The room is for coarse steps. The straight line is off by up to 0.25.
    func testTheRealSpeakersLeadFromALevelBackToItsPosition() throws {
        let driver = SystemSoundVolumeDriver()
        guard let device = AudioInputDevices.defaultOutputDescriptor()?.id, driver.isSpeakerOutput(device),
              driver.levels(at: 0.5, of: device) != nil
        else { throw XCTSkip("no loudspeakers with a volume") }
        for step in 1...16 {
            let place = Double(step) / 16
            let level = try XCTUnwrap(driver.levels(at: place, of: device)).volume
            let back = try XCTUnwrap(driver.volume(at: level, of: device))
            XCTAssertEqual(back, place, accuracy: 0.02)
        }
    }

    func testTurningDownByHandWhileTheTargetIsCalculatedWins() {
        let driver = FakeVolume()
        driver.levelDuringConversion = 0.2
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertTrue(driver.writes.isEmpty)
        XCTAssertEqual(driver.volumes["speakers"], 0.2)
        XCTAssertFalse(isNoteThere)
        end(controller)
        XCTAssertEqual(driver.volumes["speakers"], 0.2)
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
        for level in [0.0, 0.3, 0.65.nextUp, 0.652, 0.6875, 0.8, 0.9] {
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
            XCTAssertEqual(driver.writes.count, 1)
            XCTAssertFalse(isNoteThere)
        }
    }

    /// The slider goes down and back to the very level that was asked for.
    func testADragBackToTheSameLevelIsNotTakenBack() throws {
        let driver = FakeVolume()
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        let low = try XCTUnwrap(driver.volumes["speakers"])
        driver.volumes["speakers"] = 0.3
        let seen = expectation(description: "a reading in the middle of the drag")
        driver.onSettledRead = { seen.fulfill() }
        wait(for: [seen], timeout: 2)
        controller.settleForTests()
        driver.volumes["speakers"] = low
        end(controller)
        XCTAssertEqual(driver.volumes["speakers"], low)
        XCTAssertEqual(driver.writes.count, 1)
        XCTAssertFalse(isNoteThere)
    }

    func testADragBackToTheRequestSurvivesARelaunch() throws {
        let driver = FakeVolume()
        driver.delayLowering = true
        driver.manualLevel = 0.3
        let seen = expectation(description: "speaker read during the drag")
        driver.onSettledRead = { seen.fulfill() }
        do {
            let first = makeController(driver)
            first.dictationStarted(isMusicPaused: false)
            wait(for: [seen], timeout: 2)
            first.settleForTests()
            // The app ends before it can run appQuits.
        }
        let requested = try XCTUnwrap(driver.writes.first)
        driver.volumes["speakers"] = requested
        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], requested)
        XCTAssertEqual(driver.writes.count, 1)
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

    func testADeviceThatFirstRepeatsTheRequestGetsItsVolumeBack() {
        for hand in [nil, 0.655] as [Double?] {
            let driver = FakeVolume()
            // Asked for 0.65, it says 0.65 once and 0.652 from then on.
            driver.manualLevel = 0.652
            let controller = makeController(driver)
            controller.dictationStarted(isMusicPaused: false)
            let settled = expectation(description: "the readings after the write")
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(500)) { settled.fulfill() }
            wait(for: [settled], timeout: 5)
            controller.settleForTests()
            if let hand { driver.volumes["speakers"] = hand }
            end(controller)
            XCTAssertEqual(driver.volumes["speakers"], hand ?? 0.8)
            XCTAssertFalse(isNoteThere)
        }
    }

    func testRandomScalarStepsAndDecibelStepsOnACurvedControl() throws {
        for _ in 0..<200 {
            for curved in [false, true] {
                let driver = FakeVolume()
                if curved {
                    driver.decibelStep = Double.random(in: 0.25...3)
                } else {
                    driver.step = Double.random(in: 0.0005...0.2)
                }
                let before = driver.rounded(0.8)
                driver.volumes["speakers"] = before
                let context = "scalar step \(driver.step), dB step \(driver.decibelStep)"
                let controller = makeController(driver)
                controller.dictationStarted(isMusicPaused: false)
                controller.settleForTests()
                XCTAssertLessThan(try XCTUnwrap(driver.volumes["speakers"]), before, context)
                end(controller)
                XCTAssertEqual(driver.volumes["speakers"], before, context)
                XCTAssertEqual(driver.writes.count, 2, context)
                XCTAssertTrue(driver.writes.allSatisfy { $0 <= before }, context)
                XCTAssertFalse(isNoteThere, context)
            }
        }
    }

    func testADeviceThatRoundsStraightToZeroGetsItsVolumeBack() {
        let driver = FakeVolume()
        driver.step = 0.2
        driver.volumes["speakers"] = 0.2
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0)
        end(controller)
        XCTAssertEqual(driver.volumes["speakers"], 0.2)
        XCTAssertFalse(isNoteThere)
    }

    func testALateReadingProtectsEvenAMoveToTheExactRequest() throws {
        for missed in 0...2 {
            let driver = FakeVolume()
            driver.step = 0.1
            driver.delayLowering = true
            driver.missedReads = missed
            let settled = expectation(description: "read the rounded level after a stale answer")
            driver.onSettledRead = { settled.fulfill() }
            let controller = makeController(driver)
            controller.dictationStarted(isMusicPaused: false)
            wait(for: [settled], timeout: 1)
            controller.settleForTests()
            let requested = try XCTUnwrap(driver.writes.first)
            XCTAssertNotEqual(driver.volumes["speakers"], requested)
            driver.volumes["speakers"] = requested
            end(controller)
            XCTAssertEqual(driver.volumes["speakers"], requested)
            XCTAssertEqual(driver.writes.count, 1)
            XCTAssertFalse(isNoteThere)
        }
    }

    func testASecondStartCanBeTheFirstToSeeTheRoundedLevel() {
        let driver = FakeVolume()
        driver.step = 0.1
        driver.delayLowering = true
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.dictationEnded()
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(driver.writes.count, 1)
        XCTAssertTrue(isNoteThere)
        driver.volumes["speakers"] = 0.651
        controller.appQuits()
        XCTAssertEqual(driver.volumes["speakers"], 0.651)
        XCTAssertFalse(isNoteThere)
    }

    func testLateRoundedWriteSurvivesARefusal() {
        let driver = FakeVolume()
        driver.step = 0.1
        driver.delayLowering = true
        let restored = expectation(description: "retry the rounded level")
        driver.onRestore = { restored.fulfill() }
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        driver.refusals = 1
        controller.dictationEnded()
        wait(for: [restored], timeout: 2)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertEqual(driver.writes.count, 3)
        XCTAssertFalse(isNoteThere)
    }

    func testOnlyAnUnobservedLevelUsesTheRoundingAllowance() {
        let lower = 0.65 - 0.055
        let upper = 0.65 + 0.055
        let cases = [(0.0, 0.0), (lower.nextDown, lower.nextDown), (lower, 0.8),
                     (upper, 0.8), (upper.nextUp, upper.nextUp)]
        for crash in [false, true] {
            for (level, expected) in cases {
                let driver = FakeVolume()
                driver.delayLowering = !crash
                driver.manualLevel = level
                let controller = makeController(driver)
                controller.dictationStarted(isMusicPaused: false)
                controller.settleForTests()
                if crash {
                    let next = makeController(driver)
                    next.appLaunched()
                    next.settleForTests()
                } else {
                    end(controller)
                }
                XCTAssertEqual(driver.volumes["speakers"], expected, "level \(level), crash \(crash)")
                XCTAssertFalse(isNoteThere)
            }
        }
    }

    func testTheOriginalNoteRestoresAnOffTargetStepAfterACrash() throws {
        let driver = FakeVolume()
        driver.step = 0.0083333
        let before = driver.rounded(0.8)
        driver.volumes["speakers"] = before
        driver.captureNoteAtWrite = note
        let crashed = makeController(driver)
        crashed.dictationStarted(isMusicPaused: false)
        crashed.settleForTests()
        XCTAssertNotEqual(driver.volumes["speakers"], driver.writes.first)
        XCTAssertEqual(try Data(contentsOf: note), try XCTUnwrap(driver.firstNote))

        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], before)
        XCTAssertFalse(isNoteThere)
    }

    func testRoundedLevelCarriesUntilACallOrTheDeviceReturns() throws {
        for call in [false, true] {
            let driver = FakeVolume()
            driver.step = 0.0166667
            let before = driver.rounded(0.75)
            driver.volumes["speakers"] = before
            let controller = makeController(driver, delay: .seconds(60))
            controller.dictationStarted(isMusicPaused: false)
            controller.dictationEnded()
            controller.settleForTests()
            let low = try XCTUnwrap(driver.volumes["speakers"])
            XCTAssertNotEqual(low, try XCTUnwrap(driver.writes.first))
            driver.isInCall = call
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            if !call {
                XCTAssertEqual(driver.volumes["speakers"], low)
                XCTAssertEqual(driver.writes.count, 1)
                XCTAssertTrue(isNoteThere)
                driver.volumes["speakers"] = nil
                controller.dictationEnded()
                controller.macWoke()
                controller.settleForTests()
                XCTAssertTrue(isNoteThere)
                driver.volumes["speakers"] = low
                controller.macWoke()
                controller.settleForTests()
            }
            XCTAssertEqual(driver.volumes["speakers"], before)
            XCTAssertFalse(isNoteThere)
        }
    }

    func testTheHeadphoneJackCanShareTheSpeakerDeviceID() throws {
        for sameLevel in [true, false] {
            let driver = FakeVolume()
            let controller = makeController(driver, delay: .seconds(60))
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            let low = try XCTUnwrap(driver.volumes["speakers"])

            // The source changes on one built-in device. Each has its own level.
            driver.route = .wired
            let headphones = sameLevel ? low : 0.4
            driver.volumes["speakers"] = headphones
            controller.dictationEnded()
            controller.macWoke()
            controller.settleForTests()
            XCTAssertEqual(driver.volumes["speakers"], headphones)
            XCTAssertEqual(driver.writes.count, 1)
            XCTAssertTrue(isNoteThere)

            driver.route = .speakers
            driver.volumes["speakers"] = low
            controller.macWoke()
            controller.settleForTests()
            XCTAssertEqual(driver.volumes["speakers"], 0.8)
            XCTAssertFalse(isNoteThere)
        }
    }

    func testAFirstTakeAfterUnpluggingInheritsTheLoweredSpeakersOnRelaunch() throws {
        let driver = FakeVolume()
        let first = makeController(driver)
        first.dictationStarted(isMusicPaused: false)
        first.settleForTests()
        let low = try XCTUnwrap(driver.volumes["speakers"])
        driver.route = .wired
        driver.volumes["speakers"] = 0.4
        first.appQuits()

        let next = makeController(driver, delay: .seconds(60))
        next.appLaunched()
        next.settleForTests()
        XCTAssertTrue(isNoteThere)
        // The jack and speakers share an ID. Start before the restore retry.
        driver.route = .speakers
        driver.volumes["speakers"] = low
        next.dictationStarted(isMusicPaused: false)
        next.macWoke()
        next.settleForTests()
        XCTAssertEqual(driver.writes, [low])
        XCTAssertEqual(driver.volumes["speakers"], low)
        next.appQuits()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    func testACallAfterUnpluggingStillRetriesIfTheSpeakerCurveIsNotReady() throws {
        let driver = FakeVolume()
        let first = makeController(driver)
        first.dictationStarted(isMusicPaused: false)
        first.settleForTests()
        let low = try XCTUnwrap(driver.volumes["speakers"])
        driver.route = .wired
        driver.volumes["speakers"] = 0.4
        first.appQuits()

        let next = makeController(driver)
        next.appLaunched()
        next.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.4)
        XCTAssertTrue(isNoteThere)
        driver.route = .speakers
        driver.volumes["speakers"] = low
        driver.missedLevels = 1
        driver.isInCall = true
        next.dictationStarted(isMusicPaused: false)
        next.macWoke()
        next.settleForTests()
        XCTAssertEqual(driver.writes, [low, 0.8])
        XCTAssertFalse(isNoteThere)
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

    /// The person turns the sound up or down, pauses with Space and goes on.
    /// It is one dictation, so the level stays. The next one starts anew.
    func testAPauseDoesNotUndoAHand() throws {
        for level in [0.3, 0.9] {
            let driver = FakeVolume()
            driver.step = 0.1 // No settling reads: the pause is the first to see the hand.
            let controller = makeController(driver)
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            driver.volumes["speakers"] = level
            for _ in 0..<2 {
                controller.dictationEnded(isPause: true)
                controller.settleForTests()
                controller.settleForTests()
                XCTAssertFalse(isNoteThere)
                controller.dictationStarted(isMusicPaused: false)
                controller.settleForTests()
                XCTAssertEqual(driver.volumes["speakers"], level)
                XCTAssertEqual(driver.writes.count, 1)
            }
            end(controller)
            XCTAssertEqual(driver.volumes["speakers"], level)
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            XCTAssertLessThan(try XCTUnwrap(driver.volumes["speakers"]), level)
            controller.appQuits()
        }
    }

    /// Without a hand a pause gives the sound back, and the rest is quiet again.
    func testAPauseWithoutAHandLowersAgainFromTheLevelItFinds() throws {
        for isLate in [false, true] {
            let driver = FakeVolume()
            driver.step = 0.1 // No settling reads: the next one checks the way back.
            driver.delayRaising = isLate
            let controller = makeController(driver)
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            let checked = expectation(description: "the sound is back during the pause")
            driver.onRestore = { [unowned driver] in driver.onSettledRead = { checked.fulfill() } }
            controller.dictationEnded(isPause: true)
            wait(for: [checked], timeout: 2)
            controller.settleForTests()
            XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.8, accuracy: 0.001)
            XCTAssertFalse(isNoteThere)
            driver.volumes["speakers"] = 0.7
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            XCTAssertLessThan(try XCTUnwrap(driver.volumes["speakers"]), 0.65, "late: \(isLate)")
            controller.appQuits()
        }
    }

    /// Speakers can answer our way back late too. That is nobody's hand.
    func testATakeAfterALateReturnGoesDownAgain() throws {
        for call in [false, true] {
            let driver = FakeVolume()
            driver.delayRaising = true
            let controller = makeController(driver, delay: .seconds(60))
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            let returned = expectation(description: "asked for the old level")
            driver.onRestore = { returned.fulfill() }
            if call { driver.isInCall = true } else { controller.dictationEnded(); controller.macWoke() }
            wait(for: [returned], timeout: 3)
            controller.settleForTests()
            if call {
                // Let the check after it see the level that came late.
                let checked = expectation(description: "the check after the call")
                driver.onSettledRead = { checked.fulfill() }
                wait(for: [checked], timeout: 2)
                driver.isInCall = false
                controller.dictationEnded()
            }
            XCTAssertEqual(driver.volumes["speakers"], 0.8)
            driver.onRestore = nil
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001, "call: \(call)")
            XCTAssertTrue(isNoteThere)
            driver.delayRaising = false
            controller.appQuits()
            XCTAssertEqual(driver.volumes["speakers"], 0.8)
            XCTAssertFalse(isNoteThere)
        }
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

    func testACallStartingWhileTheSpeakersAreDownGetsTheVolumeBack() throws {
        let driver = FakeVolume()
        let restored = expectation(description: "speakers restored before key-up")
        driver.onRestore = { restored.fulfill() }
        let controller = makeController(driver)
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001)

        driver.isInCall = true
        wait(for: [restored], timeout: 3)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.8)
        XCTAssertFalse(isNoteThere)
    }

    func testACallThatFindsAManualChangeLeavesItAloneOnQuickResume() {
        let driver = FakeVolume()
        driver.step = 0.1 // The device answers with its own step, so no settling reads follow.
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertTrue(isNoteThere)

        let seen = expectation(description: "the call check sees the new level")
        driver.volumes["speakers"] = 0.3
        driver.onSettledRead = { seen.fulfill() }
        driver.isInCall = true
        wait(for: [seen], timeout: 3)
        controller.settleForTests()
        XCTAssertFalse(isNoteThere)

        driver.isInCall = false
        controller.dictationEnded()
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertEqual(driver.volumes["speakers"], 0.3)
        XCTAssertEqual(driver.writes.count, 1)
        XCTAssertFalse(isNoteThere)
        controller.appQuits()
    }

    func testAHandSeenOnResumeDuringACallNeedsNoSecondRead() throws {
        let driver = FakeVolume()
        driver.step = 0.1
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        let low = try XCTUnwrap(driver.volumes["speakers"])
        controller.dictationEnded()
        driver.volumes["speakers"] = 0.3
        driver.missedReads = 1
        driver.isInCall = true
        controller.dictationStarted(isMusicPaused: false)
        controller.settleForTests()
        XCTAssertFalse(isNoteThere)

        // The drag ends at the old request after the speakers answer again.
        driver.missedReads = 0
        driver.volumes["speakers"] = low
        controller.macWoke()
        controller.appQuits()
        XCTAssertEqual(driver.writes.count, 1)
        XCTAssertEqual(driver.volumes["speakers"], low)
    }

    func testAQuickResumeDuringACallDoesNotForgetAnEarlierDrag() throws {
        let driver = FakeVolume()
        driver.delayLowering = true
        driver.manualLevel = 0.3
        let seen = expectation(description: "speaker read during the drag")
        driver.onSettledRead = { seen.fulfill() }
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        wait(for: [seen], timeout: 2)
        controller.settleForTests()
        let low = try XCTUnwrap(driver.writes.first)
        driver.volumes["speakers"] = low
        XCTAssertFalse(isNoteThere)

        for call in [true, false] {
            driver.isInCall = call
            controller.dictationEnded()
            controller.dictationStarted(isMusicPaused: false)
            controller.settleForTests()
            XCTAssertEqual(driver.writes, [low])
            XCTAssertFalse(isNoteThere)
        }
        controller.appQuits()
        XCTAssertEqual(driver.volumes["speakers"], low)
    }

    func testACallBetweenCloseTakesGetsTheVolumeBackAtOnce() throws {
        let driver = FakeVolume()
        let controller = makeController(driver, delay: .seconds(60))
        controller.dictationStarted(isMusicPaused: false)
        controller.dictationEnded()
        controller.settleForTests()
        XCTAssertEqual(try XCTUnwrap(driver.volumes["speakers"]), 0.65, accuracy: 0.001)

        driver.isInCall = true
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
        let rows = SettingsPlan.rows(of: .dictation, hasAudioProcesses: true)
        XCTAssertTrue(rows.contains(.quieterSound))
        XCTAssertEqual(SettingsPlan.rows(of: .dictation, hasAudioProcesses: false), rows.filter { $0 != .quieterSound })
        // The search offers only what the page has.
        let title = Setting.quieterSound.title
        XCTAssertEqual(Setting.matching(title, hasAudioProcesses: true), [.quieterSound])
        XCTAssertEqual(Setting.matching(title, hasAudioProcesses: false), [])
        if #available(macOS 14.2, *) {
            XCTAssertEqual(SettingsPlan.rows(of: .dictation), rows)
        } else {
            XCTAssertFalse(SettingsPlan.rows(of: .dictation).contains(.quieterSound))
        }
    }

    func testListeningToACallKeepsTheSpeakersUpEvenWithMusicPlaying() {
        let music = AudioProcess(bundleID: "com.apple.Music", isPlaying: true, isUsingMicrophone: false)
        for id in ["us.zoom.xos", "com.microsoft.teams2.helper", "com.hnc.Discord.helper.renderer",
                   "com.apple.FaceTime", "com.apple.avconferenced"] {
            let call = AudioProcess(bundleID: id, isPlaying: true, isUsingMicrophone: false)
            XCTAssertTrue(PausableMedia.isInCall([call]), id)
            XCTAssertTrue(PausableMedia.isInCall([music, call]), id)
        }
    }

    func testAMessageSoundDuringATakeIsNotACallThatBegan() {
        let video = AudioProcess(bundleID: "com.google.Chrome.helper", isPlaying: true, isUsingMicrophone: false)
        for id in ["ru.keepcoder.Telegram", "com.tinyspeck.slackmacgap.helper", "net.whatsapp.WhatsApp"] {
            let sound = AudioProcess(bundleID: id, isPlaying: true, isUsingMicrophone: false)
            XCTAssertFalse(PausableMedia.hasCallBegun([video, sound]), id)
            let answered = AudioProcess(bundleID: id, isPlaying: true, isUsingMicrophone: true)
            XCTAssertTrue(PausableMedia.hasCallBegun([video, answered]), id)
        }
        let service = AudioProcess(bundleID: "com.apple.CoreSpeech", isPlaying: false, isUsingMicrophone: true)
        XCTAssertFalse(PausableMedia.hasCallBegun([video, service]))
    }

    func testAnIdleCallAppOrABrowserPlayingAVideoDoesNotPreventQuieterSound() {
        let idle = AudioProcess(bundleID: "us.zoom.xos", isPlaying: false, isUsingMicrophone: false)
        for id in ["com.apple.Music", "com.google.Chrome.helper", "com.apple.WebKit.GPU",
                   "us.zoom.xos.helperTool", "us.zoom.xos-other", nil] {
            let playing = AudioProcess(bundleID: id, isPlaying: true, isUsingMicrophone: false)
            XCTAssertFalse(PausableMedia.isInCall([idle, playing]), id ?? "unknown output")
        }
    }

    func testTheSystemsOwnSpeechServiceIsNoCall() {
        let service = AudioProcess(bundleID: "com.apple.CoreSpeech", isPlaying: false, isUsingMicrophone: true)
        let phone = AudioProcess(bundleID: "com.apple.avconferenced", isPlaying: true, isUsingMicrophone: true)
        let browser = AudioProcess(bundleID: "com.google.Chrome.helper", isPlaying: true, isUsingMicrophone: true)
        let unknown = AudioProcess(bundleID: nil, isPlaying: false, isUsingMicrophone: true)
        let music = AudioProcess(bundleID: "com.apple.Music", isPlaying: true, isUsingMicrophone: false)
        XCTAssertFalse(PausableMedia.isInCall([music, service]))
        XCTAssertTrue(PausableMedia.isInCall([service, phone]))
        XCTAssertTrue(PausableMedia.isInCall([service, browser]))
        XCTAssertTrue(PausableMedia.isInCall([unknown]))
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

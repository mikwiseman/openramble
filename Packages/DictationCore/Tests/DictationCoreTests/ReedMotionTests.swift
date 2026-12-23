import XCTest

@testable import DictationCore

@MainActor
final class ReedMotionTests: XCTestCase {
    private var clock = 100.0

    /// Runs `motion` for `seconds`, sixty pictures a second.
    private func run(_ motion: ReedMotion, _ seconds: Double, width: Double = 72, still: Bool = false) {
        for _ in 0..<Int((seconds * 60).rounded()) {
            clock += 1.0 / 60
            motion.move(width: width, height: 28, at: clock, still: still)
        }
    }

    func testNothingRunsBeforeARecordingAndAfterTheFieldIsGone() {
        let motion = ReedMotion(size: .capsule)
        XCTAssertFalse(motion.isMoving)
        run(motion, 0.1)
        XCTAssertNil(motion.field, "nothing is planted for nobody")

        motion.turn(to: .listening)
        XCTAssertTrue(motion.isMoving)
        run(motion, 1)
        XCTAssertEqual(motion.field?.grown, 1)

        motion.turn(to: .resting)
        XCTAssertTrue(motion.isMoving, "the reeds still have to go")
        run(motion, 1)
        XCTAssertFalse(motion.isMoving)
    }

    func testANewRecordingStartsFromBareGround() throws {
        let motion = ReedMotion(size: .capsule)
        motion.turn(to: .listening)
        run(motion, 1)
        motion.turn(to: .resting)
        run(motion, 0.1)

        motion.turn(to: .listening)
        run(motion, 1.0 / 60)

        XCTAssertLessThan(try XCTUnwrap(motion.field).grown, 0.1)
    }

    func testTheVoiceBendsTheReedsAndTheyLieDownWhenItEnds() throws {
        let motion = ReedMotion(size: .capsule)
        motion.turn(to: .listening)
        run(motion, 2)
        XCTAssertLessThan(try furthest(motion), 0.1, "nobody speaks: the reeds only breathe")

        motion.level = 0.8
        run(motion, 1)
        XCTAssertGreaterThan(try furthest(motion), 0.4)

        motion.turn(to: .writing)
        XCTAssertEqual(motion.level, 0, "the microphone is closed")
        run(motion, 1)
        XCTAssertEqual(motion.field?.lying, 1)
    }

    func testOnlyWhatSomebodyWouldSeeIsDrawn() {
        let motion = ReedMotion(size: .capsule)
        XCTAssertEqual(motion.pace(), .none)
        motion.turn(to: .listening)
        XCTAssertEqual(motion.pace(), .full, "it grows")
        run(motion, 4)
        XCTAssertEqual(motion.pace(), .slow, "it breathes")
        motion.level = 0.6
        run(motion, 0.1)
        XCTAssertEqual(motion.pace(), .full, "a voice")
        motion.turn(to: .paused)
        run(motion, 4)
        XCTAssertEqual(motion.pace(), .none, "a page that does not record comes to rest")
        motion.turn(to: .writing)
        XCTAssertEqual(motion.pace(), .full, "the reeds lie down")
        run(motion, 1)
        XCTAssertEqual(motion.pace(), .none, "lines of writing lie still")
        motion.turn(to: .resting)
        XCTAssertEqual(motion.pace(), .full, "and fade")
        run(motion, 1)
        XCTAssertEqual(motion.pace(), .none)
    }

    func testWithReduceMotionOnlyASunAsksForMorePictures() {
        for (size, expected) in [(ReedField.Size.stage, ReedMotion.Pace.slow), (.capsule, .none)] {
            let motion = ReedMotion(size: size)
            motion.turn(to: .listening)
            XCTAssertNotEqual(motion.pace(still: true), .none, "the first picture")
            run(motion, 0.1, still: true)
            XCTAssertEqual(motion.pace(still: true), expected)
        }
    }

    func testAnotherSizeKeepsTheMoment() throws {
        let motion = ReedMotion(size: .capsule)
        motion.turn(to: .listening)
        run(motion, 1)
        run(motion, 1.0 / 60, width: 90)

        let field = try XCTUnwrap(motion.field)
        XCTAssertEqual(field.width, 90)
        XCTAssertEqual(field.grown, 1, "not a new spring")
    }

    func testWithReduceMotionTheReedsStandAndTheSunHears() throws {
        let motion = ReedMotion(size: .stage)
        motion.turn(to: .listening)
        motion.level = 0.7
        run(motion, 0.1, still: true)

        let field = try XCTUnwrap(motion.field)
        XCTAssertEqual(field.grown, 1, "there at once")
        XCTAssertEqual(try furthest(motion), 0)
        XCTAssertEqual(field.level, 0.7)
    }

    /// The page was away, on another tab or behind a locked screen.
    func testAnAbsenceIsNotCaughtUpWith() throws {
        let motion = ReedMotion(size: .capsule)
        motion.turn(to: .listening)
        run(motion, 1)
        let before = try XCTUnwrap(motion.field).time
        clock += 3_600
        run(motion, 1.0 / 60)
        XCTAssertLessThan(try XCTUnwrap(motion.field).time - before, 0.11)
    }

    func testEveryPlatformHearsByTheSameScale() {
        XCTAssertEqual(ReedField.loudness(decibels: -50), 0)
        XCTAssertEqual(ReedField.loudness(decibels: -15), 1)
        XCTAssertEqual(ReedField.loudness(decibels: -.infinity), 0)
        XCTAssertEqual(ReedField.loudness(decibels: .nan), 0)
        XCTAssertEqual(ReedField.loudness(peak: 0), 0)
        XCTAssertEqual(ReedField.loudness(peak: -1), 0)
        XCTAssertEqual(ReedField.loudness(peak: 1), 1)
        XCTAssertEqual(ReedField.loudness(peak: 0.1), 18.6 / 35, accuracy: 1e-6)
    }

    private func furthest(_ motion: ReedMotion) throws -> Double {
        try XCTUnwrap(try XCTUnwrap(motion.field).reeds.map { abs($0.lean) }.max())
    }

    func testAFieldThatHearsNothingHasNoSunAndALightBreeze() throws {
        let motion = ReedMotion(size: .stage, hears: false)
        XCTAssertFalse(motion.hasSun)
        XCTAssertEqual(motion.sky, 0)
        motion.turn(to: .listening)
        motion.level = 1
        run(motion, 1.2, width: 390)
        XCTAssertLessThan(try XCTUnwrap(motion.field).level, 0.06, "it does not listen, whatever it is told")
        var strongest = 0.0
        for _ in 0..<8 {
            run(motion, 1, width: 390)
            strongest = max(strongest, try XCTUnwrap(motion.field).level)
        }
        XCTAssertGreaterThan(strongest, 0.15)
        XCTAssertLessThan(strongest, 0.35)
        XCTAssertEqual(motion.pace(still: true), .none, "Reduce Motion: they stand")
    }

    func testAHandMovesReedsThatStand() {
        let motion = ReedMotion(size: .stage, hears: false)
        motion.turn(to: .listening)
        run(motion, 1.5, width: 390)
        XCTAssertEqual(motion.pace(), .slow)
        motion.brush(at: 200, speed: 900)
        XCTAssertEqual(motion.pace(), .full)
    }

    func testASlowProcessorIsAskedForFewerPictures() {
        XCTAssertEqual(ReedMotion.affordable(60, at: 0), 60)
        XCTAssertEqual(ReedMotion.affordable(60, at: 0.005), 60)
        XCTAssertEqual(ReedMotion.affordable(60, at: 0.008), 40)
        XCTAssertEqual(ReedMotion.affordable(60, at: 0.011), 30)
        XCTAssertEqual(ReedMotion.affordable(60, at: 0.016), 20)
        XCTAssertEqual(ReedMotion.affordable(60, at: 0.2), 15, "it still moves")
        XCTAssertEqual(ReedMotion.affordable(20, at: 0.001), 20, "a calm field needs no more")
        XCTAssertEqual(ReedMotion.affordable(20, at: 0.2), 15)
    }
}

import XCTest
@testable import DictationCore

/// The same cases are in `core/ramble-core/src/quieter.rs`.
final class QuieterSoundPolicyTests: XCTestCase {
    private func sound(
        _ route: MediaOutputRoute = .speakers, plays: Bool = true, call: Bool = false,
        at volume: Double = -10, softest: Double = -63.5
    ) -> PlayingSound {
        PlayingSound(route: route, isPlaying: plays, isInCall: call, volume: volume, softest: softest)
    }

    func testSoundFromTheLoudspeakersGoesDown() {
        XCTAssertEqual(QuieterSoundPolicy.volume(during: sound()), -25)
        XCTAssertEqual(QuieterSoundPolicy.volume(during: sound(at: 0)), -15)
    }

    func testOnlySoundThatReachesTheMicrophoneIsTouched() {
        for route in MediaOutputRoute.allCases where route != .speakers {
            XCTAssertNil(QuieterSoundPolicy.volume(during: sound(route)), route.rawValue)
        }
        XCTAssertNil(QuieterSoundPolicy.volume(during: sound(plays: false)))
    }

    func testACallIsNeverTurnedDown() {
        XCTAssertNil(QuieterSoundPolicy.volume(during: sound(call: true)))
    }

    /// A soft sound goes down less, a very soft one not at all, and none to nothing.
    func testItStaysAboveTheSoftest() {
        XCTAssertEqual(QuieterSoundPolicy.volume(during: sound(at: -40)), -55)
        XCTAssertEqual(QuieterSoundPolicy.volume(during: sound(at: -51.5)), -57.5)
        XCTAssertNil(QuieterSoundPolicy.volume(during: sound(at: -52)))
        XCTAssertNil(QuieterSoundPolicy.volume(during: sound(at: -63.5)))
        // A device with little room between loud and soft.
        XCTAssertEqual(QuieterSoundPolicy.volume(during: sound(at: 0, softest: -20)), -14)
    }

    func testItIsNeverTurnedUp() {
        for volume in stride(from: -63.5, through: 0, by: 0.5) {
            guard let quieter = QuieterSoundPolicy.volume(during: sound(at: volume)) else { continue }
            XCTAssertLessThan(quieter, volume)
            XCTAssertGreaterThan(quieter, -63.5)
        }
    }

    /// Dragged away and back while the device may still answer. Taken for the
    /// device's own, the last level would jump up at the end.
    func testADragIsTheHandWhereverItEnds() {
        let request = 9.0 / 16
        for (before, away) in [(1.0, 0.25), (0.9, 0.95)] {
            for first in [before, request, request + 0.002] {
                for end in [request, request + 0.002, request + 0.01] {
                    var held = TurnedDownVolume(device: "speakers", before: before, during: request)
                    held.deviceTook(first)
                    held.deviceSettled(at: away)
                    held.deviceSettled(at: request + 0.01)
                    held.deviceTook(end, immediately: false)
                    XCTAssertFalse(held.isUntouched(at: end), "\(before), \(first), \(end)")
                }
            }
        }
    }

    func testADeviceOnItsWayDownIsNotTakenForAHand() {
        for first in [0.8, 0.65] {
            var held = TurnedDownVolume(device: "speakers", before: 0.8, during: 0.65)
            held.deviceTook(first)
            held.deviceSettled(at: 0.8)
            held.deviceSettled(at: 0.72)
            held.deviceSettled(at: 0.652)
            XCTAssertTrue(held.isUntouched(at: 0.652), "\(first)")
        }
    }

    func testAVolumeThatThePersonMovedIsTheirs() {
        var held = TurnedDownVolume(device: "speakers", before: 0.75, during: 0.31)
        XCTAssertTrue(held.isUntouched(at: 0.31))
        XCTAssertFalse(held.isUntouched(at: 0.3125 + 1.0 / 64))
        XCTAssertFalse(held.isUntouched(at: 0))
        held.deviceTook(0.3125)
        XCTAssertTrue(held.isUntouched(at: 0.3125))
        XCTAssertEqual(held.before, 0.75)
    }
}

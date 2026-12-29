@testable import DictationCore
import XCTest

/// Sound in these tests: a microphone hears 1, aiming makes 2 of it, so that every sample tells where it came from.
final class AimedPiecesTests: XCTestCase {
    private let second = 16_000
    private let voice = AimSigns([0, 0, 1, 0, 0, 0])!
    private let nobody = AimSigns([0, 0, 0, 0, 1, -20])!

    private func heard(_ seconds: Int) -> [Float] { [Float](repeating: 1, count: seconds * second) }

    func testATakeThatFitsIsAimedAsAWhole() {
        var aimed = AimedPieces(), windows: [Range<Int>] = []
        let sound = aimed.sound(heard(20), from: 0, stays: true) { windows.append($0); return ([Float](repeating: 2, count: $0.count), self.voice) }
        XCTAssertEqual(windows, [0..<20 * second])
        XCTAssertEqual(sound, [Float](repeating: 2, count: 20 * second))
        XCTAssertEqual(aimed.pieces.map(\.range), [0..<20 * second])
        XCTAssertEqual(aimed.pieces.map(\.signs), [voice])
    }

    func testEveryPieceIsAimedWithEightSecondsBeforeIt() {
        var aimed = AimedPieces(), windows: [Range<Int>] = []
        for (from, to) in [(0, 18), (18, 40), (40, 43)] {
            let sound = aimed.sound(heard(to - from), from: from * second, stays: true) { windows.append($0); return ([Float](repeating: 2, count: $0.count), nil) }
            XCTAssertEqual(sound.count, (to - from) * second)
        }
        XCTAssertEqual(windows, [0..<18 * second, 10 * second..<40 * second, 32 * second..<43 * second])
        XCTAssertEqual(aimed.pieces.map(\.range), [0..<18 * second, 18 * second..<40 * second, 40 * second..<43 * second])
    }

    /// While the MacBook goes over to its three microphones, one alone hears the first word.
    func testWhatOneMicrophoneHeardFirstStaysAndIsNoGap() {
        var aimed = AimedPieces(from: second), windows: [Range<Int>] = []
        var whole: [Float] = []
        for (from, to) in [(0, 5), (5, 14), (14, 40)] {
            whole += aimed.sound(heard(to - from), from: from * second, stays: true) { windows.append($0); return ([Float](repeating: 2, count: $0.count), self.nobody) }
        }
        XCTAssertEqual(windows, [second..<5 * second, second..<14 * second, 6 * second..<36 * second, 28 * second..<40 * second])
        XCTAssertEqual(Array(whole[..<second]), heard(1))
        XCTAssertEqual(Array(whole[second...]), [Float](repeating: 2, count: 39 * second))
        XCTAssertEqual(aimed.pieces.first?.range, second..<5 * second)
        XCTAssertEqual(aimed.signs.map(\.range), [0..<5 * second, 5 * second..<14 * second, 14 * second..<36 * second, 36 * second..<40 * second])
        XCTAssertTrue(AimSigns.isNobody(aimed.signs, of: 40 * second, firstWords: 0), "nobody has spoken in it")
    }

    /// Nothing can be aimed before the three have begun.
    func testATakeThatEndsBeforeTheThreeIsLeftAlone() {
        var aimed = AimedPieces(from: 2 * second)
        XCTAssertEqual(aimed.sound(heard(1), from: 0, stays: true) { _ in XCTFail(); return nil }, heard(1))
        XCTAssertTrue(aimed.signs.isEmpty)
    }

    /// A pause is read before anybody knows whether the take ends there.
    func testAPauseLeavesNothingBehind() {
        var aimed = AimedPieces()
        XCTAssertEqual(aimed.sound(heard(5), from: 0, stays: false) { ([Float](repeating: 2, count: $0.count), nil) }.first, 2)
        XCTAssertEqual(aimed.end, 0)
        XCTAssertTrue(aimed.pieces.isEmpty)
    }

    /// The second recognizer's stretch ended at 20 s, the first one's piece ends at 31 s and holds both.
    func testWhatWasAimedOnceStaysAsItWasRead() {
        var aimed = AimedPieces(), level: Float = 2
        _ = aimed.sound(heard(20), from: 0, stays: true) { ([Float](repeating: level, count: $0.count), nil) }
        level = 4
        let whole = aimed.sound(heard(31), from: 0, stays: true) { window in
            XCTAssertEqual(window, 12 * self.second..<31 * self.second)
            // Another sound of the same loudness: every second sample turned round.
            return (window.map { $0.isMultiple(of: 2) ? level : -level }, nil)
        }
        XCTAssertEqual(Array(whole[..<(20 * second)]), [Float](repeating: 2, count: 20 * second))
        XCTAssertEqual(whole[20 * second], 2, accuracy: 1e-3)
        XCTAssertEqual(whole[20 * second + 1], -2, accuracy: 1e-3)
        XCTAssertEqual(aimed.pieces.map(\.range), [0..<20 * second, 20 * second..<31 * second])
    }

    /// The network makes every window as loud as the first microphone was in it. A stretch in which only
    /// others talk would be raised by that, and every seam would be a step.
    func testEveryPieceIsAsLoudAsTheTakeWasBefore() {
        var aimed = AimedPieces()
        _ = aimed.sound(heard(20), from: 0, stays: true) { ([Float](repeating: 0.2, count: $0.count), nil) }
        // The window begins at 12 s: eight seconds the take has already, three times as loud now, and twenty softer ones.
        let next = aimed.sound(heard(20), from: 20 * second, stays: true) { window in
            (window.map { $0 < 20 * self.second ? 0.6 : 0.06 }, self.nobody)
        }
        XCTAssertEqual(next[0], 0.02, accuracy: 1e-4)
    }

    /// Before the person says a word there is nothing to go by: what is left of the others isn't their loudness.
    func testTheFirstPieceInWhichThePersonSpeaksSetsTheLoudness() {
        var aimed = AimedPieces()
        _ = aimed.sound(heard(20), from: 0, stays: true) { ([Float](repeating: 0.1, count: $0.count), self.nobody) }
        let first = aimed.sound(heard(20), from: 20 * second, stays: true) { ([Float](repeating: 0.3, count: $0.count), self.voice) }
        XCTAssertEqual(first[0], 0.3)
        // From then on it holds, also over a stretch in which only others talk.
        for start in [40, 60] {
            let next = aimed.sound(heard(20), from: start * second, stays: true) { ([Float](repeating: 0.6, count: $0.count), self.nobody) }
            XCTAssertEqual(next[0], 0.3, accuracy: 1e-3)
        }
    }

    func testSilenceBeforeAPieceChangesNoLoudness() {
        var aimed = AimedPieces()
        _ = aimed.sound(heard(20), from: 0, stays: true) { ([Float](repeating: 0, count: $0.count), nil) }
        let next = aimed.sound(heard(20), from: 20 * second, stays: true) { ([Float](repeating: 0.5, count: $0.count), nil) }
        XCTAssertEqual(next[0], 0.5)
    }

    /// Nobody may hear a step upwards of a hundred times because a few seconds before were nearly silent.
    func testALoudnessIsNeverCorrectedByMoreThanTwelveDecibels() {
        var aimed = AimedPieces()
        _ = aimed.sound(heard(20), from: 0, stays: true) { ([Float](repeating: 0.5, count: $0.count), nil) }
        let next = aimed.sound(heard(20), from: 20 * second, stays: true) { window in (window.map { $0 < 20 * self.second ? 0.001 : 0.1 }, nil) }
        XCTAssertEqual(next[0], 0.4, accuracy: 1e-3)
    }

    /// A covered microphone, a fault: that piece is the first microphone's, the rest of the take isn't lost for it.
    func testAPieceTheNetworkCannotAimStaysAsItWasHeard() {
        var aimed = AimedPieces()
        XCTAssertEqual(aimed.sound(heard(16), from: 0, stays: true) { _ in nil }, heard(16))
        XCTAssertEqual(aimed.sound(heard(16), from: 16 * second, stays: true) { _ in ([2], nil) }, heard(16), "not as long as asked for")
        XCTAssertEqual(aimed.sound(heard(4), from: 32 * second, stays: true) { ([Float](repeating: 2, count: $0.count), nil) }.first, 2)
        XCTAssertEqual(aimed.pieces.map(\.range), [32 * second..<36 * second])
        XCTAssertEqual(aimed.end, 36 * second)
    }

    /// Nobody cut for 70 seconds: windows of the longest length one after the other.
    func testAStretchLongerThanTheNetworkHearsIsAimedInParts() {
        var aimed = AimedPieces(), windows: [Range<Int>] = []
        let sound = aimed.sound(heard(70), from: 0, stays: true) { windows.append($0); return ([Float](repeating: 2, count: $0.count), nil) }
        XCTAssertEqual(windows, [0..<30 * second, 22 * second..<52 * second, 44 * second..<70 * second])
        XCTAssertEqual(sound, [Float](repeating: 2, count: 70 * second))
    }

    /// While nobody pauses, the take is aimed without anybody reading it yet.
    func testWhatWasAimedOnTheWayIsThereWhenItIsRead() {
        var aimed = AimedPieces(), windows: [Range<Int>] = []
        let aim: AimedPieces.Aim = { windows.append($0); return ([Float](repeating: 2, count: $0.count), nil) }
        aimed.aim(until: 10 * second, by: aim)
        aimed.aim(until: 21 * second, by: aim)
        aimed.aim(until: 20 * second, by: aim)
        XCTAssertEqual(aimed.sound(heard(3), from: 21 * second, stays: false, by: aim), [Float](repeating: 2, count: 3 * second))
        XCTAssertEqual(aimed.end, 21 * second)
        XCTAssertEqual(aimed.sound(heard(24), from: 0, stays: true, by: aim), [Float](repeating: 2, count: 24 * second))
        XCTAssertEqual(windows, [0..<10 * second, 2 * second..<21 * second, 13 * second..<24 * second, 13 * second..<24 * second])
    }

    func testOnlyWhatTheNextPieceHearsIsKeptOfTheRawSound() {
        var aimed = AimedPieces()
        XCTAssertEqual(aimed.needed(of: 25 * second), 0)
        aimed.aim(until: 25 * second) { _ in nil }
        XCTAssertEqual(aimed.needed(of: 30 * second), 0, "it may still be aimed as a whole")
        XCTAssertEqual(aimed.needed(of: 45 * second), 17 * second)
        aimed.aim(until: 45 * second) { _ in nil }
        XCTAssertEqual(aimed.needed(of: 90 * second), 37 * second, "what isn't aimed yet stays, however long it is")
    }

    /// A take of an hour is read from its file: its aimed sound isn't held beside that.
    func testOfATakeOverFiveMinutesOnlyTheEndIsHeld() {
        var aimed = AimedPieces()
        for goal in stride(from: 20, through: 300, by: 20) { aimed.aim(until: goal * second) { ([Float](repeating: 2, count: $0.count), nil) } }
        XCTAssertEqual(aimed.pieces.first?.range.lowerBound, 0)
        aimed.aim(until: 320 * second) { ([Float](repeating: 2, count: $0.count), nil) }
        XCTAssertEqual(aimed.pieces.map(\.range), [280 * second..<300 * second, 300 * second..<320 * second])
    }
}

import XCTest
@testable import DictationCore

final class RawChannelsTests: XCTestCase {
    /// Two microphones at three times the take's rate: the second is a thousand louder.
    private func buffer(_ frames: Range<Int>) -> [[Float]] {
        [frames.map(Float.init), frames.map { Float($0 + 1_000) }]
    }

    func testAPartOfTheTakeIsTheSameMomentsOfEveryMicrophone() {
        var raw = RawChannels(channels: 2, step: 3, limit: 100)
        XCTAssertTrue(raw.hear(buffer(0..<30)))
        XCTAssertTrue(raw.hear(buffer(30..<60)))
        XCTAssertEqual(raw.end, 20)
        XCTAssertEqual(raw.sound(in: 9..<11), buffer(27..<33))
        XCTAssertNil(raw.sound(in: 5..<5))
    }

    func testWhatWasForgottenIsGoneAndTheRestKeepsItsMoments() {
        var raw = RawChannels(channels: 2, step: 3, limit: 100)
        XCTAssertTrue(raw.hear(buffer(0..<60)))
        raw.forget(before: 8)
        XCTAssertEqual([raw.start, raw.end], [8, 20])
        XCTAssertEqual(raw.sound(in: 9..<11), buffer(27..<33))
        XCTAssertNil(raw.sound(in: 7..<11))
        raw.forget(before: 3)
        XCTAssertEqual(raw.start, 8, "nothing comes back")
        XCTAssertTrue(raw.hear(buffer(60..<90)))
        XCTAssertEqual(raw.sound(in: 19..<21), buffer(57..<63))
        raw.forget(before: 1_000)
        XCTAssertEqual([raw.start, raw.end], [30, 30], "no further than it was heard")
    }

    func testThereIsNoRoomBeyondTheLimitUntilSomethingIsForgotten() {
        var raw = RawChannels(channels: 2, step: 3, limit: 20)
        XCTAssertTrue(raw.hear(buffer(0..<60)))
        XCTAssertFalse(raw.hear(buffer(60..<63)))
        XCTAssertEqual(raw.end, 20)
        raw.forget(before: 5)
        XCTAssertTrue(raw.hear(buffer(60..<63)))
        XCTAssertEqual(raw.end, 21)
        XCTAssertFalse(raw.hear([[1, 2, 3]]), "a microphone is missing")
    }

    /// One microphone alone heard the first moments of the take.
    func testATakeOlderThanTheChannelsKeepsItsMoments() {
        var raw = RawChannels(channels: 2, step: 3, limit: 20)
        raw.begin(at: 5)
        XCTAssertTrue(raw.hear(buffer(0..<30)))
        raw.begin(at: 9)
        XCTAssertEqual(raw.start, 5)
        XCTAssertEqual(raw.end, 15)
        XCTAssertNil(raw.sound(in: 4..<6))
        XCTAssertEqual(raw.sound(in: 5..<6), [[0, 1, 2], [1_000, 1_001, 1_002]])
        raw.forget(before: 7)
        XCTAssertEqual(raw.sound(in: 7..<8), [[6, 7, 8], [1_006, 1_007, 1_008]])
    }

    /// The take ends with a few samples more than the microphones had.
    func testALittleSilenceStandsForWhatIsMissingAtTheEnd() {
        var raw = RawChannels(channels: 2, step: 3, limit: 10_000)
        XCTAssertTrue(raw.hear(buffer(0..<30)))
        XCTAssertEqual(raw.sound(in: 9..<11), [[27, 28, 29, 0, 0, 0], [1_027, 1_028, 1_029, 0, 0, 0]])
        XCTAssertNil(raw.sound(in: 10..<11), "nothing of it was heard")
        XCTAssertNil(raw.sound(in: 0..<(11 + RawChannels.mostMissing)))
    }
}

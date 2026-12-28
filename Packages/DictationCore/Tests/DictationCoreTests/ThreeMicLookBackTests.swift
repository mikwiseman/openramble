import DictationCore
import XCTest

final class ThreeMicLookBackTests: XCTestCase {
    func testAShortTakeIsHeardAgainAsAWholeAndALongOneAtItsStart() {
        XCTAssertEqual(ThreeMicLookBack.count(of: 0), 0)
        XCTAssertEqual(ThreeMicLookBack.count(of: 16_000), 16_000)
        XCTAssertEqual(ThreeMicLookBack.count(of: 160_799), 160_799)
        XCTAssertEqual(ThreeMicLookBack.count(of: 160_801), 160_800)
        XCTAssertEqual(ThreeMicLookBack.count(of: 9_000_000), 160_800)
    }

    func testAShortTakeIsReplacedAndNothingElse() throws {
        let heard = [Float](repeating: 0.6, count: 20_000)
        let joined = try XCTUnwrap(ThreeMicLookBack.joined(heard, again: [Float](repeating: 0.3, count: 20_000), from: 0))
        XCTAssertEqual(joined, [Float](repeating: 0.3, count: 20_000))
    }

    func testTheStartOfALongTakeGoesOverIntoTheRest() throws {
        let heard = [Float](repeating: 0.6, count: 200_000)
        let joined = try XCTUnwrap(ThreeMicLookBack.joined(heard, again: [Float](repeating: 0.3, count: 160_800), from: 0))
        XCTAssertEqual(joined.count, heard.count)
        XCTAssertTrue(joined[..<160_000].allSatisfy { $0 == 0.3 })
        XCTAssertTrue(joined[160_800...].allSatisfy { $0 == 0.6 })
        for index in 1..<joined.count { XCTAssertLessThan(abs(joined[index] - joined[index - 1]), 0.001) }
    }

    func testWhatOneMicrophoneHeardBeforeTheJoinerStaysAndMeetsItWithoutAClick() throws {
        let heard = [Float](repeating: 0.2, count: 3_000) + [Float](repeating: 0.6, count: 20_000)
        let joined = try XCTUnwrap(ThreeMicLookBack.joined(heard, again: [Float](repeating: 0.4, count: 20_000), from: 3_000))
        XCTAssertEqual(Array(joined[..<3_000]), Array(heard[..<3_000]))
        XCTAssertLessThan(abs(joined[3_000] - joined[2_999]), 0.05)
        XCTAssertEqual(joined[22_999], 0.4, accuracy: 1e-4)
    }

    func testASoundThatDoesNotLineUpChangesNothing() {
        let heard = [Float](repeating: 0.6, count: 20_000)
        XCTAssertNil(ThreeMicLookBack.joined(heard, again: [Float](repeating: 0.3, count: 19_999), from: 0))
        XCTAssertNil(ThreeMicLookBack.joined(heard, again: [Float](repeating: 0.3, count: 20_000), from: 1))
        XCTAssertNil(ThreeMicLookBack.joined(heard, again: [], from: 20_000))
        XCTAssertNil(ThreeMicLookBack.joined([Float](repeating: 0.6, count: 200_000), again: [Float](repeating: 0.3, count: 200_000), from: 0))
        var broken = [Float](repeating: 0.3, count: 20_000)
        broken[77] = .nan
        XCTAssertNil(ThreeMicLookBack.joined(heard, again: broken, from: 0))
    }

    // MARK: - The stream asks the joiner

    /// Its joined sound is what comes in; looked back it is half as loud.
    private final class Session: ThreeMicLiveSession, @unchecked Sendable {
        let sampleRate = 16_000, channels = 3, latencySamples16k = 0
        var asked: [Int] = [], all: [Float] = [], isBroken = false

        func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]? {
            processPlanar([(0..<frames).map { samples[$0 * channels] }])
        }
        func processPlanar(_ planar: [[Float]]) -> [Float]? {
            all += planar[0]
            return planar[0]
        }
        func flush() -> [Float]? { [] }
        func joinedAgain(first samples: Int) -> [Float]? {
            asked.append(samples)
            return isBroken ? nil : all[..<samples].map { $0 / 2 }
        }
        func pushMark(startSample16k _: Int64, endSample16k _: Int64, ownerProbability _: Float) -> Bool { true }
        func pushFDDT(firstStep _: Int, fddt _: [Float]) -> Bool { true }
        func stats() -> ThreeMicLiveStats { ThreeMicLiveStats() }
    }

    /// A room of `room`, raised, on every microphone: a tone of 1 kHz.
    private func tenth(_ room: Float) -> [Float] {
        (0..<1_600).map { room / ThreeMicSettings.rawGain * sin(Float($0) * .pi / 8) }
    }

    private func speak(_ stream: inout ThreeMicLiveStream, seconds: Int, room: Float = 0.02) {
        for _ in 0..<(seconds * 10) { _ = stream.processPlanar([[Float]](repeating: tenth(room), count: 3), sampleRate: 16_000) }
    }

    /// What `Session` gives when the first `samples` are joined again.
    private func half(_ samples: Int, room: Float = 0.02) -> [Float] {
        let one = tenth(room).map { ThreeMicSettings.raised($0 / 2) }
        return (0..<samples).map { one[$0 % 1_600] }
    }

    func testAPauseAndTheEndAreHeardAgainAsLoudAsTheRest() throws {
        let session = Session()
        var stream = ThreeMicLiveStream(session: session)
        speak(&stream, seconds: 5)
        stream.settleRoom()
        XCTAssertEqual(stream.lookBack(of: 40_000), half(40_000))
        XCTAssertEqual(stream.lookBack(of: 80_000)?.count, 80_000)
        XCTAssertEqual(session.asked, [40_000, 80_000])
        XCTAssertNil(stream.lookBack(of: 80_001), "not heard yet")
        XCTAssertNil(stream.lookBack(of: 0))
        XCTAssertEqual(stream.inputSamples16k, 80_000)
        XCTAssertNil(stream.lookedBackAtEnd)
        _ = stream.flushForTakeEnd()
        XCTAssertEqual(session.asked, [40_000, 80_000, 80_000])
        XCTAssertEqual(stream.lookedBackAtEnd?.count, 80_000)
        XCTAssertNil(stream.lookBack(of: 80_000), "the joiner is gone")
    }

    func testOfAMinuteOnlyTheStartIsJoinedAgain() throws {
        let session = Session()
        var stream = ThreeMicLiveStream(session: session)
        speak(&stream, seconds: 60)
        XCTAssertTrue(session.asked.isEmpty, "nobody asked")
        stream.settleRoom()
        XCTAssertEqual(stream.lookBack(of: 960_000), half(160_800))
        _ = stream.flushForTakeEnd()
        XCTAssertEqual(stream.lookedBackAtEnd?.count, 160_800)
        XCTAssertEqual(session.asked, [160_800, 160_800])
        stream.close()
        XCTAssertNil(stream.lookedBackAtEnd)
        XCTAssertNil(stream.lookBack(of: 960_000))
    }

    /// In a quiet room there is nothing to take away: the first microphone is read. A room
    /// that gets loud is joined from the next pause on, and never goes back.
    func testTheJoinComesInWithTheNoise() throws {
        let session = Session()
        var stream = ThreeMicLiveStream(session: session)
        speak(&stream, seconds: 2, room: 0.005)
        stream.settleRoom()
        let one = tenth(0.005).map(ThreeMicSettings.raised)
        XCTAssertEqual(stream.lookBack(of: 32_000), (0..<20).flatMap { _ in one })
        XCTAssertFalse(stream.joinsAgain)
        XCTAssertTrue(session.asked.isEmpty)
        speak(&stream, seconds: 1, room: 0.02)
        XCTAssertEqual(stream.lookBack(of: 32_000)?.count, 32_000)
        XCTAssertTrue(session.asked.isEmpty, "nobody has asked about the room yet")
        var loud = ThreeMicLiveStream(session: Session())
        speak(&loud, seconds: 2)
        loud.settleRoom()
        speak(&loud, seconds: 7, room: 0.001)
        _ = loud.flushForTakeEnd()
        XCTAssertTrue(loud.joinsAgain)
        XCTAssertEqual(loud.lookedBackAtEnd?.prefix(32_000), half(32_000)[...])
    }

    func testAJoinerThatCannotLookBackLeavesTheTakeAsItWas() {
        let session = Session()
        session.isBroken = true
        var stream = ThreeMicLiveStream(session: session)
        speak(&stream, seconds: 12)
        stream.settleRoom()
        XCTAssertNil(stream.lookBack(of: 30_000))
        XCTAssertNil(stream.lookBack(of: 190_000))
        XCTAssertTrue(stream.isUsingJoiner)
    }

    func testAfterAnotherDeviceNothingIsHeardAgain() {
        var stream = ThreeMicLiveStream(session: Session())
        speak(&stream, seconds: 5)
        _ = stream.flushForDeviceFallback()
        XCTAssertNil(stream.lookBack(of: 80_000))
        _ = stream.flushForTakeEnd()
        XCTAssertNil(stream.lookedBackAtEnd)
    }
}

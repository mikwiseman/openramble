import DictationCore
import XCTest

final class ThreeMicGivingWayTests: XCTestCase {
    private func tone(_ level: Float, _ count: Int, turn: Float = 0.3) -> [Float] {
        (0..<count).map { level * sin(Float($0) * turn) }
    }

    /// Decibels of `sound` over `other` in every 20 ms.
    private func louder(_ sound: [Float], than other: [Float]) -> [Float] {
        stride(from: 0, to: sound.count - 319, by: 320).map { start in
            let power = { (samples: [Float]) in samples[start..<(start + 320)].reduce(1e-12) { $0 + $1 * $1 } }
            return 10 * log10(power(sound) / power(other))
        }
    }

    func testASoundUnderTheCeilingStaysSampleForSample() {
        var way = ThreeMicGivingWay()
        let first = tone(0.1, 16_000), joined = tone(0.13, 16_000, turn: 0.31)
        XCTAssertEqual(way.next(joined, beside: first), joined)
        XCTAssertEqual(way.next([Float](repeating: 0, count: 500), beside: [Float](repeating: 0, count: 500)), [Float](repeating: 0, count: 500))
    }

    func testAKnockOnAnotherMicrophoneIsNotHeard() {
        let first = tone(0.01, 16_000), knock = tone(0.3, 3_200, turn: 0.05)
        var joined = tone(0.01, 16_000)
        joined.replaceSubrange(6_400..<9_600, with: knock)
        // As a whole, in blocks of 16 ms, and in blocks that fit nothing.
        for block in [16_000, 256, 171] {
            var way = ThreeMicGivingWay(), out: [Float] = []
            for start in stride(from: 0, to: 16_000, by: block) {
                let range = start..<min(16_000, start + block)
                out += way.next(Array(joined[range]), beside: Array(first[range]))
            }
            XCTAssertEqual(out.count, 16_000)
            XCTAssertLessThan(louder(out, than: first).max() ?? 99, 3.5, "blocks of \(block)")
            XCTAssertEqual(Array(out[7_000..<9_600]), Array(first[7_000..<9_600]))
            XCTAssertEqual(Array(out[..<6_000]), Array(joined[..<6_000]))
            XCTAssertEqual(Array(out[10_400...]), Array(joined[10_400...]))
        }
    }

    func testAWhisperCrossesOverIn10MillisecondsAndBack() {
        var way = ThreeMicGivingWay()
        let first = [Float](repeating: 0.2, count: 1_600), joined = [Float](repeating: 0.1, count: 1_600)
        let out = way.next(joined, beside: first, always: true)
        XCTAssertEqual(Array(out[160...]), Array(first[160...]))
        for index in 1..<160 { XCTAssertEqual(out[index] - out[index - 1], 0.1 / 160, accuracy: 1e-5) }
        XCTAssertEqual(way.next(joined, beside: first)[160...], joined[160...])
    }

    // MARK: - The stream

    /// Gives back the third microphone, 100 samples late, and calls it the first one too.
    private final class Session: ThreeMicLiveSession, @unchecked Sendable {
        let sampleRate = 16_000, channels = 3, latencySamples16k = 100
        var all: [Float] = [], given = 0

        func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]? {
            processPlanar((0..<channels).map { channel in (0..<frames).map { samples[$0 * channels + channel] } })
        }
        func processPlanar(_ planar: [[Float]]) -> [Float]? {
            all += planar[2]
            let out = Array(all[given..<max(given, all.count - latencySamples16k)])
            given += out.count
            return out
        }
        func flush() -> [Float]? { Array(all[given...]) }
        func joinedAgain(first samples: Int) -> [Float]? { Array(all[..<samples]) }
        func pushMark(startSample16k _: Int64, endSample16k _: Int64, ownerProbability _: Float) -> Bool { true }
        func pushFDDT(firstStep _: Int, fddt _: [Float]) -> Bool { true }
        func stats() -> ThreeMicLiveStats { ThreeMicLiveStats(refChannel: 2) }
    }

    private func samples(_ result: ThreeMicLiveStream.ProcessResult) -> [Float] {
        if case let .samples(samples) = result { samples } else { [] }
    }

    func testTheStreamAndTheLookBackLeaveAKnockOut() throws {
        var stream = ThreeMicLiveStream(session: Session())
        let first = tone(0.001, 32_000), second = tone(0.0007, 32_000)
        var third = tone(0.001, 32_000)
        third.replaceSubrange(9_600..<14_400, with: tone(0.7, 4_800, turn: 0.05))
        var out: [Float] = []
        for start in stride(from: 0, to: 32_000, by: 800) {
            out += samples(stream.processPlanar([first, second, third].map { Array($0[start..<(start + 800)]) }, sampleRate: 16_000))
        }
        stream.settleRoom()
        let paused = try XCTUnwrap(stream.lookBack(of: 30_000))
        out += stream.flushForTakeEnd()
        let ended = try XCTUnwrap(stream.lookedBackAtEnd), one = first.map(ThreeMicSettings.raised)
        XCTAssertEqual([out.count, paused.count, ended.count], [32_000, 30_000, 32_000])
        for sound in [out, paused, ended] {
            XCTAssertLessThan(louder(sound, than: Array(one[..<sound.count])).max() ?? 99, 3.5)
            XCTAssertEqual(Array(sound[10_000..<14_400]), Array(one[10_000..<14_400]))
        }
    }

    func testLateWhisperCannotRelabelTheFinishedSound() throws {
        for ended in [true, false] {
            var stream = ThreeMicLiveStream(session: Session())
            let sound = tone(0.02, 19_200)
            _ = stream.processPlanar([sound, sound, sound], sampleRate: 16_000)
            let request = try XCTUnwrap(stream.nextMarkRequest())
            stream.settleRoom()
            _ = ended ? stream.flushForTakeEnd() : stream.flushForDeviceFallback()
            XCTAssertTrue(stream.isSoundJoined)
            XCTAssertTrue(stream.joinsAgain)
            // The reply may have passed its cancellation check before waiting for the lock.
            XCTAssertFalse(stream.completeMarkRequest(
                for: stream.takeID, baseStep: request.baseStep, marks: ThreeMicMarks(rows: [], isWhispered: true)
            ))
            XCTAssertTrue(stream.isSoundJoined)
            XCTAssertTrue(stream.joinsAgain)
        }
    }

    func testRoomDecisionStopsAtTheLookBackBoundaryEvenInsideABlock() {
        let loud = tone(0.02, ThreeMicLookBack.most)
        let quiet = [Float](repeating: 0, count: 32_000)
        for blocks in [[loud, quiet], [loud + quiet]] {
            var stream = ThreeMicLiveStream(session: Session())
            for block in blocks { _ = stream.processPlanar([block, block, block], sampleRate: 16_000) }
            _ = stream.flushForTakeEnd()
            XCTAssertTrue(stream.joinsAgain)
            XCTAssertEqual(stream.lookedBackAtEnd?.count, ThreeMicLookBack.most)
        }
    }

    func testAWhisperedTakeIsReadFromOneMicrophone() throws {
        var stream = ThreeMicLiveStream(session: Session())
        let first = tone(0.02, 1_600), third = tone(0.01, 1_600), one = first.map(ThreeMicSettings.raised), joined = third.map(ThreeMicSettings.raised)
        func speak(_ blocks: Int) -> [Float] {
            (0..<blocks).flatMap { _ in samples(stream.processPlanar([first, first, third], sampleRate: 16_000)) }
        }
        XCTAssertEqual(speak(12).count, 19_100)
        stream.settleRoom()
        let request = try XCTUnwrap(stream.nextMarkRequest())
        stream.completeMarkRequest(baseStep: request.baseStep, marks: ThreeMicMarks(rows: [], isWhispered: true))
        let before = (0..<12).flatMap { _ in one }
        XCTAssertEqual(stream.lookBack(of: 19_200), before, "a pause is read from one microphone")
        XCTAssertEqual(Array(speak(10)[260...]), Array((0..<10).flatMap { _ in one }[160..<15_900]))
        // No answer changes nothing, another answer does.
        stream.completeMarkRequest(baseStep: 0, marks: nil)
        XCTAssertEqual(stream.lookBack(of: 19_200), before)
        stream.completeMarkRequest(baseStep: 0, marks: ThreeMicMarks(rows: []))
        XCTAssertEqual(stream.lookBack(of: 19_200), (0..<12).flatMap { _ in joined })
        stream.completeMarkRequest(baseStep: 0, marks: ThreeMicMarks(rows: [], isWhispered: true))
        _ = speak(100)
        _ = stream.flushForTakeEnd()
        XCTAssertEqual(stream.lookedBackAtEnd, Array((0..<110).flatMap { _ in one }[..<ThreeMicLookBack.most]))
    }

    /// Long takes use sliding marks. A new window has forgotten an earlier
    /// whispered word. Its ordinary result must not rewrite that old word.
    func testALaterWindowCannotUndoAWhisperItNeverHeard() throws {
        try checkRolledWhisper(atStart: true)
    }

    /// The converse. A whisper beyond the end of the retained sound should
    /// affect the live tail alone, not erase an earlier loud-room join.
    func testALateWhisperCannotChangeAnUnrelatedStart() throws {
        try checkRolledWhisper(atStart: false)
    }

    func testAWhisperAtHandoffCannotUnjoinTheFirstSecond() throws {
        var stream = ThreeMicLiveStream(session: Session())
        let first = tone(0.02, 1_600), joined = tone(0.01, 1_600)
        for _ in 0..<12 { _ = stream.processPlanar([first, first, joined], sampleRate: 16_000) }
        let request = try XCTUnwrap(stream.nextMarkRequest())
        _ = stream.completeMarkRequest(baseStep: request.baseStep, marks: .init(rows: [], isWhispered: true))
        stream.settleRoom()
        XCTAssertFalse(stream.joinsAgain, "a complete reread would be one microphone")
        XCTAssertTrue(stream.isSoundJoined, "the recorder asks this before flushing a handoff")
        _ = stream.flushForDeviceFallback()
        XCTAssertNil(stream.lookedBackAtEnd)
        XCTAssertTrue(stream.isSoundJoined)
    }

    func testAStreamCanEndWhileAllJoinedSoundIsStillInTheTail() {
        var stream = ThreeMicLiveStream(session: Session())
        XCTAssertFalse(stream.isSoundJoined)
        let first = tone(0.02, 80), third = tone(0.01, 80)
        XCTAssertTrue(samples(stream.processPlanar([first, first, third], sampleRate: 16_000)).isEmpty)
        XCTAssertTrue(stream.isSoundJoined, "the joiner still has all the samples")
        XCTAssertEqual(stream.flushForDeviceFallback(), third.map(ThreeMicSettings.raised))
    }

    private func checkRolledWhisper(atStart: Bool) throws {
        var stream = ThreeMicLiveStream(session: Session())
        let first = tone(0.02, 1_600), other = tone(0.01, 1_600)
        var start = false, slid = false, beyond = false
        var tail: [Float] = []
        for _ in 0..<180 {
            tail = samples(stream.processPlanar([first, first, other], sampleRate: 16_000))
            guard let request = stream.nextMarkRequest() else { continue }
            start = start || request.baseStep == 0
            slid = slid || request.baseStep > 0
            let past = request.baseStep * ThreeMicLiveStream.MarkWindow.stepSamples >= ThreeMicLookBack.most
            beyond = beyond || past
            let whispered = atStart ? request.baseStep == 0 : past
            let rows = Array(repeating: Float(0.1), count: 4 * (request.samples.count / 1_280))
            _ = stream.completeMarkRequest(
                for: stream.takeID, baseStep: request.baseStep, marks: .init(rows: rows, isWhispered: whispered)
            )
        }
        XCTAssertTrue(start && slid && beyond)
        stream.settleRoom()
        let live = (atStart ? other : first).map(ThreeMicSettings.raised)
        XCTAssertTrue(tail.dropFirst(100).elementsEqual(live.prefix(1_500)), "the live tail follows the latest mark")
        XCTAssertEqual(stream.joinsAgain, !atStart)
        let stopped = try XCTUnwrap(stream.lookBack(of: stream.emittedSamples16k))
        let expected = (atStart ? first : other).map(ThreeMicSettings.raised)
        XCTAssertTrue(stopped.prefix(expected.count).elementsEqual(expected))
        _ = stream.flushForTakeEnd()
        let end = try XCTUnwrap(stream.lookedBackAtEnd)
        XCTAssertTrue(end.prefix(expected.count).elementsEqual(expected))
        XCTAssertEqual(end.count, ThreeMicLookBack.most)
    }
}

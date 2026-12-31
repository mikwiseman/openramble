import XCTest
@testable import DictationCore

/// `SpeechSegmenter` with a ceiling, producing absolute positions.
final class MeetingSegmentPolicyTests: XCTestCase {
    private let frame = 1_600 // 100 ms
    private var speech: Float { 0.5 }
    private var quiet: Float { 0.0 }

    private func frames(_ seconds: Double) -> Int { Int(seconds * 16_000) }

    /// Feed `seconds` of one level, collecting every segment produced.
    @discardableResult
    private func feed(_ policy: inout MeetingSegmentPolicy, _ level: Float, seconds: Double) -> [MeetingSegmentRef] {
        var out: [MeetingSegmentRef] = []
        var remaining = frames(seconds)
        while remaining > 0 {
            let count = min(frame, remaining)
            if let segment = policy.observe(peak: level, count: count) { out.append(segment) }
            remaining -= count
        }
        return out
    }

    func testContinuousSpeechIsCutAtTheQuietestRecentFrameOnceItPassesTheCap() {
        var policy = MeetingSegmentPolicy(channel: .microphone)
        // 19.5 s loud, one softer frame, then loud again past the cap.
        feed(&policy, speech, seconds: 19.5)
        XCTAssertNil(policy.observe(peak: 0.1, count: frame))
        let cuts = feed(&policy, speech, seconds: 1)
        XCTAssertEqual(cuts.count, 1)
        XCTAssertEqual(cuts[0].startFrame, 0)
        XCTAssertEqual(cuts[0].frameCount, frames(19.5) + frame, "at the end of the quiet frame, not at the cap")
        // 19.5 s + the quiet frame + 1 s were fed; the cut took 19.6 s of it.
        XCTAssertEqual(policy.pendingFrames, frames(20.6) - cuts[0].frameCount, "the remainder is accounted for exactly")
    }

    func testFlushReturnsTheTailOnlyIfSomeoneSpokeInIt() {
        var policy = MeetingSegmentPolicy(channel: .microphone)
        feed(&policy, quiet, seconds: 3)
        XCTAssertNil(policy.flush(), "three seconds of room tone is not a segment")
        feed(&policy, speech, seconds: 3)
        let tail = policy.flush()
        XCTAssertEqual(tail?.startFrame, frames(3))
        XCTAssertEqual(tail?.frameCount, frames(3))
        XCTAssertNil(policy.flush(), "flushed once")
        XCTAssertEqual(policy.pendingFrames, 0)
    }

    func testTheRemainderOfAPauseCutIsNotFlushedAsSpeech() {
        var policy = MeetingSegmentPolicy(channel: .microphone)
        feed(&policy, speech, seconds: 12)
        XCTAssertEqual(feed(&policy, quiet, seconds: 1).count, 1)
        XCTAssertNil(policy.flush(), "what is left after the cut is the second half of a pause")
    }

    func testASilentChannelProducesNoSegmentsAtAll() {
        // The property the cost model rests on: the other side's silence
        // costs no decode.
        var policy = MeetingSegmentPolicy(channel: .system)
        XCTAssertEqual(feed(&policy, quiet, seconds: 120), [])
        XCTAssertNil(policy.flush())
    }

    /// Whoever sits at the far end of the table is as quiet as a fan. A voice rises above
    /// the room and is read, also after somebody loud. The room itself is not.
    func testAQuietVoiceInTheRoomIsReadAndTheRoomIsNot() {
        func sound(_ peaks: [Float]) -> [Float] { peaks.flatMap { [Float](repeating: $0, count: frame) } }
        let room = [Float](repeating: 0.002, count: 100), loud = [Float](repeating: 0.3, count: 20)
        let quiet = (0..<30).map { $0 % 6 < 2 ? Float(0.002) : 0.01 }
        let meeting = sound(loud + room + quiet)
        let pieces = MeetingSegmentPolicy.pieces(of: meeting[...], channel: .microphone)
        XCTAssertEqual(pieces.count, 2, "somebody loud, then somebody quiet")
        XCTAssertEqual(pieces.last?.upperBound, meeting.count)
        let fan = sound((0..<300).map { 0.008 + 0.001 * Float($0 % 4) })
        XCTAssertEqual(MeetingSegmentPolicy.pieces(of: fan[...], channel: .microphone), [])
        // A microphone may deliver a hundredth of a second at a time, and over so
        // little hiss jumps as far as a voice does.
        var policy = MeetingSegmentPolicy(channel: .microphone, parameters: .capture(channel: .microphone))
        for block in 0..<3_000 {
            XCTAssertNil(policy.observe(peak: [0.003, 0.004, 0.011, 0.005, 0.003][block % 5], count: frame / 10))
        }
        XCTAssertNil(policy.flush())
    }
}

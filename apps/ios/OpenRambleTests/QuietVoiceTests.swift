import DictationCore
import XCTest
@testable import OpenRamble

final class QuietVoiceTests: XCTestCase {
    private static let frame = 1_600  // a tenth of a second

    private func steps(of peaks: [Float]) -> [LiveTake.Step] {
        var rule = LiveTake()
        return peaks.compactMap { rule.hear(peak: $0, count: Self.frame) }
    }

    /// Words of 0.4 s with a dip after each, as speech has.
    private func said(_ loudness: Float, seconds: Double, room: Float) -> [Float] {
        (0..<Int(seconds * 10)).map { $0 % 5 == 4 ? max(room, loudness / 6) : loudness }
    }

    private func silence(_ seconds: Double, room: Float) -> [Float] {
        (0..<Int(seconds * 10)).map { room * ($0 % 2 == 0 ? 1 : 1.5) }
    }

    func testAWhisperIsWrittenWhileItIsSpokenWithoutASwitch() {
        let room: Float = 0.001
        let take = silence(1, room: room) + said(0.015, seconds: 3, room: room) + silence(1, room: room)
            + said(0.015, seconds: 3, room: room) + silence(1, room: room)
        XCTAssertEqual(steps(of: take).count, 2, "one look for each breath")
    }

    func testAnOrdinaryVoiceKeepsItsMeasuredLimit() {
        var voice = QuietVoice(ordinary: 0.02, faintest: 0.002)
        _ = voice.limit(hearing: 0.001, for: 0.1)
        XCTAssertEqual(voice.limit(hearing: 0.3, for: 0.1), 0.02)
        for _ in 0..<3_000 { XCTAssertEqual(voice.limit(hearing: 0.004, for: 0.1), 0.02) }
    }

    func testARoomIsNotAVoice() {
        for room: Float in [0, 0.0005, 0.002, 0.004, 0.01] {
            XCTAssertEqual(steps(of: silence(50, room: room)), [], "a room at \(room)")
        }
    }

    /// A phone that starts with digital silence, then the hiss of the room.
    func testTheHissAfterDigitalSilenceIsSoonARoomAgain() {
        XCTAssertEqual(steps(of: silence(2, room: 0) + silence(50, room: 0.003)), [])
    }

    @MainActor
    func testAWhisperKeepsTheTakeGoing() {
        func heard(_ decibels: [Float]) -> [Bool] {
            var voice = Dictation.quietVoice()
            return decibels.map { Dictation.hears($0, by: &voice) }
        }
        XCTAssertEqual(heard([-.infinity, -72, -54, -72]), [false, false, true, false], "a whisper")
        XCTAssertEqual(heard([-70, -30, -54]), [false, true, false], "a sound under an ordinary voice")
        XCTAssertEqual(heard([-55, -54, -55, -56]), [false, false, false, false], "a steady room")
    }
}

@testable import DictationCore
import XCTest

final class LastWhisperTests: XCTestCase {
    private func voice(_ side: Int) -> [Float] {
        (0..<VoiceLockGate.embeddingDimension).map { $0 == side ? 1 : 0 }
    }

    private func stats(_ seconds: Double) -> VoiceLockAudioStats {
        VoiceLockAudioStats(rmsDBFS: -40, voicingRatio: 0.1, spectralFlatness: 0.3, voicedSeconds: seconds)
    }

    /// The very first whisper beside louder colleagues follows what all whispers have in common.
    func testBeforeAnybodyWhisperedTheAverageLeads() {
        var last = LastWhisper()
        XCTAssertEqual(last.leader(isClear: false), AverageWhisper.voice)
        XCTAssertNil(last.leader(isClear: true), "the person is the loudest anyway")
        XCTAssertEqual(AverageWhisper.voice.count, VoiceLockGate.embeddingDimension)
        XCTAssertEqual(AverageWhisper.voice.map { $0 * $0 }.reduce(0, +), 1, accuracy: 1e-5)
        last.heard(voice(1), stats: stats(2))
        XCTAssertEqual(last.leader(isClear: false), AverageWhisper.voice, "two seconds are too few")
        last.heard(voice(1), stats: stats(6))
        for isClear in [true, false] { XCTAssertEqual(last.leader(isClear: isClear), voice(1)) }
    }

    func testTheLastLongWhisperLeads() {
        var last = LastWhisper()
        XCTAssertNil(last.voice)
        last.heard(voice(1), stats: stats(6))
        XCTAssertEqual(last.voice, voice(1))
        last.heard(voice(2), stats: stats(9))
        XCTAssertEqual(last.voice, voice(2), "somebody else sits here now")
    }

    func testShortWhispersLeadTogether() throws {
        var last = LastWhisper()
        last.heard(voice(1), stats: stats(3))
        XCTAssertNil(last.voice, "three seconds are too few")
        last.heard(voice(2), stats: stats(3))
        let both = try XCTUnwrap(last.voice)
        XCTAssertEqual(both[1], both[2], accuracy: 1e-6)
        XCTAssertGreaterThan(both[1], 0.7)
        // The next short one begins anew, and until it is long enough the old voice stays.
        last.heard(voice(3), stats: stats(2))
        XCTAssertEqual(last.voice, both)
    }

    /// Only where the person was the loudest one is the voice in the sound surely theirs.
    func testOnlyAClearWhisperTeaches() throws {
        for (signs, may) in [
            ([0.0, 1, 0, 0, 0, -0.2], true), ([1, 0, 0, 0, 0, -0.9], true), ([1, 0, 0, 0, 0, -1.1], false),
            ([1, 0, 0, 0, 0, -8], false), ([0, 0, 1, 0, 0, 0], false), ([0, 0, 0, 0, 1, 0], false)
        ] {
            XCTAssertEqual(LastWhisper.mayLearn(from: try XCTUnwrap(AimSigns(signs))), may, "\(signs)")
        }
    }

    func testABreathAndABrokenVoiceTeachNothing() {
        var last = LastWhisper()
        last.heard(voice(1), stats: stats(1))
        last.heard([], stats: stats(8))
        last.heard(voice(1), stats: stats(.nan))
        XCTAssertEqual(last, LastWhisper())
    }
}

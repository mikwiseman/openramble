@testable import DictationCore
import XCTest

/// The same cases as in `core/ramble-audio/src/cafe.rs`.
final class VoiceInACafeTests: XCTestCase {
    private func tone(_ seconds: Double, _ amplitude: Float) -> [Float] {
        (0..<VoiceInACafe.at(seconds)).map { amplitude * sin(Float($0) * 0.09) }
    }

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: VoiceInACafe.at(seconds))
    }

    /// Two lines with a pause, and more after them.
    private func lesson(_ amplitude: Float) -> [Float] {
        silence(0.6) + [3.0, 3.2, 3.1].flatMap { tone($0, amplitude) + silence(0.5) }
    }

    func testTwoLinesStandInTheCafeWithTheStrangerAroundThem() throws {
        let mix = try XCTUnwrap(VoiceInACafe.mix(lesson: lesson(0.1), cafe: tone(20, 0.01)))
        // 0.1 s before the first word, two lines and the pause between them,
        // and a part of the pause after them.
        let own = Double(mix.count) / 16_000 - VoiceInACafe.before - VoiceInACafe.after
        XCTAssertTrue((6.8..<7.4).contains(own), "\(own)")
        XCTAssertTrue(mix.allSatisfy { abs($0) <= 0.901 })
        let quiet = VoiceInACafe.loudness(mix[..<VoiceInACafe.at(2)])
        XCTAssertGreaterThan(VoiceInACafe.loudness(mix[VoiceInACafe.at(2.2)..<VoiceInACafe.at(4)]), 4 * quiet)
        XCTAssertGreaterThan(quiet, 0, "somebody talks before the person does")
    }

    /// A far microphone and a near one are in the same café.
    func testAQuietVoiceAndALoudOneSoundTheSame() throws {
        let cafe = tone(20, 0.01)
        let quiet = try XCTUnwrap(VoiceInACafe.mix(lesson: lesson(0.004), cafe: cafe))
        let loud = try XCTUnwrap(VoiceInACafe.mix(lesson: lesson(0.4), cafe: cafe))
        XCTAssertEqual(quiet.count, loud.count)
        XCTAssertTrue(zip(quiet, loud).allSatisfy { abs($0 - $1) < 0.01 })
    }

    func testNothingIsMadeOfSilenceOrOfOneWord() {
        let cafe = tone(5, 0.01)
        XCTAssertNil(VoiceInACafe.mix(lesson: [], cafe: cafe))
        XCTAssertNil(VoiceInACafe.mix(lesson: silence(14), cafe: cafe))
        XCTAssertNil(VoiceInACafe.mix(lesson: tone(1, 0.1), cafe: cafe))
        XCTAssertNil(VoiceInACafe.mix(lesson: lesson(0.1), cafe: []))
    }
}

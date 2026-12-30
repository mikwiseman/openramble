import XCTest
@testable import DictationCore

/// Half of the cleaned sound and half of the recorded one.
///
/// The cleaner gives a voice back upside down and about 15 dB quieter. Added as
/// it comes, it would take the person out of the sound instead of the others.
final class HalfCleanedTests: XCTestCase {
    private func tone(_ hertz: Float, _ level: Float = 0.3, seconds: Float = 2) -> [Float] {
        (0..<Int(seconds * 16_000)).map { level * sin(2 * .pi * hertz * Float($0) / 16_000) }
    }

    func testTheRecordedSoundStaysWhereNothingUsefulWasCleaned() {
        let voice = tone(200)
        XCTAssertNil(HalfCleaned.mix(voice, with: [Float](repeating: 0, count: voice.count)), "silence")
        XCTAssertNil(HalfCleaned.mix(voice, with: Array(voice.dropLast())), "another length")
        XCTAssertNil(HalfCleaned.mix(voice, with: voice.map { _ in .nan }), "not a sound")
        XCTAssertNil(HalfCleaned.mix([], with: []))
    }
}

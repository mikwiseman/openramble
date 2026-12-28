import XCTest
@testable import DictationCore

/// Half of the cleaned sound and half of the recorded one.
///
/// The cleaner gives a voice back upside down and about 15 dB quieter. Added as
/// it comes, it would take the person out of the sound instead of the others.
final class HalfCleanedTests: XCTestCase {
    /// What the cleaner makes of a voice: 943 of 943 takes were upside down, and
    /// the middle factor back was -5.45.
    private static let asItComes: Float = -1 / 5.45

    private func tone(_ hertz: Float, _ level: Float = 0.3, seconds: Float = 2) -> [Float] {
        (0..<Int(seconds * 16_000)).map { level * sin(2 * .pi * hertz * Float($0) / 16_000) }
    }

    private func assertEqual(_ a: [Float]?, _ b: [Float], _ what: String, line: UInt = #line) {
        XCTAssertEqual(a?.count, b.count, what, line: line)
        let apart = zip(a ?? [], b).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(apart, 1e-4, what, line: line)
    }

    func testACleanVoiceComesOutUprightAndAtItsOwnLoudness() {
        let voice = tone(200)
        let mix = HalfCleaned.mix(voice, with: voice.map { $0 * Self.asItComes })
        assertEqual(mix, voice, "nobody else spoke, so nothing may change")
        // The way it comes doesn't matter, only that it is the same voice.
        assertEqual(HalfCleaned.mix(voice, with: voice), voice, "upright already")
        assertEqual(HalfCleaned.mix(voice, with: voice.map { $0 * 40 }), voice, "too loud")
    }

    func testAnotherVoiceIsHalfAsLoudAndThePersonAsBefore() {
        let person = tone(200), other = tone(440, 0.2)
        let mix = HalfCleaned.mix(zip(person, other).map(+), with: person.map { $0 * Self.asItComes })
        assertEqual(mix, zip(person, other).map { $0 + $1 / 2 }, "6 dB off the other voice, nothing off the person")
    }

    func testAStretchWhileThePersonStillSpeaks() {
        let person = tone(200), other = tone(440, 0.2), recorded = zip(person, other).map(+)
        let cleaned = person.prefix(12_000).map { $0 * Self.asItComes }
        let stretch = 4_000..<9_000
        let mix = HalfCleaned.mix(recorded, with: cleaned, in: stretch)
        assertEqual(mix, zip(person, other).map { $0 + $1 / 2 }[stretch].map(\.self), "as in the whole take")
        XCTAssertNil(HalfCleaned.mix(recorded, with: cleaned, in: 9_000..<12_001), "it isn't cleaned yet")
        XCTAssertNil(HalfCleaned.mix(recorded, with: [], in: 0..<0))
    }

    func testTheRecordedSoundStaysWhereNothingUsefulWasCleaned() {
        let voice = tone(200)
        XCTAssertNil(HalfCleaned.mix(voice, with: [Float](repeating: 0, count: voice.count)), "silence")
        XCTAssertNil(HalfCleaned.mix(voice, with: Array(voice.dropLast())), "another length")
        XCTAssertNil(HalfCleaned.mix(voice, with: voice.map { _ in .nan }), "not a sound")
        XCTAssertNil(HalfCleaned.mix([], with: []))
    }
}

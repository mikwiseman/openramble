import XCTest
@testable import DictationCore

final class PersonsQuarterTests: XCTestCase {
    func testTheHighestQuarterIsAskedWithAllThatEqualItsLast() {
        XCTAssertEqual(PersonsQuarter.places(in: []), [])
        XCTAssertEqual(PersonsQuarter.places(in: [0.1]), [0])
        XCTAssertEqual(PersonsQuarter.places(in: [0.1, 0.5, 0.2, 0.3]), [1])
        XCTAssertEqual(PersonsQuarter.places(in: [0.1, 0.5, 0.2, 0.3, 0.4]), [1, 4], "a part of a step counts whole")
        XCTAssertEqual(PersonsQuarter.places(in: [0.5, 0.1, 0.5, 0.5]), [0, 2, 3])
    }

    func testAPersonWhoSpeaksForAQuarterIsThereWhateverTheOthersDo() {
        XCTAssertNil(PersonsQuarter.likeness(of: []))
        let others = Array(repeating: Float(0.1), count: 30), person = Array(repeating: Float(0.5), count: 10)
        XCTAssertEqual(PersonsQuarter.likeness(of: others + person) ?? 0, 0.5, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(PersonsQuarter.likeness(of: person + others) ?? 0, PersonsQuarter.leastLikeness)
        XCTAssertLessThan(PersonsQuarter.likeness(of: others) ?? 1, PersonsQuarter.leastLikeness)
    }

    // MARK: Surely

    func testThePersonIsSurelyThereOnlyWithEnoughOfTheirVoice() {
        func voice(_ likeness: [Float], whispered: [Float]? = nil) -> LeadingEarSource.Voice {
            LeadingEarSource.Voice(
                mark: [], lock: likeness.flatMap { [0.9, $0, 0.1, 1] },
                whisperSteps: whispered.map { zip(likeness, $0).map {
                    WhisperMode.Step(spokenLong: $0, whisperedLong: $1, loudness: 0.1, isVoiced: true)
                } } ?? []
            )
        }
        // Half a second of silence, two words, silence: a quarter of it counts.
        let quiet = [Float](repeating: 0, count: 12)
        XCTAssertTrue(PersonsQuarter.isSurelyThere(in: voice(quiet + [Float](repeating: 0.5, count: 12) + quiet)))
        XCTAssertFalse(PersonsQuarter.isSurelyThere(in: voice(quiet + [Float](repeating: 0.2, count: 12) + quiet)))
        XCTAssertFalse(PersonsQuarter.isSurelyThere(in: voice(quiet + [0.9, 0.9, 0.9] + quiet)), "three steps are no sentence")
        // Whispered: unlike their usual voice, like their whisper.
        let low = [Float](repeating: 0.2, count: 12), high = [Float](repeating: 0.5, count: 12)
        XCTAssertTrue(PersonsQuarter.isSurelyThere(in: voice(low, whispered: high)))
        XCTAssertFalse(PersonsQuarter.isSurelyThere(in: voice(low, whispered: low)))
    }

    func testWithoutAVoiceToAskForNothingIsSure() {
        XCTAssertFalse(PersonsQuarter.isSurelyThere(in: nil))
        XCTAssertFalse(PersonsQuarter.isSurelyThere(in: LeadingEarSource.Voice(mark: [], lock: [])))
    }
}

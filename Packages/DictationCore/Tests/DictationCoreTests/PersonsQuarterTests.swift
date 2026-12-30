import XCTest
@testable import DictationCore

final class PersonsQuarterTests: XCTestCase {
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

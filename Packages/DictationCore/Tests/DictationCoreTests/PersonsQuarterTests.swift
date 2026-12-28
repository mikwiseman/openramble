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
}

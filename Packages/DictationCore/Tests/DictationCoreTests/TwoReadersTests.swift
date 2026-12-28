import DictationCore
import XCTest

/// The rule as it was counted and frozen on 28 December 2026.
final class TwoReadersTests: XCTestCase {
    /// Whisper beside, whisper alone, voice beside, voice alone, nobody, decibels kept.
    private func signs(_ values: [Double]) throws -> AimSigns { try XCTUnwrap(AimSigns(values)) }
    private func words(_ text: String) -> [TwoReaders.Word] {
        text.split(separator: " ").map { .init(text: String($0), certainty: 0.4, start: 0, end: 0.1) }
    }

    func testNobodyIsNobodyWhateverWasRead() throws {
        XCTAssertEqual(try TwoReaders.route(signs([0.1, 0, 0, 0.4, 0.5, -14]), firstWords: 0), .nobody)
        XCTAssertEqual(try TwoReaders.route(signs([0, 0.4, 0, 0, 0.6, -85]), firstWords: 7), .nobody)
        XCTAssertEqual(try TwoReaders.route(signs([0.51, 0, 0, 0, 0.49, 0]), firstWords: 7), .second)
    }

    /// In a very quiet room the network says "nobody" about an ordinary voice now and then,
    /// and takes nothing of it away. Whoever is silent leaves next to nothing.
    func testNobodyLeavesNextToNothingOfTheSound() throws {
        let limit = AimSigns.mostKeptOfNobody
        XCTAssertTrue(try signs([0, 0, 0, 0.1, 0.9, limit]).isNobody(firstWords: 7))
        XCTAssertFalse(try signs([0, 0, 0, 0.1, 0.9, limit + 0.1]).isNobody(firstWords: 7))
        XCTAssertFalse(try signs([0, 0, 0, 0.1, 0.9, 0]).isNobody(firstWords: 1))
        XCTAssertFalse(try signs([0, 0, 0, 0.51, 0.49, -85]).isNobody(firstWords: 7))
        XCTAssertNotEqual(try TwoReaders.route(signs([0, 0, 0, 0.1, 0.9, -4]), firstWords: 7), .nobody)
        // Voice Lock heard none of the person's words either: that is two against one.
        XCTAssertEqual(try TwoReaders.route(signs([0, 0, 0, 0.1, 0.9, -4]), firstWords: 0), .nobody)
    }

    /// Of a stranger it sometimes leaves a lot, but then it is surer than it ever is by mistake.
    func testWhereTheNetworkIsSureTheRestOfTheSoundIsNotThePersons() throws {
        let sure = AimSigns.surelyNobody
        XCTAssertTrue(try signs([0, 0, 0, 1 - sure, sure, -0.6]).isNobody(firstWords: 12))
        XCTAssertFalse(try signs([0, 0, 0, 0.011, 0.989, -0.6]).isNobody(firstWords: 12))
        XCTAssertEqual(try TwoReaders.route(signs([0, 0, 0, 0.005, 0.995, -0.6]), firstWords: 12), .nobody)
    }

    func testABlankLockStaysBlankBesideOthersOnly() throws {
        XCTAssertEqual(try TwoReaders.route(signs([1, 0, 0, 0, 0, -0.5]), firstWords: 0), .blank)
        XCTAssertEqual(try TwoReaders.route(signs([0.6, 0.4, 0, 0, 0, 0]), firstWords: 0), .blank)
        XCTAssertEqual(try TwoReaders.route(signs([0.4, 0.6, 0, 0, 0, 0]), firstWords: 0), .today)
        XCTAssertEqual(try TwoReaders.route(signs([0, 0, 0, 1, 0, 0]), firstWords: 0), .today)
        XCTAssertEqual(try TwoReaders.route(signs([0, 1, 0, 0, 0, 0]), firstWords: 1), .second)
        XCTAssertEqual(try TwoReaders.route(signs([1, 0, 0, 0, 0, -9]), firstWords: 1), .second, "one word is not blank")
    }

    func testTheSecondOnesSentenceStandsUnlessItLostMoreThanHalf() {
        XCTAssertEqual(TwoReaders.text(firstWords: 4, second: words("we go")), "we go")
        XCTAssertNil(TwoReaders.text(firstWords: 5, second: words("we go")))
        XCTAssertNil(TwoReaders.text(firstWords: 1, second: []))
        XCTAssertEqual(TwoReaders.text(firstWords: 0, second: words("we go")), "we go")
        XCTAssertEqual(TwoReaders.text(firstWords: 3, second: words("Call me at 7, please.")), "Call me at 7, please.")
    }

    func testBrokenSignsAreNoSigns() {
        XCTAssertNil(AimSigns([1, 0, 0, 0, 0]))
        XCTAssertNil(AimSigns([1, 0, 0, 0, 0, .infinity]))
    }
}

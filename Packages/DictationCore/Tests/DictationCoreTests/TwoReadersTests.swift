import DictationCore
import XCTest

/// The rule as it was counted and frozen on 28 December 2026.
final class TwoReadersTests: XCTestCase {
    /// Whisper beside, whisper alone, voice beside, voice alone, nobody, decibels kept.
    private func signs(_ values: [Double]) throws -> AimSigns { try XCTUnwrap(AimSigns(values)) }
    /// A long take is aimed piece by piece. Nobody spoke in it where every piece says so and
    /// no moment is left out.
    func testALongTakeIsNobodysOnlyWhereEveryPieceSaysSo() throws {
        let silent = try signs([0, 0, 0.003, 0, 0.997, -38]), spoken = try signs([0, 0, 0.99, 0, 0.01, -1])
        func isNobody(_ pieces: [(range: Range<Int>, signs: AimSigns)], of count: Int = 30) -> Bool {
            AimSigns.isNobody(pieces, of: count, firstWords: 12)
        }
        XCTAssertTrue(isNobody([(0..<12, silent), (12..<30, silent)]))
        XCTAssertTrue(isNobody([(0..<12, silent), (12..<31, silent)]), "the channels have a moment more")
        XCTAssertFalse(isNobody([(0..<12, silent), (12..<30, spoken)]))
        XCTAssertFalse(isNobody([(0..<12, silent), (13..<30, silent)]), "a moment that no piece holds")
        XCTAssertFalse(isNobody([(12..<30, silent)]), "the beginning is gone")
        XCTAssertFalse(isNobody([(0..<12, silent)]), "paused, then one microphone")
        XCTAssertFalse(isNobody([], of: 0))
    }

    func testBrokenSignsAreNoSigns() {
        XCTAssertNil(AimSigns([1, 0, 0, 0, 0]))
        XCTAssertNil(AimSigns([1, 0, 0, 0, 0, .infinity]))
    }
}

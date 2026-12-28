import DictationCore
import Foundation
import XCTest

/// The ten checks that came with the rule, and what may never happen to a take.
/// The port gave the original's text in 20,000 made-up takes on 28 December 2026.
final class TwoReadersTests: XCTestCase {
    private typealias Word = TwoReaders.Word

    /// Each word a third of a second after the one before, unless a check says otherwise.
    private func words(_ text: String, _ certainties: [Double] = [], lastEnd: Double? = nil) -> [Word] {
        let all = text.split(separator: " ").map(String.init)
        return all.enumerated().map { index, word in
            let start = 0.3 * Double(index + 1)
            let end = index == all.count - 1 ? lastEnd ?? start + 0.05 : start + 0.05
            return Word(
                text: word, certainty: certainties.isEmpty ? 0.99 : certainties[certainties.count == 1 ? 0 : index],
                start: min(start, end), end: end
            )
        }
    }

    private func signs(_ values: [Double] = [1, 0, 0, 0, 0, -0.5]) throws -> AimSigns { try XCTUnwrap(AimSigns(values)) }

    func testTheTenChecks() throws {
        struct Check { let name: String, signs: [Double], first: [Word], second: [Word], expected: String }
        let whisper = [1, 0, 0, 0, 0, -0.5]
        let checks = [
            Check(
                name: "nobody speaks, whatever was read", signs: [0.1, 0, 0, 0, 0.9, -0.5],
                first: words("tovi"), second: words("tovi peka"),
                expected: ""
            ),
            Check(
                name: "dropped speech keeps the first one's", signs: [0.8, 0, 0.2, 0, 0, -0.5],
                first: words("davo luma keri"), second: words("davo sula keri"),
                expected: "davo luma keri"
            ),
            Check(
                name: "the second one alone, and sure", signs: whisper,
                first: words(""), second: words("vemi loru", [0.96, 0.98]),
                expected: "vemi loru"
            ),
            Check(
                name: "it lost more than half", signs: [0, 1, 0, 0, 0, -0.5],
                first: words("dema rovi nalu"), second: words("veko"),
                expected: "dema rovi nalu"
            ),
            Check(
                name: "too little in common", signs: whisper,
                first: words("bivo ranu pemi lita", [0.8]), second: words("bivo sako neli vuto"),
                expected: "bivo ranu pemi lita"
            ),
            Check(
                name: "one word, the marks of the first one stay", signs: whisper,
                first: words("Ruvo, zori pavo nala tevi", [0.99, 0.9, 0.99, 0.99, 0.99]), second: words("ruvo moki pavo nala tevi", [0.96]),
                expected: "Ruvo, moki pavo nala tevi"
            ),
            Check(
                name: "the second one leads and drops a word", signs: whisper,
                first: words("navi zor pek fula", [0.85]), second: words("navi pek fula"),
                expected: "navi pek fula"
            ),
            Check(
                name: "a number stays, the end comes in", signs: whisper,
                first: words("zavi 7 doli", [0.8]), second: words("zavi 8 doli peka", [0.95]),
                expected: "zavi 7 doli peka"
            ),
            Check(
                name: "an attenuated take, all of the first one's words are there", signs: [1, 0, 0, 0, 0, -2],
                first: words("vako liru temi"), second: words("vako fenu liru temi soro", [0.99, 0.7, 0.99, 0.99, 0.94]),
                expected: "vako fenu liru temi soro"
            ),
            Check(
                name: "three words the first one is sure of", signs: whisper,
                first: words("kavi rovo lazi tefu peni", [0.88]), second: words("kavi duva meru fola peni", [0.7]),
                expected: "kavi rovo lazi tefu peni"
            ),
        ]
        for check in checks {
            let said = check.first.map(\.text).joined(separator: " ")
            let text = try TwoReaders.text(signs(check.signs), first: check.first, second: check.second) ?? said
            XCTAssertEqual(text, check.expected, check.name)
        }
    }

    func testTheSecondOneIsAskedOnlyWhereItMayCount() throws {
        let taken = words("we go there today")
        XCTAssertEqual(try TwoReaders.route(signs([0, 0, 1, 0, 0, 0]), first: taken), .first, "a voice beside others")
        XCTAssertEqual(try TwoReaders.route(signs([0, 0, 0, 1, 0, 0]), first: taken), .first, "a clear voice alone")
        XCTAssertEqual(try TwoReaders.route(signs([0, 0, 0, 1, 0, 0]), first: words("we go there", [0.9])), .alone)
        XCTAssertEqual(try TwoReaders.route(signs([0.9, 0, 0, 0, 0.1, 0]), first: taken), .first, "perhaps nobody")
        XCTAssertEqual(try TwoReaders.route(signs([0, 0, 0, 0.4, 0.6, 0]), first: []), .mute)
        XCTAssertEqual(try TwoReaders.route(signs([1, 0, 0, 0, 0, -3.1]), first: []), .first)
    }

    func testASecondOneThatFailedChangesNothing() throws {
        XCTAssertNil(try TwoReaders.text(signs(), first: words("we go there"), second: []))
        let broken = [Word(text: "we", certainty: .nan, start: 0, end: 1)]
        XCTAssertNil(try TwoReaders.text(signs(), first: words("we"), second: broken))
        XCTAssertNil(AimSigns([1, 0, 0, 0, 0]))
        XCTAssertNil(AimSigns([1, 0, 0, 0, 0, .infinity]))
    }
}

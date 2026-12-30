@testable import DictationCore
import XCTest

final class LeadingPartsTests: XCTestCase {
    private let second = 16_000

    /// A word every half second.
    private func say(_ text: String, at start: Double = 0, sure: Double = 0.9) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map {
            .init(text: String($1), start: start + Double($0) * 0.5, end: start + Double($0) * 0.5 + 0.4, confidence: sure)
        }
    }

    /// A room with other people in it, and a voice this much like the person's.
    private func lock(_ seconds: Double, likeness: Float = 0.6) -> [Float] {
        (0..<Int(seconds * 12.5)).flatMap { _ in [likeness, likeness, -0.5, 1] as [Float] }
    }

    private func part(_ from: Double, _ to: Double, _ text: String?, likeness: Float = 0.6) -> LeadingParts.Part {
        .init(
            range: Int(from * 16_000)..<Int(to * 16_000),
            heard: text.map { .init(pieces: [say($0)], lock: lock(to - from, likeness: likeness)) }
        )
    }

    /// Where nobody pauses, a part ends anywhere, and a word that is cut in two is
    /// the first one's.
    func testAWordAcrossTwoPartsIsTheFirstOnes() {
        let first = say("мы идем на выставку картин", at: 0)
        let written = LeadingParts.write(
            [[part(0, 1.7, "мы идём на"), .init(
                range: Int(1.7 * 16_000)..<4 * second,
                heard: .init(pieces: [say("картин", at: 0.3)], lock: lock(2.3))
            )]], first: first, keeping: []
        )
        XCTAssertEqual(written?.text, "мы идём на выставку картин")
        XCTAssertEqual(written?.reason, .repaired)
    }

    /// It begins two seconds earlier than that and has heard the word whole.
    func testAWordAcrossTwoPartsIsHeardWholeByTheSecondOne() {
        let first = say("потом мы идем на высадку картин сегодня", at: 0)
        func write(_ one: String, _ other: String) -> String? {
            LeadingParts.write(
                [[part(0, 2.2, one), .init(
                    range: Int(2.2 * 16_000)..<5 * second,
                    heard: .init(pieces: [say(other, at: 0.5 - 2.2)], lock: lock(2.8))
                )]], first: first, keeping: []
            )?.text
        }
        // Both have heard "идём": there the second one takes over.
        XCTAssertEqual(
            write("Потом мы идём на вы", "Мы идём на выставку картин сегодня."), "Потом мы идём на выставку картин сегодня."
        )
        // No word the same: it takes over in the middle, a second before the seam.
        XCTAssertEqual(
            write("Потом мы едем на вы", "И дом ну выставку картин сегодня."), "Потом мы дом ну выставку картин сегодня."
        )
    }

    /// Nobody paused, and a few English words were spoken in one part of it.
    func testTwoLanguagesInOnePartLeaveTheOthersAlone() {
        let both = say("отправь письмо сегодня вечером and tell him we are ready tomorrow", at: 20)
        let first = say("мы идем домой", at: 0) + both + say("потом на вакзал", at: 40)
        let written = LeadingParts.write(
            [[part(0, 20, "мы идём домой"), part(20, 40, "отправь письмо энд тел хим"), part(40, 60, "потом на вокзал")]],
            first: first, keeping: []
        )
        XCTAssertEqual(
            written?.text, "мы идём домой " + both.map(\.text).joined(separator: " ") + " потом на вокзал"
        )
    }

    func testAWordThePersonTaughtStays() {
        let first = say("мы идем", at: 0) + say("открой рэмбл сейчас", at: 20)
        let written = LeadingParts.write(
            [[part(0, 20, "мы идём")], [part(20, 40, "открой рембо сейчас")]], first: first, keeping: [3]
        )
        XCTAssertEqual(written?.text, "мы идём открой рэмбл сейчас")
    }
}

extension LeadingPartsTests {
    /// Two readings of the two seconds before the cut, on slightly different clocks.
    private func atCut(
        _ left: [String], at a: Double, _ right: [String], at b: Double, first: [String]
    ) -> [ASRResult.Word]? {
        func words(_ text: [String], _ start: Double) -> [ASRResult.Word] {
            text.enumerated().map {
                let middle = start + Double($0.offset) * 0.22
                return .init(text: $0.element, start: middle - 0.055, end: middle + 0.055, confidence: 0.6)
            }
        }
        let before = words(["начало"], 17.5) + words(left, a)
        let after = words(right, b - 20) + words(["конец"], 0.5)
        let primary = words(["начало"], 17.5) + words(first, a) + words(["конец"], 20.5)
        return LeadingParts.write([[
            .init(range: 0..<20 * second, heard: .init(pieces: [before], lock: lock(20))),
            .init(range: 20 * second..<40 * second, heard: .init(pieces: [after], lock: lock(20)))
        ]], first: primary, keeping: [])?.words
    }

    func testBackwardCutKeepsTheFirstReadersOrderAndTimes() {
        let pair = ["да", "нет"]
        let written = atCut(pair, at: 19, pair, at: 18.74, first: pair)
        XCTAssertEqual(written?.map(\.text), ["начало", "да", "нет", "конец"])
        XCTAssertEqual(written?.dropFirst().first?.start, 19 - 0.055)
    }

    /// The word on the cut has its middle before it for one reader and behind it
    /// for the other. It was said once.
    func testAWordOnTheCutIsWrittenOnce() {
        func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: 0.6)
        }
        func written(_ next: String) -> [String]? {
            LeadingParts.write([[
                .init(range: 0..<20 * second, heard: .init(
                    pieces: [[word("начало", 17, 17.5), word("да", 18.5, 18.7), word("потом", 19.4, 20)]], lock: lock(20)
                )),
                .init(range: 20 * second..<40 * second, heard: .init(
                    pieces: [[word(next, -0.5, 0.7), word("конец", 1, 1.5)]], lock: lock(20)
                ))
            ]], first: [
                word("начало", 17, 17.5), word("да", 18.5, 18.7), word("потом", 19.4, 20.1), word("конец", 21, 21.5)
            ], keeping: [])?.words.map(\.text)
        }
        XCTAssertEqual(written("потом"), ["начало", "да", "потом", "конец"])
    }

    /// The first one heard the digit on both sides of the cut. Where the second one
    /// hands back, or takes over, its own is one of the two and not an echo.
    func testADigitSaidTwiceAtACutStaysTwice() {
        func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: 0.95)
        }
        func part(_ from: Int, _ words: [ASRResult.Word]?) -> LeadingParts.Part {
            .init(range: from * second..<(from + 20) * second, heard: words.map {
                .init(pieces: [$0.map { word($0.text, $0.start - Double(from), $0.end - Double(from)) }], lock: lock(20))
            })
        }
        let code = word("код", 19, 19.3), zero = word("ноль", 20.4, 20.6)
        let handsBack = [code, word("два", 19.68, 19.88), word("два", 20, 20.16), zero]
        for helper in [[code, word("два", 19.88, 20)], [code, word("два", 19.7, 19.86), word("два", 19.98, 20)]] {
            let text = LeadingParts.write([[part(0, helper), part(20, nil)]], first: handsBack, keeping: [])?.text
            XCTAssertEqual(text, "код два два ноль")
        }
        let takesOver = [code, word("два", 19.83, 19.99), word("два", 20.12, 20.32), zero]
        XCTAssertEqual(LeadingParts.write(
            [[part(0, nil), part(20, [word("два", 20, 20.08), zero])]], first: takesOver, keeping: []
        )?.text, "код два два ноль")
    }

    func testAmbiguousCutKeepsTheFirstReadersWords() {
        let written = atCut(["да", "да"], at: 18.8, ["да"], at: 18.91, first: ["да", "вот"])
        XCTAssertEqual(written?.map(\.text), ["начало", "да", "вот", "конец"])
    }
}

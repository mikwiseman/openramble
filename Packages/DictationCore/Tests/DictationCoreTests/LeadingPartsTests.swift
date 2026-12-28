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

    func testEachStretchIsWrittenByTheOneThatLeads() {
        let first = say("мы идем на высадку", at: 0) + say("потом на вакзал", at: 20)
        let written = LeadingParts.write(
            [[part(0, 20, "мы идём на выставку")], [part(20, 40, "потом на вокзал")]], first: first, keeping: []
        )
        XCTAssertEqual(written?.text, "мы идём на выставку потом на вокзал")
        XCTAssertEqual(written?.words.map(\.start), first.map(\.start))
        XCTAssertEqual(written?.reason, .led)
    }

    /// In a shorter take the older rule's text stays there. In this one there is none.
    func testInAQuietPlaceTheOneThatLeadsWritesToo() {
        let silent = lock(20).enumerated().map { $0 % 4 == 2 && $0 / 40 % 2 == 1 ? -4 : $1 }
        XCTAssertTrue(LeadingEar.isQuiet(silent))
        let written = LeadingParts.write(
            [[.init(range: 0..<20 * second, heard: .init(pieces: [say("мы идём на выставку")], lock: silent))]],
            first: say("мы идем на высадку"), keeping: []
        )
        XCTAssertEqual(written?.text, "мы идём на выставку")
    }

    func testAPartNobodyReadStaysAsItWas() {
        let first = say("мы идем на высадку", at: 0) + say("потом на вакзал", at: 20) + say("и дамой", at: 40)
        let stretches = [[part(0, 20, "мы идём на выставку")], [part(20, 40, nil)], []]
        XCTAssertEqual(
            LeadingParts.write(stretches, first: first, keeping: [])?.text, "мы идём на выставку потом на вакзал и дамой"
        )
        XCTAssertNil(LeadingParts.write([[part(0, 20, nil)]], first: first, keeping: []))
        XCTAssertNil(LeadingParts.write([], first: first, keeping: []))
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

    /// What it has heard of an unread part stays the first one's.
    func testTheSoundBeforeAPartIsNotWrittenTwice() {
        let first = say("потом мы идем на высадку картин сегодня", at: 0)
        let written = LeadingParts.write(
            [[part(0, 2, nil), .init(
                range: 2 * second..<5 * second,
                heard: .init(pieces: [say("мы идём на выставку картин сегодня", at: -1.5)], lock: lock(3))
            )]], first: first, keeping: []
        )
        XCTAssertEqual(written?.text, "потом мы идем на выставку картин сегодня")
    }

    func testStrangersStayOutOfAStretch() {
        let first = say("мы идем домой", at: 0) + say("чужие слова рядом", at: 20)
        let written = LeadingParts.write(
            [[part(0, 20, "мы идём домой")], [part(20, 40, "", likeness: 0)]], first: first, keeping: []
        )
        XCTAssertEqual(written?.text, "мы идём домой")
        let nobody = LeadingParts.write([[part(0, 40, "", likeness: 0)]], first: first, keeping: [])
        XCTAssertEqual(nobody?.words, [])
        XCTAssertEqual(nobody?.reason, .stranger)
    }

    func testAStretchInTwoLanguagesStays() {
        let both = say("отправь письмо сегодня вечером and tell him we are ready tomorrow", at: 20)
        let first = say("мы идем домой", at: 0) + both
        let written = LeadingParts.write(
            [[part(0, 20, "мы идём домой")], [part(20, 40, "отправь письмо энд тел хим")]], first: first, keeping: []
        )
        XCTAssertEqual(written?.text, "мы идём домой " + both.map(\.text).joined(separator: " "))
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

    func testTheFirstOnesWordsComeAlongWithAPart() async {
        let asked = MeasurementBox<[String]>()
        let early = EarlyReadings<String>(beyond: 0, overlap: 2 * second, isFor: { _ in true }, read: { samples, before, first in
            let words = first?.words.map { "\($0.text) \(($0.start * 10).rounded() / 10)" } ?? ["nobody"]
            let length = "\(before / 16_000) + \((samples.count - before) / 16_000) s: "
            asked.set((asked.get() ?? []) + [length + words.joined(separator: ", ")])
            return ""
        })
        let sound = [Float](repeating: 0.1, count: 40 * second)
        early.submit(.unbroken(samples: Array(sound.prefix(15 * second)), baseOffset: 0))
        early.submit(.unbroken(samples: Array(sound.prefix(10 * second)), baseOffset: 15 * second))
        early.submit(.commit(sound))
        early.heard(ASRResult(
            text: "раз два", words: say("раз", at: 24) + say("два", at: 30), audioDuration: 40, processingDuration: 0
        ), in: sound, baseOffset: 0)
        XCTAssertEqual(early.begun(in: 0..<sound.count), [0..<15 * second, 15 * second..<25 * second, 25 * second..<40 * second])
        _ = await early.reading(of: 25 * second..<40 * second)
        XCTAssertEqual(asked.get(), ["0 + 15 s: nobody", "2 + 10 s: nobody", "2 + 15 s: два 5.0"])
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

    func testRepeatedWordsAtCutArePairedInOrder() {
        let twice = ["да", "да"]
        for (a, b) in [(18.8, 18.8), (18.8, 19.02), (19.02, 18.8)] {
            let written = atCut(twice, at: a, twice, at: b, first: twice)
            XCTAssertEqual(written?.map(\.text), ["начало", "да", "да", "конец"])
        }
        let agreed = atCut(twice, at: 18.8, twice, at: 19.02, first: ["там"])
        XCTAssertEqual(agreed?.map(\.text), ["начало", "да", "да", "конец"])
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

    /// "три" was heard as "два", which is also the next word. Both were said.
    func testACorrectedWordBeforeTheCutStaysBesideTheSameOneBehindIt() {
        let left = [
            ASRResult.Word(text: "код", start: 19, end: 19.35), ASRResult.Word(text: "два", start: 19.76, end: 19.99)
        ]
        for start in [19.98, 20] {
            XCTAssertEqual(LeadingParts.write([[
                .init(range: 0..<20 * second, heard: .init(pieces: [left], lock: lock(20))),
                .init(range: 20 * second..<40 * second, heard: nil)
            ]], first: [
                left[0], .init(text: "три", start: 19.76, end: 19.99, confidence: 0.1),
                .init(text: "два", start: start, end: 20.21), .init(text: "ноль", start: 20.4, end: 20.7)
            ], keeping: [])?.text, "код два два ноль")
        }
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

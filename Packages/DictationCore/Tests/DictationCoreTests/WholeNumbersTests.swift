import XCTest
@testable import DictationCore

/// The first recognizer's long rows of digits stand, and nothing but digits is exchanged.
/// Every number here is made up.
final class WholeNumbersTests: XCTestCase {
    /// The text of the second one with the digits of the first one that must stand. Each
    /// word of the first one takes 0.4 s. A word of the second one with a partner behind
    /// it ("code/0") is said when that one is, the others share the time between.
    private func written(_ second: String, by first: String, isPerson: ([Int]) -> Bool = { _ in true }) -> String {
        let parts = second.split(separator: " ").map { $0.split(separator: "/").map(String.init) }
        let said = first.split(separator: " ").map(String.init), partners = parts.map { $0.count > 1 ? Int($0[1]) : nil }
        func word(_ text: String, _ time: Range<Double>) -> WholeNumbers.Word { 
            .init(letters: LeadingEar.letters(of: text), time: time, isAmount: WholeNumbers.isAmount(text))
        }
        let words = parts.indices.map { place -> WholeNumbers.Word in
            if let partner = partners[place] { return word(parts[place][0], 0.4 * Double(partner)..<0.4 * Double(partner + 1)) }
            let before = partners[..<place].last { $0 != nil }.flatMap { $0 }.map { $0 + 1 } ?? 0
            let from = partners[..<place].lastIndex { $0 != nil }.map { $0 + 1 } ?? 0
            let to = partners[place...].firstIndex { $0 != nil } ?? parts.count
            let after = to < parts.count ? partners[to]! : said.count
            let long = 0.4 * Double(after - before) / Double(to - from), start = 0.4 * Double(before) + long * Double(place - from)
            return word(parts[place][0], start..<start + long)
        }
        var written = parts.map { $0[0] }
        let places = WholeNumbers.places(
            in: words, partners: partners,
            of: said.enumerated().map { word($1, 0.4 * Double($0)..<0.4 * Double($0 + 1)) }, isPerson: isPerson
        )
        for place in places where !place.isSame {
            written.replaceSubrange(place.words, with: WholeNumbers.texts(
                of: place.number.map { said[$0] }, inPlaceOf: Array(written[place.words])
            ).texts)
        }
        return written.joined(separator: " ")
    }

    func testALongNumberIsTheFirstOnes() {
        let first = "call five five five oh one three four after lunch"
        for second in ["555-34", "5 5 4", "5550-0144"] {
            XCTAssertEqual(written("Call/0 \(second) after/8 lunch./9", by: first), "Call five five five oh one three four after lunch.")
        }
        XCTAssertEqual(written("Call/0 after/8 lunch./9", by: first), "Call five five five oh one three four after lunch.")
    }

    /// With as many digits on both sides only the digits change, and all around them stays.
    func testTheTextAroundTheDigitsStays() {
        for (second, first, text) in [
            ("555-0124.", "five five five oh one three four", "555-0134."), ("SU1235", "1234", "SU1234"),
            ("12,98", "1299", "12,99"), ("$1498", "1499", "$1499"), ("SU123", "1234", "SU1234"), ("1", "8Б123.", "8Б123"),
        ] {
            let count = first.split(separator: " ").count
            XCTAssertEqual(written("take/0 \(second) now/\(count + 1)", by: "take \(first) now"), "take \(text) now")
        }
    }

    /// The same digits are left as they are written, and a longer number never loses to a
    /// part of it.
    func testALongNumberIsNeverShortenedByAPartOfIt() {
        let first = "call five five five oh one three four after lunch"
        for second in ["555-0134", "1555-0134", "555-01349"] {
            XCTAssertEqual(written("Call/0 \(second) after/8 lunch./9", by: first), "Call \(second) after lunch.")
        }
        XCTAssertEqual(written("Call/0 555-0134 after/3 lunch./4", by: "call 5 6 after lunch"), "Call 555-0134 after lunch.",
                       "it hardly heard the number")
        XCTAssertEqual(written("in/0 2024 last/2", by: "in 24 last"), "in 2024 last")
        XCTAssertEqual(written("Call/0 5550109876 after/2", by: "call 55501 after"), "Call 5550109876 after")
    }

    /// What it has more is only the last digits once more.
    func testRepeatedDigitsAreNoLongerNumber() {
        for (second, first) in [("313131313", "3131"), ("1144966666", "1144966"), ("7006012 06012", "7006012"), ("8866", "886")] {
            XCTAssertEqual(written("code/0 \(second) then/2", by: "code \(first) then"), first.count > 3 ? "code \(first) then" : "code \(second) then")
        }
        XCTAssertEqual(written("code/0 12341234 then/2", by: "code 1234 then"), "code 12341234 then", "said twice")
    }

    /// The second one hears a word in the middle of a number and has some of it on both sides.
    func testAPartOfTheNumberIsNotWrittenBesideIt() {
        XCTAssertEqual(written("code/0 8 ate 81 then/2", by: "code 88132 then"), "code ate 88132 then")
        XCTAssertEqual(written("gate/0 1235 or 5678 today/2", by: "gate 12345678 today"), "gate 1235 or 5678 today", "two numbers")
    }

    /// Of three digits and fewer, and of a number in words, nothing is exchanged.
    func testAShortNumberIsTheSecondOnes() {
        XCTAssertEqual(written("at/0 6.30 done/4", by: "at 6 4 5 done"), "at 6.30 done")
        XCTAssertEqual(written("in/0 twenty ten/2", by: "in 20 10"), "in twenty ten")
        XCTAssertEqual(written("take/0 or/2 three/3", by: "take two or three"), "take or three")
        XCTAssertEqual(written("bring/0 a few/1 boxes/2", by: "bring 12 boxes"), "bring a few boxes")
    }

    /// A digit beside such a word is a part of it.
    func testANumberInWordsStays() {
        for (second, first) in [
            ("in/0 two/1 thousand and ten/2", "in 2010 ten"), ("in/0 two thousand and ten/2", "in 2010 moved"),
            ("in/0 two thousand and five done/2", "in 2005 done"), ("pay/0 twelve thousand five hundred now/2", "pay 12500 now"),
            ("примерно/0 5 тысяч рублей/2", "примерно 5000 рублей"), ("в/0 тысяча девятьсот пять году/2", "в 1905 году"),
        ] {
            XCTAssertEqual(written(second, by: first), written(second, by: ""))
        }
        XCTAssertEqual(written("code/0 1235 twenty/2", by: "code 1234 twenty"), "code 1234 twenty")
    }

    func testAWordBetweenTwoNumbersStays() {
        XCTAssertEqual(written("gate/0 1234 or 5678 today/3", by: "gate 1234 5678 today"), "gate 1234 or 5678 today")
        XCTAssertEqual(written("gate/0 1235 or 5678 today/3", by: "gate 1234 5678 today"), "gate 1234 or 5678 today")
        XCTAssertEqual(written("gate/0 12345678 today/4", by: "gate 1234 or 5679 today"), "gate 12345679 today")
    }

    func testThePlusAndTheMarkBehindItStay() {
        XCTAssertEqual(written("call/0 +441235.", by: "call four four one two three four"), "call +441234.")
        XCTAssertEqual(written("call/0 441235", by: "call +441234,"), "call +441234")
    }

    /// Digits beside the ones that both have, or where nobody else has any, are looked at
    /// by themselves.
    func testWhatSomebodyElseSaysIsNotPutIn() {
        XCTAssertEqual(written("Call/0 after/8 lunch./9", by: "call 5 5 5 0 1 3 4 after lunch") { _ in false }, "Call after lunch.")
        XCTAssertEqual(written("code/0 1234/1", by: "code 1234 99") { $0 != [2] }, "code 1234")
        XCTAssertEqual(written("code/0 1234/1", by: "code 1234 99"), "code 1234 99")
        // Though the second one's number lasts into them.
        XCTAssertEqual(written("code/0 1234", by: "code 1234 99") { $0 != [2] }, "code 1234")
        XCTAssertEqual(written("code/0 1234", by: "code 99 1234 one") { $0 != [1] && $0 != [3] }, "code 1234")
    }

    func testTwoNumbersThatWereNotWrittenStayInOrder() {
        XCTAssertEqual(written("codes/0 now/8", by: "codes 1234 a while and then more 5678 now"), "codes 1234 5678 now")
    }

    /// Each long number stands once, in the place where it was said, and short ones stay.
    func testNumbersStandWhereTheyWereSaid() {
        for (second, first, text) in [
            ("take/0 5678 not 5678 now/3", "take 1234 5678 now", "take 1234 not 5678 now"),
            ("from/0 2024 to 2025 now/3", "from 2024 2024 now", "from 2024 to 2024 now"),
            ("call/0 5550199 no 5550198 now/3", "call 5550120 5550199 now", "call 5550120 no 5550199 now"),
            ("take/0 13 now/4", "take 12 or 34 now", "take 13 now"),
        ] {
            XCTAssertEqual(written(second, by: first), text)
        }
    }

    /// The last digit of a price is often there twice, and that is right.
    func testAPriceKeepsItsPoint() {
        XCTAssertEqual(written("pay/0 129,99 now/2", by: "pay 1299 now"), "pay 129,99 now")
    }

    /// A small word misheard in the middle of a code doesn't take a part of it away.
    func testACodeWithAWordInItIsWhole() {
        XCTAssertEqual(written("number/0 325 now/4", by: "number 323 azal 45 now"), "number 323 45 now")
        XCTAssertEqual(written("dial/0 54123 then 2 now/2", by: "dial 541234 now"), "dial 541234 then 2 now")
    }

    func testTwoNumbersInOneTake() {
        XCTAssertEqual(
            written("room/0 41 floor/5 22 done/10", by: "room 4 1 2 5 floor 2 2 7 7 done"), "room 4 1 2 5 floor 2 2 7 7 done"
        )
    }

    // MARK: What a made-up take has found (26 December)

    /// The English text of `second` where the first one has these words, each with its times.
    private func english(_ second: String, by first: [(String, Double, Double)], isLocked: Bool = true) -> String? {
        let words = first.map { ASRResult.Word(text: $0.0, start: $0.1, end: $0.2, confidence: 0.95) }
        var take = LeadingEnglish(first: words, length: (words.last?.end ?? 0) + 0.5)
        while take.piece() != nil { take.take(second, isLocked: isLocked) }
        return take.outcome()?.text
    }

    /// The first one has lost the word between two codes. It ended the app: the same
    /// number stood before the word and behind it.
    func testTheSameCodeTwiceWithAWordBetween() {
        let first = [("read", 0.52, 0.86), ("table", 0.88, 1.14), ("4831", 1.16, 1.24), ("4831", 1.25, 1.99), ("by", 2.17, 2.48)]
        XCTAssertEqual(english("Read table four eight three one or four eight three one.", by: first), "Read table 4831 or 4831.")
        XCTAssertEqual(english("Read table 4831 or 4831 by.", by: first), "Read table 4831 or 4831 by.")
        XCTAssertEqual(written("table/0 4831 or 4831 by/3", by: "table 4831 4831 by"), "table 4831 or 4831 by")
        XCTAssertEqual(written("table/0 4831 or 4837 by/3", by: "table 4831 4831 by"), "table 4831 or 4831 by")
    }

    /// "Not" stands where it was said, also where the first one heard another word in another place.
    func testAWordNeverGoesOverANumber() {
        let first = [("deliver", 0.0, 0.3), ("note", 0.4, 0.7), ("3131", 0.8, 1.1), ("7891", 1.2, 1.5)]
        for isLocked in [true, false] {
            XCTAssertEqual(
                english("Deliver three one three one not seven eight nine one", by: first, isLocked: isLocked),
                "Deliver 3131 not 7891"
            )
            XCTAssertEqual(english("Deliver 3131 not 7891.", by: first, isLocked: isLocked), "Deliver 3131 not 7891.")
        }
    }

    /// The whole code once more and the beginning of it again is no longer number. A code
    /// that is written exactly twice was said twice.
    func testACodeThatGoesRoundIsWrittenOnce() {
        for second in ["567856785", "56785678567"] {
            XCTAssertEqual(written("only/0 \(second) today/2", by: "only 5678 today"), "only 5678 today")
        }
        for second in ["56785678", "56785", "567856"] {
            XCTAssertEqual(written("only/0 \(second) today/2", by: "only 5678 today"), "only \(second) today")
        }
    }

    /// Times that run backwards, as where two windows of a recognizer overlap, end nothing.
    func testNumbersWithTimesInAWrongOrderEndNothing() {
        let first = [("code", 0.0, 0.3), ("4831", 2.4, 2.9), ("7891", 0.9, 1.2), ("for", 1.1, 1.0), ("4831", 0.4, 0.2), ("now", 3, 3.2)]
        for second in [
            "Code 4831 7891 for 4831 now", "Code four eight three one for seven eight nine one or 4831 now", "Code 7891 now",
            "Code 48 31 for 78 91 now", "+", "4831", "Code for 4831 for 7891 for", "Now 4831 code 7891 for four",
        ] {
            for order in [first, first.reversed(), Array(first.dropFirst(2)), first + first] {
                for isLocked in [true, false] {
                    let text = english(second, by: order, isLocked: isLocked)
                    XCTAssertFalse(text?.isEmpty ?? false)
                }
                let words = order.map { ASRResult.Word(text: $0.0, start: $0.1, end: $0.2, confidence: 0.95) }
                let other = second.split(separator: " ").enumerated().map {
                    ASRResult.Word(text: String($1), start: 3 - 0.3 * Double($0), end: 2.9 - 0.3 * Double($0), confidence: 0.9)
                }
                let lock: [Float] = Array(repeating: [0.7, 0.7, -0.5, 1], count: 60).flatMap { $0 }
                _ = LeadingEar.write(second: other, first: words, lock: lock, today: "", todaysWords: [])
                _ = LeadingEar.write(second: words, first: other, lock: lock, today: "", todaysWords: [])
                for index in words.indices {
                    _ = LeadingEar.prepared([other, words], by: words, keeping: [index, (index + 2) % words.count])
                }
            }
        }
    }

    /// The first reader heard both codes. The second heard the separation
    /// between them but got one digit wrong. Only that digit should change.
    func testARepeatedCodeStaysOnBothSidesOfAWord() {
        XCTAssertEqual(written("use/0 3131 not 3134 here/6", by: "use three one three one 3131 here"),
                       "use 3131 not 3131 here")
        XCTAssertEqual(written("use/0 5674 or 5678 here/6", by: "use 5678 five six seven eight here"),
                       "use 5678 or 5678 here")
    }
}

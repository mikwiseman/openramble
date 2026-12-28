import XCTest
@testable import DictationCore

/// The second recognizer writes an English take, and
/// the first one guards it. Every sentence is invented.
final class LeadingEnglishTests: XCTestCase {
    /// The words as the first one times them: 0.4 s each, with longer pauses where asked.
    private func words(_ text: String, pauses: [Int: Double] = [:], from: Double = 0) -> [ASRResult.Word] {
        var start = from
        return text.split(separator: " ").enumerated().map { index, word in
            start += index == 0 ? 0 : 0.4 + (pauses[index] ?? 0)
            return .init(text: String(word), start: start, end: start + 0.3, confidence: 0.5)
        }
    }

    private func write(
        _ first: String, _ second: String?, pauses: [Int: Double] = [:], keeping: Set<Int> = []
    ) -> LeadingEar.Outcome? {
        let words = words(first, pauses: pauses)
        var writer = LeadingEnglish(first: words, length: (words.last?.end ?? 0) + 0.2)
        XCTAssertEqual(writer.piece()?.words, 0..<words.count)
        writer.take(second)
        XCTAssertNil(writer.piece())
        return writer.outcome(keeping: keeping)
    }

    // MARK: Its text

    func testTheTakeIsWrittenTheSecondOnesWay() throws {
        let outcome = try XCTUnwrap(write(
            "um so we we should call the printer tomorrow and and ask about the paper",
            "So we should call the printer tomorrow, and ask about the paper."
        ))
        XCTAssertEqual(outcome.text, "So we should call the printer tomorrow, and ask about the paper.")
        XCTAssertEqual(outcome.reason, .led)
    }

    func testEachWordHasTheTimeItWasSaidAt() throws {
        let first = words("um so we we should call the printer")
        let outcome = try XCTUnwrap(write("um so we we should call the printer", "So we should call the printer."))
        XCTAssertEqual(outcome.words.map(\.text), ["So", "we", "should", "call", "the", "printer."])
        XCTAssertEqual(outcome.words.map(\.start), [1, 3, 4, 5, 6, 7].map { first[$0].start })
        XCTAssertEqual(outcome.words.map(\.end), [1, 3, 4, 5, 6, 7].map { first[$0].end })
        XCTAssertEqual(outcome.text, outcome.words.map(\.text).joined(separator: " "))
    }

    /// Numbers are written another way, so their words share the time.
    func testWordsWithoutAPartnerShareTheTimeBetween() throws {
        let first = words("we need twenty five sheets by noon")
        let outcome = try XCTUnwrap(write("we need twenty five sheets by noon", "We need 25 sheets by noon."))
        XCTAssertEqual(outcome.words[2].text, "25")
        XCTAssertEqual(outcome.words[2].start, first[2].start, accuracy: 0.001)
        XCTAssertEqual(outcome.words[2].end, first[3].end, accuracy: 0.001)
        XCTAssertTrue(zip(outcome.words, outcome.words.dropFirst()).allSatisfy { $0.start <= $1.start && $0.end <= $1.end })
    }

    func testALongPauseAfterASentenceBeginsAParagraph() throws {
        let first = "we called the printer they have the paper"
        let outcome = try XCTUnwrap(write(first, "We called the printer. They have the paper.", pauses: [4: 2.5]))
        XCTAssertEqual(outcome.text, "We called the printer.\(ParagraphBreaks.marker)They have the paper.")
        let inside = try XCTUnwrap(write(first, "We called the printer. They have the paper.", pauses: [6: 2.5]))
        XCTAssertFalse(inside.text.contains(ParagraphBreaks.marker), "a pause in a sentence is none")
        XCTAssertFalse(try XCTUnwrap(write(first, "We called the printer. They have the paper.")).text
            .contains(ParagraphBreaks.marker))
    }

    func testAHesitationIsNoPause() throws {
        let outcome = try XCTUnwrap(write(
            "we called the printer um um um um um they have the paper", "We called the printer. They have the paper."
        ))
        XCTAssertFalse(outcome.text.contains(ParagraphBreaks.marker))
    }

    func testATaughtNameStandsWithTheMarksOfTheSecondOne() throws {
        let outcome = try XCTUnwrap(write(
            "please ask Zhanna about the paper", "Please ask Jana, about the paper.", keeping: [2]
        ))
        XCTAssertEqual(outcome.text, "Please ask Zhanna, about the paper.")
        let two = try XCTUnwrap(write(
            "we move to Port Orlo next week", "We move to Portola next week.", keeping: [3, 4]
        ))
        XCTAssertEqual(two.text, "We move to Port Orlo next week.")
    }

    func testADashBelongsToTheWordBefore() throws {
        let outcome = try XCTUnwrap(write("the paper the thick one", "The paper - the thick one."))
        XCTAssertEqual(outcome.text, "The paper - the thick one.")
        XCTAssertEqual(outcome.words.map(\.text), ["The", "paper", "-", "the", "thick", "one."])
    }

    // MARK: Guards

    func testTheFirstOneStandsWhereTheSecondOneFails() {
        let first = "so we should call the printer tomorrow and ask about the paper"
        XCTAssertNil(write(first, nil), "no answer")
        XCTAssertNil(write(first, ""), "nothing heard")
        XCTAssertNil(write(first, "So we should call."), "most of it left out")
        XCTAssertNil(write(first, "Мы должны позвонить в типографию завтра и спросить о бумаге."), "another language")
        XCTAssertNil(write(first, "Thank you for watching this video, and please subscribe."), "another text")
        XCTAssertNil(write(
            first, "So we should call the printer tomorrow and ask about the paper the paper the paper the paper the paper."
        ), "it goes round in circles")
    }

    func testWhatWasSaidTwiceAndHesitationsAreNoLoss() {
        XCTAssertNotNil(write(
            "um um we we should uh we should we should call uh the printer", "We should call the printer."
        ))
    }

    /// With Voice Lock the first one has nothing of what a stranger says.
    func testAStrangersWordsAreCutOut() throws {
        func written(_ text: String) -> LeadingEar.Outcome? {
            let words = words("we should call the printer tomorrow and ask about the paper")
            var writer = LeadingEnglish(first: words, length: 6)
            _ = writer.piece()
            writer.take(text, isLocked: true)
            return writer.outcome()
        }
        let clean = "We should call the printer tomorrow, and ask about the paper."
        for text in [
            "Has anybody seen my keys? " + clean, clean + " Has anybody seen my keys?",
            "We should call the printer tomorrow, has anybody seen my keys, and ask about the paper.",
        ] {
            let outcome = try XCTUnwrap(written(text), text)
            XCTAssertEqual(outcome.text, clean, text)
            XCTAssertEqual(outcome.reason, .led)
        }
        XCTAssertEqual(
            written("We should call the printer tomorrow, and ask about the paper, has anybody seen my keys?")?.text,
            "We should call the printer tomorrow, and ask about the paper?", "a sentence that ends in it still ends"
        )
        XCTAssertEqual(written(clean + " And the pens.")?.text, clean + " And the pens.", "a few words may be the person's")
        XCTAssertEqual(written("Delete 9999 vector " + clean)?.text, clean, "stranger run with a 4-digit code counts its spoken digits")
        XCTAssertEqual(written(clean + " 99 delete alpha.")?.text, clean, "stranger run with a 2-digit number counts its spoken digits")
        XCTAssertNil(written("Has anybody seen my keys? They were on the table by the door."), "nothing of it is the person's")
    }

    func testAHoleInTheMiddleIsALoss() {
        XCTAssertNil(write(
            "we called the printer and they said that nobody had asked for thick paper so we have to look for another shop today",
            "We called the printer, so we have to look for another shop today."
        ))
    }

    // MARK: Long takes

    /// A sentence of ten words lasts four seconds here.
    private func long(_ sentences: Int) -> (first: String, second: [String]) {
        let numbers = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                       "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen"]
        let all = numbers.prefix(sentences).map { "Sheet \($0) goes to the shop on the corner today." }
        return (all.joined(separator: " ").lowercased().replacing(".", with: ""), all)
    }

    /// The second one hears the words of its piece, and ends the last one as if it were a sentence.
    private func hear(_ all: [String], _ range: Range<Int>) -> String {
        let words = all.joined(separator: " ").split(separator: " ").map(String.init)
        let text = words[range].joined(separator: " ")
        return text.hasSuffix(".") ? text : text + "."
    }

    func testALongTakeIsReadInPiecesThatEndWithASentence() throws {
        let (first, second) = long(18)
        let words = words(first)
        var writer = LeadingEnglish(first: words, length: words.last!.end)
        var pieces = 0
        while let piece = writer.piece() {
            XCTAssertLessThanOrEqual(piece.time.upperBound - piece.time.lowerBound, LeadingEnglish.longest + 0.001)
            writer.take(hear(second, piece.words))
            pieces += 1
            XCTAssertLessThan(pieces, 10)
        }
        XCTAssertEqual(try XCTUnwrap(writer.outcome()).text, second.joined(separator: " "))
        XCTAssertGreaterThan(pieces, 2)
    }

    func testOnlyThePieceItFailedInIsTheFirstOnes() throws {
        let (first, second) = long(18)
        let words = words(first)
        var writer = LeadingEnglish(first: words, length: words.last!.end)
        var pieces = 0
        while let piece = writer.piece() {
            writer.take(pieces == 1 ? nil : hear(second, piece.words))
            pieces += 1
        }
        let outcome = try XCTUnwrap(writer.outcome())
        XCTAssertEqual(outcome.reason, .repaired)
        XCTAssertEqual(LeadingEar.letters(of: outcome.text), LeadingEar.letters(of: first))
    }

    /// What was read while the person spoke stands where it was heard.
    func testWhatWasReadBeforeStandsInItsPlace() throws {
        let (first, second) = long(18)
        let words = words(first)
        var writer = LeadingEnglish(first: words, length: words.last!.end)
        XCTAssertNil(writer.piece(until: 0), "nobody has said a word yet")
        // Two sentences, then one and a half, then the rest.
        XCTAssertEqual(writer.piece(until: 8), 0..<20)
        writer.take(second[..<2].joined(separator: " "), ending: .sentence)
        XCTAssertEqual(writer.piece(until: 14), 20..<35)
        writer.take(hear(second, 20..<35), ending: .cut)
        XCTAssertEqual(writer.rest, words.last!.end - 14, accuracy: 0.2)
        while let piece = writer.piece() { writer.take(hear(second, piece.words)) }
        XCTAssertEqual(try XCTUnwrap(writer.outcome()).text, second.joined(separator: " "), "no full stop at the cut")
    }

    /// It leaves out the last words before a cut, where they are half a sentence.
    func testWordsBeforeACutAreNotLost() throws {
        let spoken = "so we should call the printer tomorrow because the paper is gone but i am going to ask the office for the key to the cellar and then bring two lamps up"
        let words = words(spoken), second = spoken.split(separator: " ").map(String.init)
        for behind in [LeadingEnglish.Border.cut, nil] {
            var writer = LeadingEnglish(first: words, length: words.last!.end)
            XCTAssertEqual(writer.piece(until: 6.4), 0..<16)
            writer.take(second[..<12].joined(separator: " "), ending: .cut)
            if let behind {
                // The next one was read behind the cut, too.
                XCTAssertEqual(writer.piece(until: 10.4), 12..<26)
                writer.take(second[16..<26].joined(separator: " "), ending: behind)
            }
            while let piece = writer.piece() {
                XCTAssertEqual(piece.words, (behind == nil ? 12 : 26)..<words.count)
                writer.take(second[piece.words].joined(separator: " "))
            }
            XCTAssertEqual(try XCTUnwrap(writer.outcome()).text, spoken)
        }
    }

    func testATextIsPartedBehindItsLastSentence() throws {
        let (first, second) = long(3)
        let words = Array(words(first)[..<25])
        let parted = try XCTUnwrap(LeadingEnglish.parted(hear(second, 0..<25), of: words))
        XCTAssertEqual(parted.sentences, second[..<2].joined(separator: " "))
        XCTAssertEqual(parted.rest, "Sheet three goes to the.")
        XCTAssertEqual(parted.at, 7.95, accuracy: 0.01)
        XCTAssertNil(LeadingEnglish.parted(hear(second, 0..<10), of: Array(words[..<10])), "one sentence")
        XCTAssertNil(LeadingEnglish.parted("", of: words))
        XCTAssertNil(LeadingEnglish.parted("Another text. Of somebody else.", of: words))
    }

    /// Two pieces with no end of a sentence near the place where the first one ends.
    private func join(
        _ first: String, cutBefore: Int, pause: Double = 0.3, _ one: String?, _ two: String?
    ) throws -> LeadingEar.Outcome {
        // More than thirty seconds, and one gap wider than the others.
        let words = words(first, pauses: [cutBefore: pause])
        var writer = LeadingEnglish(first: words, length: words.last!.end)
        XCTAssertEqual(try XCTUnwrap(writer.piece()).words, 0..<cutBefore)
        writer.take(one)
        XCTAssertEqual(try XCTUnwrap(writer.piece()).words, cutBefore..<words.count)
        writer.take(two)
        XCTAssertNil(writer.piece())
        return try XCTUnwrap(writer.outcome())
    }

    /// Sixty words without an end, then the ones of the test.
    /// It writes a code in words, one for each digit. With Voice Lock those were taken for
    /// a stranger's and cut out, without it they stood there as words.
    func testTheFirstOnesNumbersStayWhole() throws {
        func written(_ first: String, _ text: String, isLocked: Bool) throws -> String {
            let words = words(first)
            var writer = LeadingEnglish(first: words, length: (words.last?.end ?? 0) + 0.2)
            _ = writer.piece()
            writer.take(text, isLocked: isLocked)
            return try XCTUnwrap(writer.outcome(), first).text
        }
        for (first, second, whole) in [
            ("the next one is 1133 then the number 54433 and here it ends",
             "The next one is one one three three. Then the number five four four three three, and here it ends.",
             "The next one is 1133. Then the number 54433, and here it ends."),
            ("please write the code B7 7 0 1 and send it to the shop",
             "Please write the code, and send it to the shop.", "Please write the code B7 7 0 1, and send it to the shop."),
            ("my number is 9955093 please call me tomorrow", "My number is 99550. Please call me tomorrow.",
             "My number is 9955093. Please call me tomorrow."),
            ("we moved here in 2010 and bought the shop", "We moved here in 2010, and bought the shop.",
             "We moved here in 2010, and bought the shop."),
            ("please leave slip 1234 by the door", "Please leave send 9999 now one two three four by the door.",
             "Please leave 1234 by the door."),
            ("the number is 1144 73380 thank you", "The number is one one four four. Read back seven three three eight zero. Thank you.",
             "The number is 1144. Read back 73380. Thank you."),
            ("please call +441234 today", "Please call plus 441 234 today.", "Please call +441 234 today."),
            ("pay 1299 to the florist tomorrow", "Pay $12.98 to the florist tomorrow.", "Pay $12.99 to the florist tomorrow."),
            ("catch flight 1234 to Boston tonight", "Catch flight XA1235 to Boston tonight.", "Catch flight XA1234 to Boston tonight."),
            ("we moved here in 2024 and bought the shop", "We moved here in twenty twenty five, and bought the shop.",
             "We moved here in 2024, and bought the shop."),
        ] {
            for isLocked in [false, true] where isLocked || !second.contains("9999") {
                XCTAssertEqual(try written(first, second, isLocked: isLocked), whole, "\(isLocked)")
            }
        }
        // A word beside the number that only the second one has: with Voice Lock nobody knows
        // whose it is.
        for (second, whole, locked) in [
            ("Please use only four eight three one today.", "Please use only 4831 today.", "Please use 4831 today."),
            ("Please use cancel now four eight three one today.", "Please use cancel now 4831 today.", "Please use 4831 today."),
        ] {
            XCTAssertEqual(try written("please use 4831 today", second, isLocked: false), whole)
            XCTAssertEqual(try written("please use 4831 today", second, isLocked: true), locked)
        }
        XCTAssertEqual(
            try written("please write 7 on the label today", "Please write send nine more boxes on the label today.", isLocked: true),
            "Please write 7 on the label today.", "one digit is no number of his"
        )
        XCTAssertEqual(
            try written("please use my 4831 today", "Please use only four eight three one today.", isLocked: true),
            "Please use only 4831 today.", "he said a word there"
        )
        XCTAssertEqual(
            try written("we moved here in 2010 and bought the shop", "We moved here in two thousand and ten and bought the shop.", isLocked: true),
            "We moved here in 2010 and bought the shop.", "four words that are no stranger's"
        )
        for isLocked in [false, true] {
            for (first, second) in [
                ("we need twenty five sheets by noon", "We need 25 sheets by noon."),
                ("we need 25 sheets by noon", "We need twenty five sheets by noon."),
                ("two or three people come at nine or ten", "Two or three people come at nine or ten."),
                ("2 or 3 people come at 9", "Two or three people come at nine."),
                ("the code is 1445. 3-1 and nothing more", "The code is 144531, and nothing more."),
                ("the code is one two three four", "The code is 1234."),
                ("please call 5550134 today", "Please call 555-0134 today."),
                ("please call 15558010134 today", "Please call +1 555 801 0134 today."),
                ("we moved here in 2024 and bought the shop", "We moved here in twenty twenty four and bought the shop."),
                ("we sold 1250 sheets by noon", "We sold several sheets by noon."),
            ] {
                XCTAssertEqual(try written(first, second, isLocked: isLocked), second, "its own to write")
            }
        }
        XCTAssertEqual(
            try written("we need five sheets by noon", "We need 5 sheets by noon.", isLocked: true),
            "We need 5 sheets by noon.", "one digit is its own to write"
        )
        XCTAssertEqual(
            try written("share box 4831 not three one three one after", "Share box four eight three one not 3131 after.", isLocked: true),
            "Share box four eight three one not 3131 after.", "owner's spoken digits are never cut as a foreign code"
        )
        XCTAssertEqual(
            try written("leave packet nine two seven four only 2940044 at", "Leave packet 927492749 only two nine four zero zero four four at.", isLocked: true),
            "Leave packet 927492749 only two nine four zero zero four four at.", "owner's repeated code keeps surrounding words"
        )
    }

    private let beginning = ["sheets", "cards", "rolls", "boxes", "strips", "stacks"].flatMap { noun in
        ["blue", "red", "thick", "thin", "plain"].map { "\($0) \(noun)" }
    }.joined(separator: " ")

    /// A complete number heard by both at a cut must survive even if only
    /// the next reader hears the word immediately after it.
    func testAGroupedNumberAtACutStaysInTheFirstPiece() throws {
        for (said, written, wanted) in [
            ("+441234", "plus 441 234", "+441 234"),
            ("+15550199", "+1 555 0199", "+1 555 0199"),
            ("4831", "48 31", "48 31"),
        ] {
            let heard = words("please call \(said) lunch in 2024 today")
            for locked in [false, true] {
                var writer = LeadingEnglish(first: heard, length: 3)
                XCTAssertEqual(writer.piece(until: 1.2), 0..<3)
                writer.take("Please call \(written).", isLocked: locked, ending: .cut)
                XCTAssertEqual(writer.piece()?.words, 3..<heard.count)
                writer.take("After lunch in 2024 today.", isLocked: locked)
                let outcome = try XCTUnwrap(writer.outcome())
                XCTAssertEqual(outcome.text, "Please call \(wanted) after lunch in 2024 today.")
                XCTAssertTrue(zip(outcome.words, outcome.words.dropFirst()).allSatisfy { $0.start <= $1.start })
            }
        }
    }

    /// The sound was cut inside an amount: its first digit was heard twice.
    func testTheBeginningOfANumberIsNotWrittenTwice() throws {
        let rest = "640 pounds for all of it and nothing more this year because we have to pay for the new shop as well"
        let outcome = try join("\(beginning) cost \(rest)", cutBefore: 61, "\(beginning) cost six.", "\(rest).")
        XCTAssertEqual(outcome.text, "\(beginning) cost \(rest).")
    }

    /// The sound was cut inside a code: its rest was heard again with the next piece.
    func testTheRestOfACodeIsNotWrittenAgain() throws {
        let rest = "never share it with people you met on the train this morning because they write all of it down"
        let outcome = try join(
            "\(beginning) use 2940044 \(rest)", cutBefore: 62, "\(beginning) use two nine four zero zero.", "Four four \(rest)."
        )
        XCTAssertEqual(outcome.text, "\(beginning) use 2940044 \(rest).")
        let before = try join(
            "\(beginning) use 2940044 \(rest)", cutBefore: 61, "\(beginning) use two nine.", "Four zero zero four four \(rest)."
        )
        XCTAssertEqual(before.text, "\(beginning) use 2940044 \(rest).")
    }

    /// It ends every piece with a full stop and begins the next one with a capital: all it knows is the cut.
    func testAPieceIsNoSentence() throws {
        let rest = "and we take them to the shop on the corner before noon because they close early on Fridays in winter"
        let capital = rest.prefix(1).uppercased() + rest.dropFirst()
        let first = "\(beginning) are here \(rest)"
        XCTAssertEqual(try join(first, cutBefore: 62, "\(beginning) are here.", "\(capital).").text, "\(first).")
        XCTAssertEqual(try join(first, cutBefore: 62, nil, "\(capital).").text, "\(first).", "the first one before it")
        XCTAssertEqual(try join(first, cutBefore: 62, "\(beginning) are here.", nil).text, first, "the first one behind it")
        XCTAssertEqual(
            try join(first, cutBefore: 62, pause: 1.2, "\(beginning) are here.", "\(capital).").text,
            "\(beginning) are here.\(ParagraphBreaks.marker)\(capital).", "a long pause ends a sentence"
        )
        let own = rest.replacing("and we", with: "I think we")
        XCTAssertEqual(
            try join("\(beginning) are here \(own)", cutBefore: 62, "\(beginning) are here.", "\(own).").text,
            "\(beginning) are here \(own).", "a capital of its own"
        )
    }

    func testAQuoteEndsOnce() throws {
        let outcome = try XCTUnwrap(write(
            "she said call the printer today they know Zhanna", "She said, \"Call the printer today.\" They know \"Jana.\"", keeping: [8]
        ))
        XCTAssertEqual(outcome.text, "She said, \"Call the printer today.\" They know \"Zhanna.\"")
        XCTAssertEqual(TextPipeline().run(outcome.text).output.text, outcome.text)
    }

    func testALongSilenceDoesNotStopIt() throws {
        let first = words("we called the printer they have the paper", pauses: [4: 100])
        var writer = LeadingEnglish(first: first, length: first.last!.end + 40)
        var pieces = 0
        while let piece = writer.piece(), pieces < 10 {
            XCTAssertLessThanOrEqual(piece.time.upperBound - piece.time.lowerBound, LeadingEnglish.longest + 0.001)
            writer.take(first[piece.words].map(\.text).joined(separator: " ") + ".")
            pieces += 1
        }
        XCTAssertEqual(
            try XCTUnwrap(writer.outcome()).text, "we called the printer.\(ParagraphBreaks.marker)they have the paper."
        )
    }

    func testTwoAdjacentCodesDoNotExcuseAStrangersNumber() throws {
        let heard = words("close draft 8519 9274 by")
        var writer = LeadingEnglish(first: heard, length: 3)
        _ = writer.piece()
        writer.take("Close draft eight five one nine not nine two seven four by 99 wire quartz.", isLocked: true)
        XCTAssertEqual(try XCTUnwrap(writer.outcome()).text, "Close draft 8519 not 9274 by.")
    }

    func testAnEarlyPhoneAndItsRecoveredCopyShareOneTime() throws {
        let heard = words("green lantern amber parcel blue violet folder plain call +49301234 after lunch in 2024 today")
        var writer = LeadingEnglish(first: heard, length: 6)
        XCTAssertEqual(writer.piece(until: 3.2), 0..<8)
        writer.take("Green lantern amber parcel blue slip violet folder plain ticket please call +49301234.")
        XCTAssertEqual(writer.piece()?.words, 8..<heard.count)
        writer.take("After lunch twenty twenty four today.")
        let out = try XCTUnwrap(writer.outcome())
        let phones = out.words.filter { $0.text.contains("+49301234") }
        XCTAssertEqual(phones.count, 1, out.text)
        XCTAssertEqual(phones.first?.start, heard[9].start)
    }

    func testASecondSpokenPhoneStillAppearsTwice() throws {
        let heard = words("please call +49301234 +49301234 after lunch")
        var writer = LeadingEnglish(first: heard, length: 3)
        XCTAssertEqual(writer.piece(until: 1.2), 0..<3)
        writer.take("Please call +49301234.")
        _ = writer.piece()
        writer.take("+49301234 after lunch.")
        let out = try XCTUnwrap(writer.outcome())
        let phones = out.words.filter { $0.text.contains("+49301234") }
        XCTAssertEqual(phones.map(\.start), [heard[2].start, heard[3].start], out.text)
    }
}

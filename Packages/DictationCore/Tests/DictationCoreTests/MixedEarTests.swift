import XCTest
@testable import DictationCore

/// A take in English and Russian: where the languages are, what is read again,
/// and what is written. The numbers were chosen outside the app on recorded
/// takes. Every sentence here is invented.
final class MixedEarTests: XCTestCase {
    /// A word every half second, 0.4 seconds long.
    private func say(_ text: String, from start: Double = 0) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map {
            let begin = start + Double($0) * 0.5
            return .init(text: String($1), start: begin, end: begin + 0.4, confidence: 0.9)
        }
    }

    /// The Lock's rows of so many seconds with a voice, but for the quiet ones.
    private func lock(_ seconds: Double, quiet: [ClosedRange<Double>] = []) -> [Float] {
        (0..<Int(seconds / 0.08)).flatMap { row in
            quiet.contains { $0.contains((Double(row) + 0.5) * 0.08) } ? [Float(0.7), 0.7, -3, 0] : [0.7, 0.7, -0.5, 1]
        }
    }

    private func languages(_ ear: MixedEar) -> [SecondEar.Language?] { ear.stretches.map(\.language) }

    // MARK: Whether

    func testBorrowedWordsAreNoSecondLanguage() {
        XCTAssertFalse(MixedEar.isMixed(say("мы купим билеты")))
        XCTAssertFalse(MixedEar.isMixed(say("we will buy the tickets")))
        XCTAssertFalse(MixedEar.isMixed(say("открой pull request и посмотри")))
        XCTAssertFalse(MixedEar.isMixed(say("we will buy билеты tomorrow morning")), "one word tells nothing")
        XCTAssertTrue(MixedEar.isMixed(say("мы купим билеты and then we go home")))
        XCTAssertTrue(MixedEar.isMixed(say("we go home а потом купим билеты")))
        XCTAssertFalse(MixedEar.isMixed([]))
    }

    /// The first one spells English in Russian letters, the Russian one doesn't.
    func testTheRussianOnesLettersCount() {
        let first = say("мы купим билеты энд зен ви гоу хоум")
        XCTAssertFalse(MixedEar.isMixed(first))
        let ear = MixedEar(first: first, second: say("мы купим билеты and then we go home"), lock: lock(4), length: 4)
        XCTAssertTrue(ear.isMixed)
        XCTAssertEqual(languages(ear), [.russian, .english])
        // One word alone may be a slip.
        let slip = MixedEar(first: say("мы купим билеты"), second: say("мы buy билеты"), lock: lock(2), length: 2)
        XCTAssertEqual(languages(slip), [.russian])
    }

    // MARK: Where

    func testTheBorderIsInTheQuiet() throws {
        let first = say("мы купим билеты") + say("and then we go home", from: 2.4)
        let ear = MixedEar(first: first, second: [], lock: lock(5, quiet: [1.4...2.4]), length: 5)
        let stretches = ear.stretches
        XCTAssertEqual(stretches.map(\.language), [.russian, .english])
        XCTAssertEqual(stretches[0].time.upperBound, 1.92, accuracy: 0.05)
        XCTAssertEqual(stretches[1].time, stretches[0].time.upperBound..<5)
        XCTAssertEqual(stretches[0].read.upperBound, stretches[0].time.upperBound + 0.15, accuracy: 0.001)
        XCTAssertEqual(stretches[1].read.lowerBound, stretches[1].time.lowerBound - 0.15, accuracy: 0.001)
        XCTAssertEqual(stretches[1].read.upperBound, 5)
        XCTAssertEqual(stretches.flatMap(\.first), first, "every word is in one stretch")
        // Without the Lock's numbers the middle has to do.
        let blind = MixedEar(first: first, second: [], lock: [], length: 5)
        XCTAssertEqual(blind.stretches[0].time.upperBound, 1.9, accuracy: 0.001)
        XCTAssertEqual(blind.holes, [])
    }

    func testSpeechWithoutWordsIsReadOnce() {
        let first = say("мы купим билеты")
        var ear = MixedEar(first: first, second: [], lock: lock(6, quiet: [5...6]), length: 6)
        XCTAssertFalse(ear.isMixed)
        let holes = ear.holes
        XCTAssertEqual(holes.count, 1)
        XCTAssertEqual(holes[0].lowerBound, 1.42, accuracy: 0.001)
        XCTAssertEqual(holes[0].upperBound, 6)
        XCTAssertEqual(ear.lost, holes, "3.3 seconds are more than a word")
        XCTAssertEqual(MixedEar(first: first, second: [], lock: lock(4), length: 4).lost, [])
        var one = ear
        one.fill([say("home", from: 2)])
        XCTAssertFalse(one.isMixed, "one word tells nothing")
        ear.fill([say("and then we go home", from: 2)])
        XCTAssertEqual(languages(ear), [.russian, .english])
        XCTAssertEqual(ear.stretches[1].known, [])
        XCTAssertEqual(MixedEar.english(of: ear.stretches), "and then we go home")
        // Silence is no hole.
        XCTAssertEqual(MixedEar(first: first, second: [], lock: lock(6, quiet: [1.4...6]), length: 6).holes, [])
    }

    func testRussianIsReadAgainOnlyWhereWordsAreMissing() {
        let first = say("мы купим билеты and then we go home")
        let whole = MixedEar(first: first, second: say("мы купим билеты and zen"), lock: lock(4), length: 4)
        XCTAssertEqual(whole.stretches.map(\.needsReading), [false, true])
        let half = MixedEar(first: first, second: say("мы купим"), lock: lock(4), length: 4)
        XCTAssertEqual(half.stretches.map(\.needsReading), [true, true])
    }

    // MARK: What is written

    func testEachStretchIsWhatItsHelperWrote() {
        let first = say("мы купим белеты and zen we go home")
        let stretches = MixedEar(first: first, second: say("мы купим билеты"), lock: lock(4), length: 4).stretches
        let english = MixedEar.timed("And then we go home.", like: stretches[1].first, in: stretches[1].time)
        let written = MixedEar.write(stretches, read: [nil, english], first: first, keeping: [])
        XCTAssertEqual(written.map(\.text).joined(separator: " "), "мы купим билеты and then we go home.")
        XCTAssertEqual(written.map(\.start), [0, 0.5, 1, 1.5, 1.9, 2.5, 3, 3.5])
        // Nobody answered: the words that are known stand.
        let alone = MixedEar.write(stretches, read: [nil, []], first: first, keeping: [])
        XCTAssertEqual(alone.map(\.text).joined(separator: " "), "мы купим билеты and zen we go home")
    }

    /// A stretch read alone ends in a full stop, and the sentence goes on.
    func testNoSentenceEndsWhereSomebodyHeardItGoOn() {
        let first = say("and zen we go home если купим билеты")
        let stretches = MixedEar(first: first, second: say("a b c d e если купим билеты"), lock: lock(4), length: 4).stretches
        let english = MixedEar.timed("And then we go house.", like: stretches[0].first, in: stretches[0].time)
        let written = MixedEar.write(stretches, read: [english, nil], first: first, keeping: [])
        XCTAssertEqual(written.map(\.text).joined(separator: " "), "And then we go house если купим билеты")
    }

    func testWhatIsBorrowedOrTaughtStays() {
        let first = say("давай открой Figma и покажи макет and tell them thanks a lot")
        let stretches = MixedEar(first: first, second: [], lock: lock(6), length: 6).stretches
        XCTAssertEqual(stretches.map(\.language), [.russian, .english])
        XCTAssertEqual(MixedEar.standing([8], in: first, stretches), [2, 8])
        let read = say("давай открой фигму и покажи макет")
        let written = MixedEar.write(
            stretches, read: [read, nil], first: first, keeping: MixedEar.standing([], in: first, stretches)
        )
        XCTAssertEqual(written.map(\.text).joined(separator: " "), "давай открой Figma и покажи макет and tell them thanks a lot")
        // Three in a row where Russian is spoken are the first one's mistake.
        let wrong = say("мы see the picture купим билеты")
        let russian = MixedEar(first: wrong, second: say("мы все это купим купим билеты"), lock: lock(3), length: 3).stretches
        XCTAssertEqual(russian.map(\.language), [.russian])
        XCTAssertEqual(MixedEar.standing([], in: wrong, russian), [])
    }

    func testWordsWithoutTimesShareTheirPlace() {
        let words = MixedEar.timed("one two three four", like: say("one four", from: 1), in: 1..<3)
        XCTAssertEqual(words.map(\.text), ["one", "two", "three", "four"])
        XCTAssertEqual(words[0].start, 1)
        XCTAssertEqual(words[1].start, 1.4, accuracy: 0.001)
        XCTAssertEqual(words[2].end, 1.5, accuracy: 0.001)
        XCTAssertEqual(words[3].start, 1.5)
        let alone = MixedEar.timed("one two", like: [], in: 1..<3)
        XCTAssertEqual(alone.map(\.start), [1, 2])
        XCTAssertEqual(MixedEar.timed(" ", like: say("one"), in: 0..<1), [])
    }

    /// Word timestamps can extend slightly past the sample-derived audio length
    /// (e.g. TDT 80 ms frame rounding or a noisy helper), or contain non-finite
    /// values. Stretches and holes must stay clamped inside 0...length instead
    /// of trapping on an inverted range.
    func testWordTimestampsPastLengthDoNotTrap() {
        let first = say("мы купим билеты", from: 1.5) + say("and then we go home", from: 3.0)
        // Both sides of the language border exceed `length` (2.0 s), e.g. from rounded frame timings
        let ear = MixedEar(first: first, second: [], lock: lock(2), length: 2.0)
        XCTAssertTrue(ear.isMixed)
        let stretches = ear.stretches
        XCTAssertFalse(stretches.isEmpty)
        for stretch in stretches {
            XCTAssertLessThanOrEqual(stretch.time.lowerBound, stretch.time.upperBound)
            XCTAssertLessThanOrEqual(stretch.read.lowerBound, stretch.read.upperBound)
            XCTAssertGreaterThanOrEqual(stretch.read.lowerBound, 0)
            XCTAssertLessThanOrEqual(stretch.read.upperBound, 2.0)
        }
        // Non-finite word timestamps right on a language border must also not trap
        let bad: [ASRResult.Word] = [
            .init(text: "мы", start: 0.0, end: 0.4, confidence: 0.9),
            .init(text: "купим", start: 0.5, end: .infinity, confidence: 0.9),
            .init(text: "and", start: .nan, end: 1.5, confidence: 0.9),
            .init(text: "then", start: 1.5, end: 2.0, confidence: 0.9),
            .init(text: "home", start: 2.0, end: 2.5, confidence: 0.9),
        ]
        let badEar = MixedEar(first: bad, second: [], lock: lock(2), length: 2.0)
        _ = badEar.holes
        _ = badEar.stretches
    }

    func testDialledSignsRespectSignsAmountsAndParagraphsOnEitherSide() {
        for (said, written) in [
            ("+4930.1234", "49301234"),
            ("+49301234%", "49301234"),
            ("+49301234", "-49301234"),
            ("+49301234", ".49301234"),
            ("+49301234", "4930\n1234"),
            ("+49301234", "plus\n49301234"),
            ("+49301234", "4930. 1234"),
        ] {
            let first = say("read \(said) today"), text = "Read \(written) today."
            XCTAssertEqual(LeadingEnglish.keepingDialledSigns(in: text, of: first, length: 3), text)
        }
    }

    func testDialledSignsKeepSurroundingTextAndNeverTurnAnAmountIntoAPhone() {
        let first = say("please call +49301234 today")
        for (text, wanted) in [
            ("Please call\n4930 1234 today.", "Please call\n+4930 1234 today."),
            ("Please call plus  4930 1234 today.", "Please call +4930 1234 today."),
            ("Please call +  49301234 today.", "Please call +  49301234 today."),
            ("Please call $49301234 today.", "Please call $49301234 today."),
            ("Please call 49301234% today.", "Please call 49301234% today."),
            ("Please call #49301234 today.", "Please call #49301234 today."),
            ("Please call 4930 1234 today.\n\nSecond  line.", "Please call +4930 1234 today.\n\nSecond  line."),
        ] {
            XCTAssertEqual(LeadingEnglish.keepingDialledSigns(in: text, of: first, length: 3), wanted)
        }
    }

    func testEnglishStretchKeepsTheSignOfADialledNumber() {
        let first = say("please call +49301234 after lunch", from: 1)
        for (written, wanted) in [
            ("Please call 49301234 after lunch.", "Please call +49301234 after lunch."),
            ("Please call plus 4930 1234 after lunch.", "Please call +4930 1234 after lunch."),
            ("Please call four nine three zero one two three four after lunch.", "Please call +49301234 after lunch."),
            ("Please call +49 301234 after lunch.", "Please call +49 301234 after lunch."),
            ("Please call + 49301234 after lunch.", "Please call + 49301234 after lunch."),
            ("Please call 493012.34 after lunch.", "Please call 493012.34 after lunch."),
            ("Please call ZX49301234 after lunch.", "Please call ZX49301234 after lunch."),
            ("Please call 1234 after lunch.", "Please call 1234 after lunch."),
            ("Please call after lunch.", "Please call after lunch."),
        ] {
            let timed = MixedEar.timed(written, like: first, in: 1..<4)
            XCTAssertEqual(timed.map(\.text).joined(separator: " "), wanted)
            XCTAssertTrue(zip(timed, timed.dropFirst()).allSatisfy { $0.end <= $1.start })
        }
        let noSign = say("please call 49301234 after lunch")
        let other = "Please call 4930 1234 after lunch."
        XCTAssertEqual(MixedEar.timed(other, like: noSign, in: 0..<3).map(\.text).joined(separator: " "), other)
    }

    /// Two of three readers outvote a gap: when the plain English helper drops a word
    /// that both Voice 5.1 and the Russian helper heard at the same time, it stays.
    func testAgreedWordDroppedByEnglishHelperStays() {
        let first = say("привези пару коробок сегодня bring narrow report for")
        let second = say("привези пару коробок сегодня bring narrow") + say("for", from: 3.5)
        let stretches = MixedEar(first: first, second: second, lock: lock(4.5), length: 4.5).stretches
        let english = MixedEar.timed("Bring report for.", like: stretches[1].first, in: stretches[1].time)
        let written = MixedEar.write(stretches, read: [nil, english], first: first, keeping: [])
        XCTAssertEqual(written.map(\.text).joined(separator: " "), "привези пару коробок сегодня bring narrow report for.")
        // Spelled digits ("one two three four") must not fuzzy-match short words ("on") and duplicate the code.
        let spelledFirst = say("нет коробок под call ledger 8519 or 1234 on")
        let spelledStretches = MixedEar(first: spelledFirst, second: spelledFirst, lock: lock(5), length: 5).stretches
        let spelledEn = MixedEar.timed(
            "Call ledger eight five one nine or one two three four.",
            like: spelledStretches[1].first, in: spelledStretches[1].time
        )
        let spelledOut = MixedEar.write(spelledStretches, read: [nil, spelledEn], first: spelledFirst, keeping: [])
        XCTAssertEqual(
            spelledOut.map(\.text).joined(separator: " "),
            "нет коробок под call ledger eight five one nine or one two three four."
        )
    }

    /// A word whose timing shifted across a language border stays once, in its own stretch.
    func testBoundaryWordShiftedAcrossStretchIsNotDuplicated() {
        let first = say("оставь бланк сегодня call early after folder") + say("держи синий 8519", from: 4.5)
        let second = say("оставь бланк сегодня") + say("early after", from: 2.0)
            + [.init(text: "folder", start: 4.38, end: 4.46, confidence: 0.92)]
            + say("держи синий 8519", from: 4.5)
        let stretches = MixedEar(first: first, second: second, lock: lock(6.5, quiet: [4.32...4.40]), length: 6.5).stretches
        let written = MixedEar.write(stretches, read: Array(repeating: nil, count: stretches.count), first: first, keeping: [])
        XCTAssertEqual(written.map(\.text).joined(separator: " "), "оставь бланк сегодня call early after folder держи синий 8519")
    }

    func testTheSameWordOnOppositeSidesOfAPauseIsNotAnEcho() {
        let left = say("начинаем go"), right = say("go ahead today", from: 4)
        let first = [left[0]] + right
        let stretches: [MixedEar.Stretch] = [
            .init(language: .russian, time: 0..<2, read: 0..<2, first: [left[0]], second: left, found: []),
            .init(language: .english, time: 2..<6, read: 2..<6, first: right, second: [], found: [])
        ]
        let result = MixedEar.write(stretches, read: [left, right], first: first, keeping: [])
        XCTAssertEqual(result.map(\.text), ["начинаем", "go", "go", "ahead", "today"])
    }
}

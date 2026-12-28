import XCTest
@testable import DictationCore

/// The leading ear: the second recognizer's words stand, and the first one,
/// which knows the person best, says whether they speak and fills the holes.
///
/// The numbers were chosen outside the app on recorded takes. Every sentence
/// here is invented.
final class LeadingEarTests: XCTestCase {
    /// The loudest fifth of the voiced moments decides, in the measure of the rule
    /// for the Lock in English: 25 of 100 strangers' moments, louder than the rest.
    func testSomebodyLouderThanThePersonIsHeardOverThem() {
        func lock(strangers: Float, share: Int, isVoiced: Float = 1) -> [Float] {
            (0..<100).flatMap { $0 % 100 < share ? [0, 0, strangers, isVoiced] : [0.6, 0.6, -1, 1] as [Float] }
        }
        XCTAssertTrue(LeadingEar.isDrownedOut(lock(strangers: -0.5, share: 25)))
        XCTAssertFalse(LeadingEar.isDrownedOut(lock(strangers: -1.5, share: 25)), "softer than the person")
        XCTAssertFalse(LeadingEar.isDrownedOut(lock(strangers: -0.5, share: 4)), "for a moment")
        XCTAssertFalse(LeadingEar.isDrownedOut(lock(strangers: -0.5, share: 25, isVoiced: 0)), "noise is nobody")
        XCTAssertFalse(LeadingEar.isDrownedOut([]))
    }

    private let whole = "сначала мы купим билеты потом поедем на вокзал"

    /// A word every half second, 0.4 seconds long.
    private func say(_ text: String, from start: Double = 0, sure: Double? = 0.95) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map {
            let begin = start + Double($0) * 0.5
            return .init(text: String($1), start: begin, end: begin + 0.4, confidence: sure)
        }
    }

    /// So many rows of the Lock's numbers in a noisy place.
    private func voice(_ likeness: Float, rows: Int = 60) -> [Float] {
        (0..<rows).flatMap { _ in [likeness, likeness, -0.5, 1] }
    }

    /// The person's voice in a place where the pauses are silent.
    private var quietRoom: [Float] {
        (0..<60).flatMap { $0.isMultiple(of: 2) ? [Float(0.7), 0.7, 0, 1] : [0.7, 0.7, -2, 0] }
    }

    private func write(
        _ second: [ASRResult.Word], _ first: [ASRResult.Word], _ lock: [Float], today: String = "сегодняшний текст"
    ) -> LeadingEar.Outcome {
        LeadingEar.write(second: second, first: first, lock: lock, today: today, todaysWords: say(today))
    }

    func testWhereTheFirstOneHearsNobodyNothingIsWritten() {
        let outcome = write(say("чужой разговор рядом"), [], voice(0.7))
        XCTAssertEqual(outcome.text, "")
        XCTAssertEqual(outcome.reason, .silence)
    }

    func testWhereTheSecondOneHearsNothingThePersonsWordsStay() {
        XCTAssertEqual(write([], say(whole), voice(0.3)).text, whole)
        let stranger = write([], say(whole), voice(0.05))
        XCTAssertEqual(stranger.text, "")
        XCTAssertEqual(stranger.reason, .stranger)
    }

    func testInNoiseTheSecondOneLeads() {
        let outcome = write(say("мы идём на выставку"), say("мы идём на высадку"), voice(0.7))
        XCTAssertEqual(outcome.text, "мы идём на выставку")
        XCTAssertEqual(outcome.reason, .led)
    }

    func testAQuietPlaceKeepsTodaysText() {
        let today = "Мы идём на высадку."
        let outcome = write(say("мы идём на выставку"), say("мы идём на высадку"), quietRoom, today: today)
        XCTAssertEqual(outcome.text, today)
        XCTAssertEqual(outcome.words, say(today))
        XCTAssertEqual(outcome.reason, .quiet)
        // Another sentence altogether is no other spelling of it.
        XCTAssertEqual(write(say("мы идём на выставку"), say("да"), quietRoom, today: "да").reason, .led)
    }

    func testAHoleIsFilledInItsPlace() {
        let words = say(whole)
        let outcome = write(Array(words[..<2] + words[6...]), words, voice(0.7))
        XCTAssertEqual(outcome.text, whole)
        XCTAssertEqual(outcome.words, words)
        XCTAssertEqual(outcome.reason, .repaired)
    }

    func testAHoleStaysWhereSomebodyElseSpeaks() {
        let words = say(whole)
        // From the third word to the sixth: 1.0 to 2.9 seconds.
        let lock = voice(0.7, rows: 10) + voice(0.2, rows: 28) + voice(0.7, rows: 22)
        XCTAssertEqual(write(Array(words[..<2] + words[6...]), words, lock).text, "сначала мы на вокзал")
    }

    func testAHoleStaysWhereTheFirstOneIsUnsure() {
        let words = say(whole, sure: 0.7)
        XCTAssertEqual(write(Array(words[..<2] + words[6...]), words, voice(0.7)).text, "сначала мы на вокзал")
    }

    // MARK: A number is never shortened

    /// The second one has one digit of a code and leaves the others out. That one
    /// alone kept the whole number of the first one from counting as a hole.
    func testANumberTheSecondOneShortensStaysWhole() {
        func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: 0.6)
        }
        for code in ["4471820", "447-18-20", "8A4471820"] {
            let first = [word("код", 0, 0.4), word(code, 0.5, 2.9), word("дальше", 3, 3.4)]
            let outcome = write([word("код", 0, 0.4), word("0", 2.7, 2.9), word("дальше", 3, 3.4)], first, voice(0.7))
            XCTAssertEqual(outcome.text, "код \(code) дальше")
            XCTAssertEqual(outcome.reason, .repaired)
            // Not one digit was heard by the second one.
            XCTAssertEqual(write([first[0], first[2]], first, voice(0.7)).text, "код \(code) дальше")
        }
    }

    func testDigitsSaidAsWordsStayWholeToo() {
        let first = say("индекс ноль ноль девять восемь девять дальше", sure: 0.5)
        XCTAssertEqual(write([first[0], first[3], first[6]], first, voice(0.7)).text, "индекс ноль ноль девять восемь девять дальше")
    }

    /// Of a short number nothing is exchanged, and a long one doesn't lose to a part of it.
    func testANumberTheSecondOneHasAsLongIsItsOwn() {
        let first = [ASRResult.Word(text: "447", start: 0.5, end: 1.9, confidence: 0.9)]
        XCTAssertEqual(write(say("4 4 2", from: 0.4), first, voice(0.7)).text, "4 4 2")
        XCTAssertEqual(write(say("4472", from: 0.6), first, voice(0.7)).text, "4472")
        XCTAssertEqual(write(say("четыреста сорок семь", from: 0.4), first, voice(0.7)).text,
                       "четыреста сорок семь", "the same number in words")
    }

    /// The second one guesses in a long row of digits.
    func testACodeIsTheFirstOnesUnlessItHasHardlyHeardIt() {
        func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: 0.6)
        }
        let code = [word("код", 0, 0.4), word("4887666", 0.5, 3.4), word("потом", 3.5, 3.9)]
        XCTAssertEqual(write([code[0], word("48876766.", 0.4, 3.6), code[2]], code, voice(0.7)).text, "код 4887666. потом")
        // The words beside it are no part of it, though they reach into its time, and the
        // second one has a long pause in it.
        let near = [word("код", 0, 0.6), word("4", 0.6, 0.9), word("9", 3, 3.2), word("потом", 3.3, 3.9)]
        XCTAssertEqual(write(near, code, voice(0.7)).text, "код 4887666 потом")
        let part = [word("код", 0, 0.4), word("49", 0.5, 1), word("сайдов", 1.2, 2.4)]
        XCTAssertEqual(write([code[0], word("488766.", 0.5, 2.5)], part, voice(0.7)).text, "код 488766.")
    }

    /// Only digits are exchanged for digits: every word of the second one stays.
    func testNoWordBesideANumberIsLost() {
        func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: 0.95)
        }
        func quick(_ text: String) -> [ASRResult.Word] {
            text.split(separator: " ").enumerated().map { word(String($1), 0.4 * Double($0), 0.4 * Double($0) + 0.3) }
        }
        let take = word("бери", 0, 0.3), both = [take, word("1234", 0.4, 0.7), word("5678", 1.2, 1.5)]
        XCTAssertEqual(write(quick("бери 1234 не 5678"), both, voice(0.7)).text, "бери 1234 не 5678")
        XCTAssertEqual(write(quick("бери 1234 не 5679"), both, voice(0.7)).text, "бери 1234 не 5678")
        XCTAssertEqual(write(quick("бери только 4182"), [take, word("4182", 0.4, 1.1)], voice(0.7)).text, "бери только 4182")
        XCTAssertEqual(write(quick("привези пару коробок"), quick("привези 12 коробок"), voice(0.7)).text, "привези пару коробок")
        // The two heard the year at different times.
        let year = [word("за", 0, 0.3), word("2024", 0.4, 0.7), word("год", 1.2, 1.5)]
        XCTAssertEqual(write([year[0], word("2024", 0.8, 1.1), year[2]], year, voice(0.7)).text, "за 2024 год")
    }

    /// Digits right behind the person's number, and where the two have no word in common.
    func testAStrangersNumberIsLookedAtByItself() {
        func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: 0.95)
        }
        let first = [word("код", 0, 0.3), word("1234", 0.4, 1.6), word("99", 2, 2.3)]
        for end in [1.6, 2.1, 2.2] {
            XCTAssertEqual(
                write([first[0], word("1234", 0.4, end)], first, voice(0.7, rows: 23) + voice(0.01, rows: 30)).text, "код 1234"
            )
        }
        XCTAssertEqual(
            write([word("готово", 0.1, 0.5)], [word("9274", 1.6, 2.3)], voice(0.7, rows: 14) + voice(0.02, rows: 30)).text, "готово"
        )
        // Nor does the number bring in the word beside it.
        XCTAssertEqual(
            write([word("готово", 0.1, 0.5)], [word("пароль", 1.3, 1.55), word("9274", 1.6, 2.3)],
                  voice(0.7, rows: 13) + voice(0.02, rows: 30)).text, "готово"
        )
    }

    /// One digit is no code, and what somebody else says is not the person's.
    func testOneDigitAndSomebodyElsesNumberAreNotPutBack() {
        let one = say("купим два билета")
        XCTAssertEqual(write([one[0], one[2]], one.map { .init(text: $0.text, start: $0.start, end: $0.end, confidence: 0.5) },
                             voice(0.7)).text, "купим билета")
        let first = say("код четыре четыре семь один потом поедем домой")
        let lock = voice(0.7, rows: 5) + voice(0.1, rows: 26) + voice(0.7, rows: 29)
        XCTAssertEqual(write([first[0]] + first[5...], first, lock).text, "код потом поедем домой")
    }

    /// Half a code looks like a whole one, so nothing of it is written, and that is counted.
    func testALongNumberThatIsNotWrittenIsCounted() {
        func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: 0.95)
        }
        let first = [word("код", 0, 0.3), word("1234", 0.4, 0.7), word("56", 0.8, 1.1)]
        let covered = write([first[0], word("готов", 0.8, 1.1)], first, voice(0.7))
        XCTAssertEqual(covered.text, "код готов")
        XCTAssertEqual(covered.numbersLeftOut, 1)
        for second in [first, [first[0]], [first[0], word("123456", 2, 2.5)], [first[0], word("77", 0.5, 1)]] {
            XCTAssertEqual(write(second, first, voice(0.7)).numbersLeftOut, 0)
        }
        // Somebody else's is not missing.
        let strange = write([word("готово", 0.1, 0.5)], [word("9274", 1.6, 2.3)], voice(0.7, rows: 14) + voice(0.02, rows: 30))
        XCTAssertEqual([strange.text, "\(strange.numbersLeftOut)"], ["готово", "0"])
    }

    /// What the second one left out is judged as it was heard, with the number in it.
    func testANumberInAHoleCountsForIt() {
        func word(_ text: String, _ start: Double, _ end: Double, _ sure: Double = 0.95) -> ASRResult.Word {
            .init(text: text, start: start, end: end, confidence: sure)
        }
        let strange = [
            word("готово", 0, 0.3), word("добавь", 0.4, 1.1), word("отчёт", 1.2, 1.65), word("отмена", 2, 2.3), word("9274", 2.4, 3.6),
        ]
        XCTAssertEqual(write([strange[0]], strange, voice(0.7, rows: 23) + voice(0.01, rows: 52)).text, "готово")
        let own = [strange[0], word("пароль", 0.6, 1, 0.7), word("9274", 1.2, 1.6)]
        XCTAssertEqual(write([own[0]], own, voice(0.7)).text, "готово пароль 9274")
    }

    func testLatinLettersForRussianWordsAreNotTaken() {
        XCTAssertEqual(write(say("snachala my kupim bilety"), say("сначала мы купим билеты"), voice(0.7)).reason, .filled)
        XCTAssertEqual(write(say("сначала откроем Zoom"), say("сначала откроем зум"), voice(0.7)).text, "сначала откроем Zoom")
    }

    /// Without the Lock's numbers nobody is a stranger, and no take may be lost.
    func testWithoutTheLockTodaysTextStays() {
        let outcome = write([], say(whole), [], today: whole)
        XCTAssertEqual(outcome.text, whole)
        XCTAssertEqual(outcome.reason, .unlocked)
    }

    func testALongPauseIsNotRead() {
        let first = say("купим билеты") + say("потом поедем", from: 4)
        let pieces = LeadingEar.pieces(of: first, length: 6)
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(pieces[0].lowerBound, 0)
        XCTAssertEqual(pieces[0].upperBound, 1.3, accuracy: 1e-9)
        XCTAssertEqual(pieces[1].lowerBound, 3.6, accuracy: 1e-9)
        XCTAssertEqual(pieces[1].upperBound, 6)
    }

    func testAShortPauseAndTheEndsAreRead() {
        XCTAssertEqual(LeadingEar.pieces(of: say("купим билеты", from: 5), length: 20), [0..<20])
        XCTAssertEqual(LeadingEar.pieces(of: say("купим") + say("билеты", from: 1.8), length: 3), [0..<3])
        XCTAssertEqual(LeadingEar.pieces(of: [], length: 3), [0..<3])
    }

    // MARK: What the person's own things need

    private func texts(_ words: [ASRResult.Word]) -> String { words.map(\.text).joined(separator: " ") }

    func testOnePieceWithNothingToKeepIsLeftAlone() {
        let second = say("Мы идём на выставку.")
        XCTAssertEqual(LeadingEar.prepared([second], by: say("мы идём на высадку"), keeping: []), second)
        XCTAssertEqual(LeadingEar.prepared([[], second, []], by: [], keeping: []), second)
    }

    /// The person paused inside a sentence. The second one ends each piece.
    func testAPauseInsideASentenceEndsNone() {
        let pieces = [say("Мы купим билеты."), say("Потом поедем.", from: 4)]
        func prepared(_ first: [ASRResult.Word]) -> String {
            texts(LeadingEar.prepared(pieces, by: first, keeping: []))
        }
        XCTAssertEqual(
            prepared(say("Мы купим билеты") + say("потом поедем.", from: 4)), "Мы купим билеты потом поедем."
        )
        XCTAssertEqual(
            prepared(say("Мы купим билеты,") + say("потом поедем.", from: 4)), "Мы купим билеты, потом поедем."
        )
        // A name keeps its capital, and a sentence that did end stays ended.
        XCTAssertEqual(
            prepared(say("Мы купим билеты") + say("Потом поедем.", from: 4)), "Мы купим билеты Потом поедем."
        )
        XCTAssertEqual(
            prepared(say("Мы купим билеты.") + say("Потом поедем.", from: 4)), "Мы купим билеты. Потом поедем."
        )
        // The first one hears another word there, or one more, so it can't tell.
        XCTAssertEqual(
            prepared(say("Мы купим билеты") + say("зато поедем.", from: 4)), "Мы купим билеты. Потом поедем."
        )
        XCTAssertEqual(
            prepared(say("Мы купим билеты а") + say("потом поедем.", from: 4)), "Мы купим билеты. Потом поедем."
        )
    }

    func testATaughtNameStandsWhereTheSecondOneWritesWhatItHears() {
        let first = say("Напиши Квазимодову сегодня")
        let second = say("Напиши к вазе сегодня.")
        XCTAssertEqual(texts(LeadingEar.prepared([second], by: first, keeping: [])), "Напиши к вазе сегодня.")
        // "к вазе" lies where the name and "сегодня" were said; "сегодня" is its own pair.
        let times = [first[0], .init(text: "Квазимодову", start: 0.5, end: 1.4, confidence: 0.9),
                     .init(text: "сегодня", start: 1.5, end: 1.9, confidence: 0.9)]
        let words = LeadingEar.prepared([second], by: times, keeping: [1])
        XCTAssertEqual(texts(words), "Напиши Квазимодову сегодня.")
        XCTAssertEqual(words[1], times[1])
    }

    func testAWordBothHaveKeepsTheMarkOfTheSecondOne() {
        let words = LeadingEar.prepared([say("Напиши Анне, потом мне.")], by: say("напиши Анне потом мне"), keeping: [1])
        XCTAssertEqual(texts(words), "Напиши Анне, потом мне.")
    }

    /// Where the second one has nothing at all, it is the rule for holes that
    /// asks whose voice it is.
    func testATaughtNameNobodyElseHeardIsNotPutIn() {
        let first = say(whole)
        let second = Array(first[..<2] + first[6...])
        XCTAssertEqual(LeadingEar.prepared([second], by: first, keeping: [3]), second)
    }

    func testAPieceIsNoLongerThanTheSecondOneMayRead() {
        // Forty seconds without a long pause; the widest gap of 10 to 20 is at 14.
        var words = (0..<40).map { ASRResult.Word(text: "да", start: Double($0), end: Double($0) + 0.8) }
        words[13] = .init(text: "да", start: 13, end: 13.4)
        let pieces = LeadingEar.pieces(of: words, length: 40, longest: 20)
        XCTAssertEqual(pieces.first, 0..<13.7)
        XCTAssertEqual(pieces.last?.upperBound, 40)
        XCTAssertTrue(pieces.allSatisfy { $0.upperBound - $0.lowerBound <= 20 })
        XCTAssertTrue(zip(pieces, pieces.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        XCTAssertEqual(LeadingEar.pieces(of: words, length: 40, longest: 40), LeadingEar.pieces(of: words, length: 40))
        // A take without words has no gap to cut in.
        XCTAssertEqual(LeadingEar.pieces(of: [], length: 50, longest: 20), [0..<20, 20..<40, 40..<50])
    }

    func testTheRuleIsForRussianWords() {
        XCTAssertTrue(LeadingEar.isFor(say("открой наш release")))
        XCTAssertFalse(LeadingEar.isFor(say("open our новый release")))
        XCTAssertFalse(LeadingEar.isFor(say("— …")))
        XCTAssertFalse(LeadingEar.isFor([]))
    }

    func testAQuietPlaceIsOneWhereThePausesAreSilent() {
        XCTAssertTrue(LeadingEar.isQuiet(quietRoom))
        XCTAssertFalse(LeadingEar.isQuiet(voice(0.7)))
    }

    func testSilentHelperRequiresStrangerSpeechAtEveryWord() {
        let heard = say("первый второй"), stranger = voice(0.02, rows: 6)
        let pause: [Float] = (0..<6).flatMap { _ -> [Float] in [0.02, 0.02, -0.5, 0] }
        XCTAssertTrue(LeadingEar.onlyStrangers(in: heard, lock: stranger + stranger))
        XCTAssertFalse(LeadingEar.onlyStrangers(in: heard, lock: stranger + pause))
        XCTAssertFalse(LeadingEar.onlyStrangers(in: heard, lock: stranger + voice(0.7, rows: 6)))
        XCTAssertFalse(LeadingEar.onlyStrangers(in: heard, lock: stranger))
        XCTAssertFalse(LeadingEar.onlyStrangers(in: [], lock: stranger))
    }

    /// A filled hole whose Voice 5.1 timestamp lies earlier than its left neighbour
    /// is clamped to monotonic output times.
    func testFilledHoleWordTimesStayMonotonic() {
        let first: [ASRResult.Word] = [
            .init(text: "первый", start: 0.54, end: 0.80, confidence: 0.95),
            .init(text: "пять", start: 0.89, end: 0.95, confidence: 0.95),
        ]
        let second: [ASRResult.Word] = [
            .init(text: "первый", start: 0.95, end: 1.20, confidence: 0.92),
            .init(text: "5678", start: 1.22, end: 1.47, confidence: 0.92),
        ]
        let outcome = write(second, first, voice(0.7, rows: 45))
        XCTAssertEqual(outcome.text, "первый пять 5678")
        for i in 1..<outcome.words.count {
            XCTAssertLessThanOrEqual(outcome.words[i - 1].start, outcome.words[i].start + 1e-9)
        }
    }

    /// Replacing the last fragment of a code must not take its time from
    /// the part before the intervening word.
    func testARepairedNumberDoesNotRunBackAcrossAWord() {
        let first: [ASRResult.Word] = [
            .init(text: "код", start: 0, end: 0.3, confidence: 0.95),
            .init(text: "88132", start: 0.4, end: 1.3, confidence: 0.95),
            .init(text: "готов", start: 1.4, end: 1.7, confidence: 0.95)
        ]
        let second: [ASRResult.Word] = [
            first[0],
            .init(text: "8", start: 0.4, end: 0.6, confidence: 0.95),
            .init(text: "даже", start: 0.7, end: 0.9, confidence: 0.95),
            .init(text: "81.", start: 1, end: 1.3, confidence: 0.95),
            first[2]
        ]
        let outcome = write(second, first, voice(0.7, rows: 28))
        XCTAssertEqual(outcome.text, "код даже 88132. готов")
        let times = outcome.words.map(\.start)
        XCTAssertEqual(times, times.sorted())
    }
}

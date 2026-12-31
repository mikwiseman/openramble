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

    // MARK: Whether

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

    // MARK: What is written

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

    func testHoleRecoveredWordsStayWhenStretchReaderIsUnavailable() {
        let first = say("мы купим билеты", from: 0)
        var ear = MixedEar(first: first, second: [], lock: lock(5), length: 5)
        XCTAssertFalse(ear.holes.isEmpty)
        ear.fill([say("and then we go home", from: 2.0)])
        let stretches = ear.stretches
        XCTAssertEqual(stretches.map(\.language), [.russian, .english])
        let written = MixedEar.write(stretches, read: [nil, nil], first: first, keeping: [])
        XCTAssertEqual(written.map(\.text).joined(separator: " "), "мы купим билеты and then we go home")
    }
}

import XCTest
@testable import DictationCore

final class EnglishEyesRuleTests: XCTestCase {
    typealias Rule = EnglishEyesRule

    func testWhoseWordsStand() {
        let loop = String(repeating: "all ", count: 12)
        let fast = (1...81).map(String.init).joined(separator: " ")
        let rows: [(Rule.Belief, String, String?, Rule.Choice)] = [
            (.believed, "I can hear you", nil, .eyes),
            (.believed, "I can hear you", "", .eyes),
            // Two have to say that he is silent.
            (.believed, "", nil, .today),
            (.believed, "...", "", .silent),
            (.unsure, "", "", .silent),
            (.believed, "", "the owner spoke", .lips),
            (.unsure, "", "the owner spoke", .today),
            // A mouth nobody is sure of never writes.
            (.unsure, "I can hear you", "the owner spoke", .today),
            // Not silence, and not a text either.
            (.believed, loop, "", .today),
            (.believed, fast, "", .today),
            (.believed, loop, "the owner spoke", .lips),
            (.believed, fast, loop, .today)
        ]
        for (i, row) in rows.enumerated() {
            XCTAssertEqual(Rule.choose(row.0, eyes: row.1, lips: row.2, seconds: 10), row.3, "row \(i)")
        }
    }

    func testAMouthIsHisSomebodyElsesOrNobodyCanTell() {
        XCTAssertEqual(Rule.belief(0.95, border: 0.95), .believed)
        XCTAssertEqual(Rule.belief(0.94, border: 0.95), .unsure)
        // The guard has no speech of his to compare.
        XCTAssertEqual(Rule.belief(0, border: 0.95), .unsure)
        XCTAssertEqual(Rule.belief(-0.5, border: 0.95), .unsure)
        XCTAssertEqual(Rule.belief(-0.51, border: 0.95), .refused)
    }

    func testRateIsOptInForTheExistingLockedReader() async {
        let fast = "I can hear the sound and I can hear the room"
        var leading = LeadingEnglishSource(voice: { _ in
            .init(mark: [1], lock: (0..<20).flatMap { _ in [0.1, 0.1, 1, 1] })
        }, hearAhead: { _, _ in }) { _, _, person in
            XCTAssertNotNil(person)
            return fast
        }
        let sound = Array(repeating: Float(1), count: 16_000)
        let before = await leading.reading(of: sound, recorded: sound, knowing: "the room")
        XCTAssertEqual(before.text, fast)
        leading.reads = EnglishHelperReads()
        let filtered = await leading.reading(of: sound, recorded: sound, knowing: "the room")
        XCTAssertNil(filtered.text)
    }

    func testSixteenOrSeventeenDifferentWordsNoLongerChangeWhoseReadingStands() {
        let words = (1...100).map(String.init)
        let eyes = words.joined(separator: " ")
        for missing in [16, 17] {
            let lips = words.dropLast(missing).joined(separator: " ")
            XCTAssertEqual(Rule.choose(.believed, eyes: eyes, lips: lips, seconds: 15), .eyes)
            XCTAssertEqual(Rule.choose(.unsure, eyes: eyes, lips: lips, seconds: 15), .today)
        }
    }

    func testRateUsesTheTakeLengthAndLoopsAreNotSilence() {
        let text = "one two three four five six seven eight"
        XCTAssertFalse(Rule.runaway(text, seconds: 1))
        XCTAssertTrue(Rule.runaway(text, seconds: 0.999))
        XCTAssertFalse(Rule.runaway("", seconds: 0))
        XCTAssertTrue(Rule.loops(String(repeating: "a b c ", count: 8)))
        XCTAssertTrue(Rule.loops(String(repeating: "well um er uh ", count: 6)))
        XCTAssertFalse(Rule.loops(String(repeating: "a b c ", count: 7)))
        XCTAssertFalse(Rule.loops("one two three four five one one one one six seven eight nine ten eleven"))
    }

    /// Slow enough to be said, and nobody says it: a model that lost its way writes the same sentence to the end.
    func testALongPhraseFiveTimesInARowIsALoop() {
        let start = "First we take the blue one and put it down there. "
        for phrase in ["And I will write on it. ", "and then we go on to ", "so now I am going to show you how to do it "] {
            XCTAssertTrue(Rule.loops(start + String(repeating: phrase, count: 5)), phrase)
            XCTAssertTrue(Rule.loops(start + String(repeating: phrase, count: 5) + start + start), phrase)
            XCTAssertFalse(Rule.loops(start + String(repeating: phrase, count: 4)), "people do say things four times")
            XCTAssertFalse(Rule.says(start + String(repeating: phrase, count: 5), seconds: 60), phrase)
        }
    }

    func testAShortSentenceFiveTimesInARowIsALoopToo() {
        XCTAssertTrue(Rule.loops(String(repeating: "I will do it. ", count: 5)))
        XCTAssertTrue(Rule.loops("Well then " + String(repeating: "please close the door ", count: 5)))
        XCTAssertFalse(Rule.loops(String(repeating: "I will do it. ", count: 4)), "people do say things four times")
    }

    func testOnlyATakeWithACameraIsHeldToWhatAnybodyCanSay() async {
        let fast = "I can hear the sound and I can hear the room"
        let source = LeadingEnglishSource { _, _ in fast }
        let sound = Array(repeating: Float(1), count: 16_000)
        let without = await source.reading(of: sound, recorded: sound, knowing: "the room")
        XCTAssertEqual(without.text, fast)
        var seen = source
        seen.reads = EnglishHelperReads()
        let with = await seen.reading(of: sound, recorded: sound, knowing: "the room")
        XCTAssertNil(with.text)
    }
}

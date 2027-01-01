@testable import DictationCore
import XCTest

/// The English model that hears a whisper and sees its lips at once, asked where its two other readings disagree.
final class SeeingEarTests: XCTestCase {
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ one: String) { lock.withLock { all.append(one) } }
        var said: [String] { lock.withLock { all } }
    }

    private static let sight = LipSight(rows: [0.5, 1, 1.5, 2], seen: [1, 1])

    private func dictated(
        first: String = "", second: String = "send the blue file to the man", own: String?, lips: String = "send a new pile today",
        seeing answer: String?, sight: LipSight? = sight, isKnown: Bool = true, gap: Double = 0, isLong: Bool = false,
        left: [Duration] = [], samples: Int = 64_000
    ) async -> (said: LipListeners.Said?, asked: [String]) {
        let asked = Asked(), times = Times(left)
        var listeners = LipListeners(
            judge: { sentences, _ in
                asked.add("vote")
                return sentences.map { .init(chances: $0.split(separator: " ").map { _ in -0.1 } + [-0.1], written: $0) }
            },
            follow: own.map { own in { @Sendable _, _ in own } }, likeness: { _ in [0.4] }
        )
        listeners.seeing = { english, seen, _ in
            asked.add("\(english)|\(seen.rows.count)|\(seen.seen.count)")
            return answer
        }
        let mouth = KnownMouth()
        if isKnown {
            _ = mouth.mayCount(lips: "see you tomorrow", locked: "see you tomorrow", english: "", likeness: 0.4)
            mouth.accept(.forAWhile)
        }
        let look = LipLook(mouth: mouth, read: {
            let chances: @Sendable ([String]) async -> [[Double]]? = { sentences in
                sentences.map { Array(repeating: $0 == lips ? -0.1 : -4, count: $0.split(separator: " ").count + 1) }
            }
            var reading = isLong
                ? LipReading(parts: [.init(sentence: lips, end: 14, chances: chances)], sureness: -0.1)
                : LipReading(sentence: lips, sureness: -0.1, chances: chances)
            reading.sight = { sight }
            reading.gap = gap
            return reading
        }, left: { times.next() })
        let said = await listeners.sentence(
            first: first, second: second, isAlone: false, isProven: false, look: look, in: [Float](repeating: 0.1, count: samples)
        )
        return (said, asked.said)
    }

    /// What is left each time somebody looks at the clock. The last one stays.
    private final class Times: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Duration]
        init(_ all: [Duration]) { self.all = all }
        func next() -> Duration? { lock.withLock { all.count > 1 ? all.removeFirst() : all.first } }
    }

    func testItsSentenceIsWrittenWhereTheTwoReadingsDisagree() async {
        let (said, asked) = await dictated(own: "end a new while tour day", seeing: "Send a new file today.")
        XCTAssertEqual(said?.text, "Send a new file today.")
        XCTAssertEqual(asked, ["send the blue file to the man|4|2"], "and nobody votes any more")
        XCTAssertNotNil(said?.lips)
    }

    /// At most one word in four apart: then the readings heard the person, and Ramble's own sentence stays.
    func testNobodyAsksItWhereTheyNearlyAgree() async {
        let (_, asked) = await dictated(own: "send the blue pile to the man", seeing: "Something else.")
        XCTAssertEqual(asked, ["vote"])
    }

    func testWithoutAnAnswerTheyVoteAsBefore() async {
        for answer in [nil, "", " "] {
            let (said, asked) = await dictated(own: "end a new while tour day", seeing: answer)
            XCTAssertEqual(asked.last, "vote")
            XCTAssertNotNil(said?.text)
        }
        // So many words fit into no four seconds.
        let endless = (1...90).map { "word\($0)" }.joined(separator: " ")
        let (said, asked) = await dictated(own: "end a new while tour day", seeing: endless)
        XCTAssertEqual(asked.last, "vote")
        XCTAssertNotEqual(said?.text, endless)
    }

    /// A stranger's lips lead it as far astray as the vote.
    func testAMouthThatNobodyKnowsHasNoSay() async {
        let (said, asked) = await dictated(own: "end a new while tour day", lips: "we went home by train", seeing: "Send a new file today.", isKnown: false)
        XCTAssertEqual(asked, [])
        XCTAssertNotEqual(said?.text, "Send a new file today.")
    }

    /// It was never tried on a film of more than 12 seconds, nor without a reading that follows the voice.
    func testItIsOnlyAskedWhereItWasCounted() async {
        let long = await dictated(own: "end a new while tour day", seeing: "No.", isLong: true, samples: 240_000)
        XCTAssertFalse(long.asked.contains { $0.contains("|") })
        let unled = await dictated(own: nil, seeing: "No.")
        XCTAssertFalse(unled.asked.contains { $0.contains("|") })
        let blind = await dictated(own: "end a new while tour day", seeing: "No.", sight: nil)
        XCTAssertFalse(blind.asked.contains { $0.contains("|") })
    }

    /// It takes about as long as the reading before it did. On a slow Mac there is only time to vote.
    func testASlowMacVotes() async {
        // Before the reading, after it, and when the lips have answered.
        let slow = await dictated(own: "end a new while tour day", seeing: "No.", left: [.milliseconds(2_000), .milliseconds(1_200), .milliseconds(900)])
        XCTAssertEqual(slow.asked, ["vote"])
        let quick = await dictated(own: "end a new while tour day", seeing: "Yes, today.", left: [.milliseconds(2_000), .milliseconds(1_700), .milliseconds(900)])
        XCTAssertEqual(quick.said?.text, "Yes, today.")
        // With no time left, a zero-duration follow reading must still fall back to voting.
        let outOfTime = await dictated(own: "end a new while tour day", seeing: "No.", left: [.zero, .zero, .zero])
        XCTAssertEqual(outOfTime.asked, ["vote"])
        let overdue = await dictated(own: "end a new while tour day", seeing: "No.", left: [.milliseconds(100), .milliseconds(100), .milliseconds(-50)])
        XCTAssertEqual(overdue.asked, ["vote"])
    }

    /// The camera woke up late, and the sentence is only the end of what was heard.
    func testHalfASentenceDoesNotWin() async {
        let (said, _) = await dictated(
            first: "send the blue file to the man", second: "send a glue pile to them and", own: "send the blue file to the man today please",
            seeing: "to the man", gap: 1
        )
        XCTAssertNotEqual(said?.text, "to the man")
    }

    /// The model hears step 5 with picture 10 and 11, so both have to begin at the same moment.
    func testTheMouthIsLaidBesideTheSound() throws {
        let film = LipSight(rows: [1, 10, 2, 20, 3, 30, 4, 40], seen: [1, 1, 0, 1])
        XCTAssertEqual(film.beside(soundLasting: 0.16, startingLate: 0.01), film)
        XCTAssertEqual(film.beside(soundLasting: 0.2, startingLate: 0.08), LipSight(rows: [0, 0, 0, 0, 1, 10, 2, 20, 3, 30], seen: [0, 0, 1, 1, 0]))
        XCTAssertEqual(film.beside(soundLasting: 0.16, startingLate: -0.08), LipSight(rows: [3, 30, 4, 40, 0, 0, 0, 0], seen: [0, 1, 0, 0]))
        XCTAssertEqual(film.beside(soundLasting: 0.08, startingLate: 9), LipSight(rows: [0, 0, 0, 0], seen: [0, 0]))
        XCTAssertEqual(film.beside(soundLasting: 0.08, startingLate: -9), LipSight(rows: [0, 0, 0, 0], seen: [0, 0]))
        XCTAssertNil(LipSight(rows: [1, 2, 3], seen: [1, 1]).beside(soundLasting: 1, startingLate: 0))
        XCTAssertNil(LipSight(rows: [], seen: []).beside(soundLasting: 1, startingLate: 0))
    }
}

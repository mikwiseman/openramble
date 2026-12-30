import XCTest
@testable import DictationCore

/// The second recognizer listens for the person alone and writes his English.
/// Every sentence is invented.
final class TaughtEnglishTests: XCTestCase {
    private let printer = "we should call the printer tomorrow and ask about the paper"

    /// Three steps with a voice, and one without, which says nothing, for as often as asked.
    private func voice(_ likeness: Float, voiced: Float = 1, times: Int = 5) -> LeadingEarSource.Voice {
        .init(mark: [1], lock: (0..<times).flatMap { _ in [
            likeness - 0.1, likeness + 0.1, 0, voiced, likeness, likeness, 0, 2 * voiced, 1, 1, 0, 0, likeness, likeness, 0, voiced,
        ] })
    }

    private func words(_ text: String) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map {
            .init(text: String($1), start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3)
        }
    }

    private func first(_ text: String, isLocked: Bool = true) -> ASRResult {
        ASRResult(text: text, words: words(text), audioDuration: 8, processingDuration: 0, usedSpeakerConditioning: isLocked)
    }

    // MARK: The rule

    func testWhoseVoiceItIs() {
        XCTAssertEqual(TaughtEnglish.likeness(of: voice(0.5)) ?? 0, 0.5, accuracy: 1e-6)
        XCTAssertNil(TaughtEnglish.likeness(of: voice(0.5, voiced: 0)))
        XCTAssertNil(TaughtEnglish.likeness(of: .init(mark: [], lock: [])))
        XCTAssertTrue(TaughtEnglish.isSomebodyElses("", voice(0.29)))
        XCTAssertFalse(TaughtEnglish.isSomebodyElses(" . ", voice(0.31)))
        XCTAssertFalse(TaughtEnglish.isSomebodyElses("yes", voice(0.1)), "it heard him")
        // The loudest fifth: here the fifth step of five.
        func loudest(_ likeness: Float) -> LeadingEarSource.Voice {
            var lock: [Float] = []
            for step in 0..<25 {
                let isLoud = step % 5 == 4
                lock += [0, isLoud ? likeness : 0.9, isLoud ? 1 : 0, 1]
            }
            return LeadingEarSource.Voice(mark: [1], lock: lock)
        }
        XCTAssertTrue(TaughtEnglish.isStrangers(loudest(0.19)))
        XCTAssertFalse(TaughtEnglish.isStrangers(loudest(0.21)))
        XCTAssertFalse(TaughtEnglish.isStrangers(voice(0.1, times: 4)), "too short to say")
        XCTAssertTrue(TaughtEnglish.isUnsure(loudest(0.44)))
        XCTAssertFalse(TaughtEnglish.isUnsure(loudest(0.46)))
        XCTAssertFalse(TaughtEnglish.isUnsure(voice(0.1, times: 4)), "too short to say")
        XCTAssertFalse(TaughtEnglish.isFar("One two three four 5", from: "one, two, three, four, five"))
        XCTAssertTrue(TaughtEnglish.isFar("one two three 4 5", from: "one two three four five"))
        XCTAssertFalse(TaughtEnglish.isFar("anything", from: ""))
        XCTAssertTrue(TaughtEnglish.isNearer("one two three four 5", than: "one two 3 4 5", to: "one two three four five"))
        XCTAssertFalse(TaughtEnglish.isNearer("one two three 4 5", than: "one two 3 4 5", to: "one two three four five"))
        XCTAssertFalse(TaughtEnglish.isSomebodyElses("", voice(0.1, voiced: 0)), "nothing is known of the voice")
        XCTAssertFalse(TaughtEnglish.isSomebodyElses("", voice(0.1, times: 4)), "too short to say")
    }

    // MARK: Its text

    // MARK: At work

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var notes: [String] { lock.withLock { all } }
        func note(_ what: String) { lock.withLock { all.append(what) } }
    }

    private let heard = Heard()

    /// `text` is what it writes for the person, `free` what it writes without the
    /// lesson, and `loudest` how much the loudest voice of the recorded take is his.
    private func writing(
        _ text: String?, likeness: Float? = 0.6, loudest: Float = 0.1, free: String? = nil,
        samples: [Float], early: EarlyEnglish? = nil, door: LeadingEnglishSource.Door = .loudest
    ) -> EnglishWriting {
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = taught(text, likeness: likeness, loudest: loudest, free: free)
        source.leadingEnglish?.door = door
        return EnglishWriting(source, samples: samples, early: early) { samples.map { $0 / 2 } }
    }

    private func taught(
        _ text: String?, likeness: Float?, loudest: Float = 0.1, free: String? = nil
    ) -> LeadingEnglishSource {
        let known = likeness.map { voice($0) }, recorded = voice(loudest)
        // The numbers of the recorded take say nothing about the half cleaned one.
        @Sendable func whom(_ person: LeadingEnglishSource.Person?, in samples: [Float]) -> String {
            person == nil ? "everybody" : person == (samples[0] == 0.5 ? .known(recorded) : .unseen(mark: recorded.mark)) ? "him" : "?"
        }
        return LeadingEnglishSource(voice: { samples in
            samples[0] == 0.5 ? known.map { _ in recorded } : known
        }, hearAhead: { [heard] samples, person in
            heard.note("ahead \(samples.count) at \(samples[0]), for \(whom(person, in: samples))")
        }, read: { [heard] samples, _, person in
            heard.note("read \(samples.count) at \(samples[0]), for \(whom(person, in: samples))")
            return person == nil ? free : text
        })
    }

    private let samples = [Float](repeating: 0.5, count: 5 * 16_000)
    private let written = "We should call the printer tomorrow, and ask about the paper."

    func testOtherwiseOnlyWhereThatIsNearerToTheFirstOne() async {
        let other = "Has anybody seen where the bus to the station stops on a Sunday?"
        let once = ["read 80000 at 0.25, for everybody"], twice = once + ["read 80000 at 0.25, for him"]
        for (what, free, text, expected, notes) in [
            ("the two agree", written, other, Optional(written), once),
            ("a stranger's words, and he is heard with the lesson", "\(written) \(other)", written, written, twice),
            ("neither says what the first one heard", other, "Nobody has seen it.", nil, twice),
            ("the lesson leaves him out", "\(written) \(other)", "", written, twice),
        ] {
            let before = heard.notes.count
            let writing = writing(text, loudest: 0.4, free: free, samples: samples)
            writing.begin(first(printer))
            let answer = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(answer?.writer?.outcome()?.text, expected, what)
            XCTAssertEqual(Array(heard.notes.dropFirst(before)), notes, what)
        }
        // The Lock knows nobody: as without the lesson. And nobody waits for a second
        // reading where he is the loudest without a doubt, or where it takes too long.
        let long = [Float](repeating: 0.5, count: 13 * 16_000)
        for writing in [
            writing(written, likeness: nil, free: other, samples: samples),
            writing(written, loudest: 0.6, free: other, samples: samples),
            writing(written, loudest: 0.4, free: other, samples: long),
        ] {
            let before = heard.notes.count
            writing.begin(first(printer))
            _ = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(heard.notes.count, before + 1)
            XCTAssertTrue(heard.notes.last?.hasSuffix("for everybody") == true)
        }
    }

    /// The wide one asks once, for him or for everybody, and is not in use.
    func testTheWideDoorNeverReadsTwice() async {
        XCTAssertEqual(taught("", likeness: nil).door, .early)
        let other = "Has anybody seen where the bus to the station stops on a Sunday?"
        for (loudest, whom) in [(Float(0.1), "him"), (0.22, "him"), (0.6, "everybody")] {
            let before = heard.notes.count
            let writing = writing(written, loudest: loudest, free: other, samples: samples, door: .wide)
            writing.hearAhead()
            for _ in 0..<30_000 where heard.notes.count == before { try? await Task.sleep(for: .milliseconds(2)) }
            writing.begin(first(printer))
            let answer = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(answer?.writer?.outcome()?.text, whom == "him" ? written : nil)
            XCTAssertEqual(
                Array(heard.notes.dropFirst(before)), ["ahead 80000 at 0.25, for \(whom)", "read 80000 at 0.25, for \(whom)"]
            )
        }
    }

    /// Longer than twelve seconds, a take is never read twice after the key. A part of
    /// it read both ways while the person still spoke says which reading it needs.
    func testAPartReadBothWaysSavesTheReadingForEverybody() async {
        let other = "Has anybody seen where the bus to the station stops on a Sunday?"
        let sound = [Float](repeating: 0.5, count: 13 * 16_000)
        let words = first(printer).words.map {
            ASRResult.Word(text: $0.text, start: $0.start + 0.2, end: $0.end + 0.2, confidence: $0.confidence)
        }
        let said = ASRResult(text: printer, words: words, audioDuration: 13, processingDuration: 0, usedSpeakerConditioning: true)
        for (what, door, free, isCleaned, readings) in [
            ("strangers' words went in", LeadingEnglishSource.Door.early, "\(written) \(other)", true, ["him"]),
            ("it says what the first one heard", .early, written, true, ["everybody"]),
            ("no part was asked", .early, "\(written) \(other)", false, ["everybody"]),
            ("nobody asks the parts", .nearer, "\(written) \(other)", true, ["everybody"]),
            ("the first reading says enough", .nearer, written, true, ["everybody"]),
            ("not in use", .loudest, "\(written) \(other)", true, ["everybody"]),
        ] {
            let before = heard.notes.count
            var source = taught(written, likeness: 0.6, loudest: 0.6, free: free)
            source.door = door
            let early = EarlyEnglish(source, expectsEnglish: true) { _ in true }
            early.clean { $0.upperBound <= 10 * 16_000 && isCleaned ? .init(repeating: 0.25, count: $0.count) : nil }
            for second in 0..<13 { early.hear(Array(sound[(second * 16_000)..<((second + 1) * 16_000)])) }
            for _ in 0..<150 where early.asked == 0 { try? await Task.sleep(for: .milliseconds(2)) }
            XCTAssertEqual(early.asked > 0, door == .early && isCleaned, what)
            XCTAssertNil(early.prefersHim(), "the first one hasn't come so far")
            early.takeIsOver()

            let writing = writing(written, loudest: 0.6, free: free, samples: sound, early: early, door: door)
            writing.hearAhead()
            writing.begin(said)
            let answer = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(answer?.writer?.outcome()?.text, written, what)
            let notes = heard.notes.dropFirst(before).filter { $0.contains("208000 at 0.25") && $0.hasPrefix("read") }
            XCTAssertEqual(notes, readings.map { "read 208000 at 0.25, for \($0)" }, what)
        }
    }

    /// The cleaner didn't finish: the parts were half cleaned, and this isn't.
    func testThePartsSayNothingAboutTheRecordedTake() async {
        let voice = voice(0.6), forHim = MeasurementBox<Bool>()
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource(voice: { _ in voice }, hearAhead: { _, _ in }, read: { [written] samples, _, person in
            if samples.count > 6 * 16_000 { forHim.set(person != nil) }
            return person != nil ? written : "\(written) Has anybody seen where the bus to the station stops on a Sunday?"
        })
        source.leadingEnglish?.door = .early
        let early = EarlyEnglish(source.leadingEnglish!, expectsEnglish: true) { _ in true }
        early.clean { $0.upperBound <= 6 * 16_000 ? .init(repeating: 0.25, count: $0.count) : nil }
        let sound = [Float](repeating: 0.5, count: 13 * 16_000)
        early.hear(Array(sound.prefix(9 * 16_000)))
        early.hear(Array(sound.dropFirst(9 * 16_000)))
        for _ in 0..<30_000 where early.asked == 0 { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(early.asked, 1)
        early.takeIsOver()
        for mix in [[Float](repeating: 0.25, count: sound.count), nil] {
            let writing = EnglishWriting(source, samples: sound, early: early) { mix }
            writing.begin(first(printer))
            _ = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(forHim.get(), mix != nil)
        }
    }

    func testTheQuestionIsAskedOnTheWordsOfThatPart() {
        let end = 5 * 16_000, words = first(printer).words
        func asked(_ free: String, _ forHim: String?, _ words: [ASRResult.Word]) -> Bool? {
            TaughtEnglish.Trial(end: end, free: free, forHim: forHim).prefersHim(words)
        }
        XCTAssertEqual(asked("\(printer) and somebody else says a lot", printer, words), true)
        XCTAssertEqual(asked("\(printer) and somebody else says a lot", "Nobody has seen it.", words), false)
        XCTAssertEqual(asked("We should ask about the paper.", printer, words), false, "words went missing, none came in")
        XCTAssertEqual(asked("We should call the print er to morrow, and ask ab out the paper.", printer, words), false, "only written apart")
        XCTAssertEqual(asked(printer, printer, words), false)
        XCTAssertEqual(asked(printer, nil, words), false)
        XCTAssertNil(asked("We should", "We should", Array(words.prefix(3))), "too little to say anything")
        let late = words.map { ASRResult.Word(text: $0.text, start: $0.start + 9, end: $0.end + 9, confidence: 1) }
        XCTAssertNil(asked("We should", "We should", late), "said later")
    }

    func testTheWideDoorOpensWhereAnybodyElseIsHeard() {
        /// `count` steps with a voice, `theirs` of them another's, and silence after them.
        func take(_ count: Int, theirs: Int, near: Float = 0.24, wide: Float = 0.6, loudest: Float? = nil) -> LeadingEarSource.Voice {
            .init(mark: [], lock: (0..<count).flatMap { [$0 < theirs ? near : 0.6, wide, 0.5, 1] }
                + (0..<count).flatMap { _ in [Float(0), 0, 0, 0] } + (loudest.map { [0.6, $0, 1, 0] } ?? []))
        }
        for (what, take, isOpen) in [
            ("he alone", take(20, theirs: 0), false),
            ("a fifth is another's", take(20, theirs: 4), true),
            ("less than a fifth", take(20, theirs: 3), false),
            ("like him enough", take(20, theirs: 20, near: 0.25), false),
            ("a second at least", take(11, theirs: 11), false),
            ("he is hard to hear in the loudest fifth", take(20, theirs: 0, wide: 0.32), true),
            ("nobody has to speak in it", take(1, theirs: 0, wide: 0.6, loudest: 0), true),
        ] {
            XCTAssertEqual(TaughtEnglish.hearsOthers(take), isOpen, what)
        }
        XCTAssertFalse(TaughtEnglish.hearsOthers(.init(mark: [], lock: [])), "nothing is known")
    }

    /// A piece is written for everybody in it, whoever is the loudest there: the
    /// person's words went missing where two pieces meet.
    func testThePiecesOfALongTakeAreReadWithoutTheLesson() async throws {
        let text = (0..<60).map { "word\($0)" }.joined(separator: " ")
        let samples = [Float](repeating: 0.5, count: 25 * 16_000)
        let early = EarlyEnglish(taught("", likeness: 0.1, free: text)) { _ in true }
        early.hear(samples)
        for _ in 0..<30_000 where early.pieces.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(early.pieces.first?.text, text)

        let writing = writing("", likeness: 0.1, free: text, samples: samples, early: early)
        writing.begin(first(text))
        let written = await writing.finish(by: .now + .seconds(20))
        XCTAssertNotNil(written?.writer, "nobody is left out")
        XCTAssertTrue(heard.notes.allSatisfy { $0.hasSuffix("for everybody") }, "\(heard.notes)")
    }

    /// When the Lock clearly marks a stranger, even a one-word stranger tail triggers
    /// a locked pass, including when spoken digits collapse ("seven eight nine one" -> "7891").
    func testClearStrangerTriggersLockedPassForShortTail() async {
        let lock: [Float] = (
            [(20, [0.7, 0.7, 0.2, 1.0]),
             (5, [0.02, 0.02, 0.2, 1.0])] as [(Int, [Float])]
        ).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
        let voice = LeadingEarSource.Voice(mark: [1], lock: lock)
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource(
            voice: { _ in voice },
            hearAhead: { _, _ in },
            read: { _, _, person in
                person == nil
                    ? "Send table 1234 or 7891 for delete."
                    : "Send table 1234 or 7891 for."
            }
        )
        let writing = EnglishWriting(source, samples: samples, early: nil)
        writing.begin(first("send table 1234 or seven eight nine one for"))
        let answer = await writing.finish(by: .now + .seconds(20))
        XCTAssertEqual(answer?.writer?.outcome()?.text, "Send table 1234 or 7891 for.")
    }
}

extension TaughtEnglishTests {
}

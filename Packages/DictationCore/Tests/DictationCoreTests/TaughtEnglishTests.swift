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

    func testHowNearTwoTextsAre() {
        let five = ["One", "two,", "three", "four", "–", "five."]
        XCTAssertTrue(TaughtEnglish.isNear("one two six seven eight", to: five), "three of five is the border")
        XCTAssertFalse(TaughtEnglish.isNear("one six seven eight nine", to: five))
        XCTAssertFalse(TaughtEnglish.isNear("one two three four five a b c d e f g h", to: five))
        XCTAssertTrue(TaughtEnglish.isNear("anything", to: ["–"]), "the first one has no word to compare with")
        XCTAssertFalse(TaughtEnglish.isNear(" … ", to: five))
        XCTAssertTrue(TaughtEnglish.isNear("cafe\u{301} it's", to: ["Caf\u{e9}", "its"]), "marks are no letters")
    }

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

    private func write(_ second: String?, isTaught: Bool) -> String? {
        let words = words(printer)
        var writer = LeadingEnglish(first: words, length: 6)
        XCTAssertNotNil(writer.piece())
        writer.take(second, isLocked: true, isTaught: isTaught)
        return writer.outcome()?.text
    }

    /// Words only it has are his: the first one missed them.
    func testWhatItWritesStandsAsItIs() {
        let more = "We should call the printer tomorrow, and ask about the paper and also the blue folders."
        XCTAssertEqual(write(more, isTaught: true), more)
        XCTAssertEqual(write(more, isTaught: false), "We should call the printer tomorrow, and ask about the paper.")
        // Seven of the first one's words in a row are a hole without the lesson.
        let less = "We should call the paper."
        XCTAssertEqual(write(less, isTaught: true), less)
        XCTAssertNil(write(less, isTaught: false))
    }

    func testAnotherTextIsJudgedAsWithoutTheLesson() {
        let other = "Has anybody seen where the bus to the station stops on a Sunday?"
        XCTAssertNil(write(other, isTaught: true))
        XCTAssertNil(write("", isTaught: true))
        XCTAssertNil(write(nil, isTaught: true))
    }

    /// The first one missed most of what he said beside louder people. What it missed was
    /// cut as a stranger's; now it stands, as long as it isn't much shorter.
    func testAimedAtHimWhatWasWrittenForHimStands() {
        let words = words("we should call")
        func write(_ second: String?, isTaught: Bool = true, isAimed: Bool = true) -> String? {
            var writer = LeadingEnglish(first: words, length: 6)
            XCTAssertNotNil(writer.piece())
            writer.take(second, isLocked: true, isTaught: isTaught, isAimed: isAimed)
            return writer.outcome()?.text
        }
        let all = "We should call the printer tomorrow, and ask about the paper."
        XCTAssertEqual(write(all), all)
        XCTAssertEqual(write(all, isAimed: false), "We should call.")
        XCTAssertEqual(write(all, isTaught: false), "We should call.", "written for everybody in the room")
        XCTAssertNil(write("Nobody has seen it.", isAimed: false))
        XCTAssertEqual(write("Nobody has seen it."), "Nobody has seen it.")
        XCTAssertNil(write(""), "it failed")
        XCTAssertNil(write(nil))
    }

    func testHalfAsManyWordsAreEnough() {
        let five = ["One", "two,", "three", "four", "–", "five."]
        XCTAssertTrue(TaughtEnglish.saysEnough("six seven eight", beside: five))
        XCTAssertFalse(TaughtEnglish.saysEnough("six seven", beside: five))
        XCTAssertFalse(TaughtEnglish.saysEnough(" … ", beside: []))
        XCTAssertTrue(TaughtEnglish.saysEnough("six", beside: []))
    }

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
        samples: [Float], early: EarlyEnglish? = nil, door: LeadingEnglishSource.Door = .loudest,
        isAimed: Bool = false
    ) -> EnglishWriting {
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = taught(text, likeness: likeness, loudest: loudest, free: free)
        source.leadingEnglish?.door = door
        source.leadingEnglish?.isAimed = isAimed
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

    /// What reads the half cleaned take looks at the voices in it itself.
    func testWhereSomebodyElseIsLouderItListensForThePerson() async {
        let writing = writing(written, samples: samples)
        writing.hearAhead()
        for _ in 0..<500 where heard.notes.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
        writing.begin(first(printer))
        let answer = await writing.finish(by: .now + .seconds(20))
        XCTAssertEqual(answer?.writer?.outcome()?.text, written)
        XCTAssertEqual(heard.notes, ["ahead 80000 at 0.25, for him", "read 80000 at 0.25, for him"])
    }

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

    /// Three microphones were aimed at him: any other text than the first one's is written
    /// once more for him, and that is the take unless it is much shorter.
    func testAimedAtHimAnotherTextIsWrittenForHim() async {
        let other = "Has anybody seen where the bus to the station stops on a Sunday?"
        let once = ["read 80000 at 0.25, for everybody"], twice = once + ["read 80000 at 0.25, for him"]
        for (what, free, text, expected, notes) in [
            ("the two agree", written, other, Optional(written), once),
            ("the first one heard something else", "Nobody knows where the bus stops.", "He said that nobody has seen it.",
             "He said that nobody has seen it.", twice),
            ("the reading for him failed", "\(written) \(other)", "Nobody has.", written, twice),
        ] {
            let before = heard.notes.count
            let writing = writing(text, loudest: 0.6, free: free, samples: samples, door: .aimed, isAimed: true)
            writing.begin(first(printer))
            let answer = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(answer?.writer?.outcome()?.text, expected, what)
            XCTAssertEqual(Array(heard.notes.dropFirst(before)), notes, what)
        }
        // The door before knows nothing of that.
        let before = writing("He said that nobody has seen it.", loudest: 0.6, free: "Nobody knows where the bus stops.",
                             samples: samples, door: .early, isAimed: true)
        before.begin(first(printer))
        let answer = await before.finish(by: .now + .seconds(20))
        XCTAssertNil(answer?.writer?.outcome()?.text)
        XCTAssertEqual(heard.notes.last, once[0])
        // Too long for two: one reading, and for him where he may not be the loudest.
        let long = [Float](repeating: 0.5, count: 13 * 16_000)
        for (loudest, isAimed, whom) in [(Float(0.4), true, "him"), (0.4, false, "everybody"), (0.6, true, "everybody")] {
            let before = heard.notes.count
            let writing = writing(written, loudest: loudest, free: other, samples: long, door: .aimed, isAimed: isAimed)
            writing.begin(first(printer))
            _ = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(Array(heard.notes.dropFirst(before)), ["read 208000 at 0.25, for \(whom)"])
        }
    }

    /// The person's words end long before the take does, and a stranger goes on. The
    /// whole take was looked at, and in a part of it nobody listens for the person.
    func testAShortTakeIsReadWholeWhereOthersAreHeard() async {
        let long = [Float](repeating: 0.5, count: 13 * 16_000)
        let writing = writing(written, samples: long)
        writing.begin(first(printer))
        let answer = await writing.finish(by: .now + .seconds(20))
        XCTAssertEqual(answer?.writer?.outcome()?.text, written)
        XCTAssertEqual(heard.notes, ["read 208000 at 0.25, for him"])
    }

    /// The wide one asks once, for him or for everybody, and is not in use.
    func testTheWideDoorNeverReadsTwice() async {
        XCTAssertEqual(taught("", likeness: nil).door, .aimed)
        let other = "Has anybody seen where the bus to the station stops on a Sunday?"
        for (loudest, whom) in [(Float(0.1), "him"), (0.22, "him"), (0.6, "everybody")] {
            let before = heard.notes.count
            let writing = writing(written, loudest: loudest, free: other, samples: samples, door: .wide)
            writing.hearAhead()
            for _ in 0..<500 where heard.notes.count == before { try? await Task.sleep(for: .milliseconds(2)) }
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

    /// In a cafe both hear some words wrong, and no stranger's words went in: then
    /// listening for the person costs time and changes nothing. A short take whose
    /// loudest voice may be somebody else's is read again as ever. Over twelve seconds
    /// nothing is.
    func testAMisheardTakeIsReadAgainOnlyWhereItSaysMore() async {
        let misheard = "Has anybody seen where the bus stops on a Sunday?"
        for (loudest, seconds, free, times) in [
            (Float(0.6), 5, misheard, 1), (0.4, 13, misheard, 1), (0.4, 5, misheard, 2), (0.6, 5, "\(written) \(misheard)", 2),
            // Two readings of a longer take after the key are too long a wait, whatever it says.
            (0.6, 13, "\(written) \(misheard)", 1), (0.6, 28, "\(written) \(misheard)", 1),
        ] {
            let before = heard.notes.count
            let samples = [Float](repeating: 0.5, count: seconds * 16_000)
            let writing = writing(written, loudest: loudest, free: free, samples: samples, door: .nearer)
            writing.begin(first(printer))
            _ = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(heard.notes.count - before, times, "\(loudest), \(seconds) s")
        }
    }

    /// Whoever listens for the person takes too long. The take isn't lost for that: it
    /// is what was read for everybody, as it would be if nobody had listened again.
    func testWhatWasReadForEverybodyStandsWhereTheOtherReadingIsLate() async {
        let voice = voice(0.6), free = "\(written) And ask him about the folders."
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource(voice: { _ in voice }, hearAhead: { _, _ in }, read: { _, _, person in
            guard person != nil else { return free }
            try? await Task.sleep(for: .seconds(30))
            return nil
        })
        source.leadingEnglish?.door = .nearer
        let writing = EnglishWriting(source, samples: samples, early: nil) { [samples] in samples.map { $0 / 2 } }
        writing.begin(first(printer))
        let answer = await writing.finish(by: .now + .milliseconds(400))
        XCTAssertEqual(answer?.writer?.outcome()?.text, written)
        XCTAssertEqual(answer?.isFromMix, true)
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
        for _ in 0..<500 where early.asked == 0 { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(early.asked, 1)
        early.takeIsOver()
        for mix in [[Float](repeating: 0.25, count: sound.count), nil] {
            let writing = EnglishWriting(source, samples: sound, early: early) { mix }
            writing.begin(first(printer))
            _ = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(forHim.get(), mix != nil)
        }
    }

    /// Later the person has said so much that a stranger's words are few beside
    /// them. They still go in when all of the take is read.
    func testOnePartThatSaysSoIsEnough() async {
        let both = "\(written) Has anybody seen where the bus to the station stops on a Sunday?"
        let voice = voice(0.6)
        for (texts, expected) in [([both, written], true), ([written, both], true), ([written, written], false)] {
            var source = LeadingEnglishSource(voice: { _ in voice }, hearAhead: { _, _ in }, read: { [written] samples, _, person in
                person != nil ? written : samples.count == 6 * 16_000 ? texts[0] : texts[1]
            })
            source.door = .early
            let early = EarlyEnglish(source, expectsEnglish: true) { _ in true }
            early.clean { .init(repeating: 0.25, count: $0.count) }
            for length in [6, 10] {
                early.hear([Float](repeating: 0.5, count: 4 * 16_000 + (length == 6 ? 2 * 16_000 : 0)))
                for _ in 0..<500 where early.asked < (length == 6 ? 1 : 2) { try? await Task.sleep(for: .milliseconds(2)) }
            }
            XCTAssertEqual(early.asked, 2)
            XCTAssertEqual(early.prefersHim(knowing: words(printer)), expected)
            XCTAssertEqual(early.prefersHim(), expected, "the first answer stays")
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

    func testWhereItHearsNobodyTheVoiceDecides() async {
        for (likeness, isLocked, isOthers) in [(Float?(0.2), true, true), (0.4, true, false), (0.2, false, false), (nil, true, false)] {
            let writing = writing("", likeness: likeness, samples: samples)
            writing.begin(first(printer, isLocked: isLocked))
            let isWritten = await writing.isWritten(), written = await writing.finish(by: .now + .seconds(20))
            XCTAssertEqual(isWritten, isOthers, "nobody needs another reading then: \(String(describing: likeness))")
            XCTAssertEqual(written != nil, isOthers)
            XCTAssertNil(written?.writer)
        }
        // A reading that failed says nothing about anybody.
        let failed = writing(nil, likeness: 0.2, samples: samples)
        failed.begin(first(printer))
        let nothing = await failed.finish(by: .now + .seconds(20))
        XCTAssertNil(nothing)
    }

    /// A piece is written for everybody in it, whoever is the loudest there: the
    /// person's words went missing where two pieces meet.
    func testThePiecesOfALongTakeAreReadWithoutTheLesson() async throws {
        let text = (0..<60).map { "word\($0)" }.joined(separator: " ")
        let samples = [Float](repeating: 0.5, count: 25 * 16_000)
        let early = EarlyEnglish(taught("", likeness: 0.1, free: text)) { _ in true }
        early.hear(samples)
        for _ in 0..<500 where early.pieces.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(early.pieces.first?.text, text)

        let writing = writing("", likeness: 0.1, free: text, samples: samples, early: early)
        writing.begin(first(text))
        let written = await writing.finish(by: .now + .seconds(20))
        XCTAssertNotNil(written?.writer, "nobody is left out")
        XCTAssertTrue(heard.notes.allSatisfy { $0.hasSuffix("for everybody") }, "\(heard.notes)")
    }

    /// Clearly marked voiced stranger words (2+ voiced steps < 0.08, 0 high) are dropped;
    /// words in unvoiced silence or with unclear likeness stay.
    func testWithoutClearStrangersKeepsUnclearAndUnvoicedWords() {
        let lock: [Float] = (
            [(10, [0.7, 0.7, 0.2, 1.0]), // 0.00..0.80 owner
             (10, [0.02, 0.02, -0.5, 0.0]), // 0.80..1.60 unvoiced silence
             (1, [0.02, 0.02, 0.2, 1.0]), // 1.60..1.68 single voiced low graze
             (3, [0.02, 0.02, -0.5, 0.0]), // 1.68..1.92 unvoiced silence
             (4, [0.02, 0.02, 0.2, 1.0])] as [(Int, [Float])] // 1.92..2.24 clear stranger
        ).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
        let words: [ASRResult.Word] = [
            .init(text: "boxes", start: 0.10, end: 0.40),
            .init(text: "today", start: 0.90, end: 1.20),
            .init(text: "tomorrow", start: 1.52, end: 1.84),
            .init(text: "99", start: 1.94, end: 2.22),
        ]
        let kept = TaughtEnglish.withoutClearStrangers(words, lock: lock)
        XCTAssertEqual(kept.map(\.text), ["boxes", "today", "tomorrow"])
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
    func testCounselEarlyTrialMustWaitForThePreviousTake() async {
        let wait = TakeTurn()
        let firstCall = ReadyLatch<Bool>()
        let check = voice(0.6)
        var source = LeadingEnglishSource(voice: { _ in check }, hearAhead: { _, _ in }) { [printer] _, _, _ in
            firstCall.resolve(wait.hasCome)
            return printer
        }
        source.door = .early
        let early = EarlyEnglish(source) { _ in true }
        early.turn = wait
        early.clean { .init(repeating: 0.25, count: $0.count) }
        early.hear(.init(repeating: 0.5, count: 6 * 16_000))
        let premature = await firstCall.wait(upTo: .milliseconds(200))
        XCTAssertNil(premature, "the previous take still owns the recognizer")
        wait.come()
        let inTurn = await firstCall.wait(upTo: .seconds(2))
        XCTAssertEqual(inTurn, true)
        early.cancel()
    }

    /// A partial Lock is no evidence about the rest of a number.
    func testDoNotEraseNumbersOutsideTheLockClock() {
        let lock = Array(repeating: [Float](arrayLiteral: 0.02, 0.02, -0.5, 1), count: 4).flatMap { $0 }
        let words: [ASRResult.Word] = [
            .init(text: "1234", start: 0.16, end: 0.52),
            .init(text: "5678", start: -0.08, end: 0.16)
        ]
        let valid = ASRResult.Word(text: "9999", start: 0, end: 0.16)
        XCTAssertEqual(TaughtEnglish.withoutClearStrangers(words, lock: lock).count, words.count)
        XCTAssertEqual(TaughtEnglish.withoutClearStrangers([valid], lock: lock + [0]).count, 1)
        XCTAssertTrue(TaughtEnglish.withoutClearStrangers([valid], lock: lock).isEmpty)
    }
}

import XCTest
@testable import DictationCore

/// The leading ear inside a dictation.
///
/// `LeadingEarTests` pin the rule. These pin what the person gets: the second
/// recognizer's sentence where it may lead, and in every other take, letter for
/// letter, what a Mac without the lesson writes. Every sentence is invented.
@MainActor
final class LeadingEarTakeTests: XCTestCase {
    private actor Capture: AudioCapturing {
        private let samples: [Float]
        private let pieces: [Int]
        private let isInFile: Bool
        private var sink: (@Sendable ([Float]) -> Void)?
        private var consumed = 0
        private let file = URL(fileURLWithPath: "/tmp/leading-ear-take.wav")

        init(seconds: Double, pieces: [Int], isInFile: Bool) {
            samples = [Float](repeating: 0.5, count: Int(seconds * 16_000))
            self.pieces = pieces.map { $0 * 16_000 }
            self.isInFile = isInFile
        }

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
        func startRecording() async throws -> URL {
            for count in pieces {
                sink?(Array(samples[consumed..<consumed + count]))
                consumed += count
            }
            return file
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, Double(samples.count) / 16_000)
        }
        func takeBufferedSamples() async -> [Float]? { samples }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: file, duration: Double(samples.count) / 16_000,
                samples: isInFile ? nil : samples, consumedSampleCount: consumed
            )
        }
        func abortRecording() async {}
        func readSamples() -> [Float] { samples }
    }

    /// What became of the questions, in their order.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        private var read: [[Range<Int>]] = []
        private var voices: [LeadingEarSource.Voice] = []

        var order: [String] { lock.withLock { all } }
        var pieces: [[Range<Int>]] { lock.withLock { read } }
        var marks: [LeadingEarSource.Voice] { lock.withLock { voices } }
        func note(_ what: String) { lock.withLock { all.append(what) } }
        func note(_ pieces: [Range<Int>], _ voice: LeadingEarSource.Voice) {
            lock.withLock { all.append("leading"); read.append(pieces); voices.append(voice) }
        }
    }

    /// One take, and what each of the two hears in it.
    private struct Take {
        /// The first recognizer's text, one for each piece.
        var first: [String]
        /// What the second one hears without the Lock.
        var plain: String?
        /// What it hears of the person with the Lock; nothing when it fails.
        var leading: String?
        /// The same when it is asked once more, where that is something else.
        var again: String?
        /// What it hears in each part of a long take, in the order it is asked.
        var parts: [String?] = []
        /// What the English one hears in a stretch, in their order.
        var english: [String?] = []
        /// What the system says about a text in Latin letters.
        var isEnglish = true
        var isLocked = true
        var isQuiet = false
        /// How much the voice is the person's.
        var likeness: Float = 0.7
        var hasLesson = true
        var knowsTheVoice = true
        var seconds = 5.0
        var pieces: [Int] = []
        var isInFile = false
        var languages: Set<SecondEar.Language> = [.russian]
        var taught: [DictionaryReplacement] = []
        var leavesYoOut = false
        var mode = PromptMode.verbatim
        var limit: Duration? = .seconds(20)
        /// How long the last part of a long take is waited for; nothing is the app's own.
        var patience: Duration?
        /// Seconds between two words, where it isn't 0.4.
        var pauses: [Int: Double] = [:]
        var sure = 0.5
        var wait: (@Sendable (_ what: String) async -> Void)?
        var cleaner: Cleaner?
    }

    /// Only whether it is asked to clean the end of a take.
    private final class Cleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []

        var asked: [String] { lock.withLock { all } }
        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
        func stopLiveChecks() { lock.withLock { all.append("stop") } }
        func takeIsOver(_: [Float], isReadWhole _: Bool) { lock.withLock { all.append("clean") } }
        func cancel() {}
    }

    private struct Written: Equatable {
        var inserted: [String]
        var returns: Int
        /// What History is given: the words before cleanup.
        var history: [String]
        var words: [String]
    }

    private var asked = Asked()
    private var reports: [SecondEarReport] = []
    private var history: [String] = []

    override func setUp() async throws {
        asked = Asked()
        (reports, history) = ([], [])
    }

    private nonisolated static func say(
        _ text: String, pauses: [Int: Double] = [:], sure: Double?
    ) -> [ASRResult.Word] {
        var start = 0.0
        return text.split(separator: " ").enumerated().map { index, word in
            start += index == 0 ? 0 : pauses[index] ?? 0.4
            return .init(text: String(word), start: start, end: start + 0.3, confidence: sure)
        }
    }

    private func makeController(_ take: Take, inserter: FakeInserter) -> DictationController {
        let capture = Capture(seconds: take.seconds, pieces: take.pieces, isInFile: take.isInFile)
        let calls = MeasurementBox<Int>()
        let hear: @Sendable (Double) -> ASRResult = { length in
            let index = calls.get() ?? 0
            calls.set(index + 1)
            let words = Self.say(take.first[min(index, take.first.count - 1)], pauses: take.pauses, sure: take.sure)
            return ASRResult(
                text: words.map(\.text).joined(separator: " "), words: words, audioDuration: length,
                processingDuration: 0.01, usedSpeakerConditioning: take.isLocked
            )
        }
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in hear(take.seconds) },
            transcribeSamples: {
                if !take.parts.isEmpty { await take.wait?("first \((calls.get() ?? 0) + 1)") }
                return hear(Double($0.count) / 16_000)
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in
                TextPipeline(
                    replacements: take.taught, allowPressReturnCommand: true, mode: take.mode,
                    context: DictationContext(leavesYoOut: take.leavesYoOut)
                )
            },
            recoveryForegroundGrace: .seconds(20)
        )
        let asked = asked
        controller.secondEar = {
            let stretches = MeasurementBox<Int>()
            let readEnglish: SecondEarSource.Reader = { samples, first in
                asked.note("english \(samples.count / 1_600): \(first)")
                await take.wait?("english")
                let index = stretches.get() ?? 0
                stretches.set(index + 1)
                return index < take.english.count ? take.english[index] : nil
            }
            let read: SecondEarSource.Reader = { _, _ in
                asked.note("plain")
                await take.wait?("plain")
                if Task.isCancelled { asked.note("plain stopped") }
                return take.plain
            }
            var source = SecondEarSource(
                taught: take.taught, leavesYoOut: take.leavesYoOut,
                readers: Dictionary(uniqueKeysWithValues: take.languages.map {
                    ($0, $0 == .english && !take.english.isEmpty ? readEnglish : read)
                }),
                isEnglish: { _ in take.isEnglish }
            )
            if let limit = take.limit { source.limit = { _ in limit } }
            guard take.hasLesson else { return source }
            source.leading = LeadingEarSource { samples in
                await take.wait?("voice")
                guard take.knowsTheVoice else { return nil }
                return .init(mark: [1, 2], lock: (0..<samples.count / 1_280).flatMap { row in
                    take.isQuiet && !row.isMultiple(of: 2)
                        ? [take.likeness, take.likeness, -2, 0] : [take.likeness, take.likeness, -0.5, 1]
                })
            } read: { _, pieces, voice in
                asked.note(pieces, voice)
                let part = take.parts.isEmpty ? nil : asked.pieces.count - 1
                await take.wait?(part.map { "part \($0 + 1)" } ?? "leading")
                if Task.isCancelled { asked.note("leading stopped") }
                let whole = asked.pieces.count > 1 ? take.again ?? take.leading : take.leading
                guard let text = part.map({ $0 < take.parts.count ? take.parts[$0] : nil }) ?? whole else { return nil }
                // Each word belongs to the piece it was said in.
                let words = Self.say(text, pauses: take.pauses, sure: 0.9)
                return pieces.map { piece in
                    words.filter { piece.contains(Int(($0.start + $0.end) / 2 * 16_000)) }
                }
            }
            if let patience = take.patience { source.leading?.patience = patience }
            return source
        }
        if let cleaner = take.cleaner { controller.voiceCleaner = { VoiceCleanerSource { cleaner } } }
        controller.onSecondEar = { [weak self] in self?.reports.append($0) }
        controller.onTakeFinished = { [weak self] text, _, _, _, _ in
            self?.history.append(text)
            return true
        }
        return controller
    }

    private func until(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<12_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("it never came to that")
    }

    /// The key goes up once the second one is at so many parts.
    private func write(_ take: Take, handsFree: Bool = false, after parts: Int = 0) async -> Written {
        let inserter = FakeInserter()
        history = []
        let controller = makeController(take, inserter: inserter)
        controller.begin(handsFree: handsFree, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await until { [asked] in asked.pieces.count >= parts }
        if handsFree { controller.stopHandsFree() } else { controller.stop() }
        await until { controller.state == .idle }
        return await Written(
            inserted: inserter.insertedTexts, returns: inserter.returnPresses, history: history,
            words: controller.lastTakeWords.map(\.text)
        )
    }

    /// The take as a Mac without the lesson writes it.
    private func writeWithoutALesson(_ take: Take) async -> Written {
        var other = take
        other.hasLesson = false
        return await write(other)
    }

    private func assertAsWithoutALesson(
        _ take: Take, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let without = await writeWithoutALesson(take)
        reports = []
        let with = await write(take)
        XCTAssertEqual(with, without, what, file: file, line: line)
        XCTAssertEqual(reports.compactMap(\.led), [], what, file: file, line: line)
    }

    /// Somebody else talks beside the person: the first one mishears, and the
    /// second one without the Lock writes down both.
    private var noisy: Take {
        Take(
            first: ["Мы идем на высадку картин в субботу."],
            plain: "Мы идём на выставку картин а ты куда в субботу.",
            leading: "Мы идём на выставку картин в субботу."
        )
    }

    // MARK: Where it leads

    func testInNoiseTheTakeIsTheSecondOnes() async {
        let written = await write(noisy)
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин в субботу."])
        XCTAssertEqual(asked.order, ["leading"], "one reading, and with the Lock")
        XCTAssertEqual(asked.marks.first?.mark, [1, 2])
        XCTAssertEqual(reports.map(\.led), [.led])
        XCTAssertEqual(reports.map(\.answered), [true])
        let without = await writeWithoutALesson(noisy)
        XCTAssertNotEqual(written, without, "the test needs a take in which it matters")
    }

    /// History, its word times and a second paste all come from the same words.
    func testHistoryIsGivenTheWordsThatWereWritten() async {
        let written = await write(noisy)
        XCTAssertEqual(written.history, ["Мы идём на выставку картин в субботу."])
        XCTAssertEqual(written.words, ["Мы", "идём", "на", "выставку", "картин", "в", "субботу."])
    }

    func testAHandsFreeTakeIsLedAsWell() async {
        let written = await write(noisy, handsFree: true)
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин в субботу."])
    }

    /// In a quiet place the rule prefers the text of today, so that is made first.
    func testInAQuietPlaceItReadsTwiceAndTodaysTextStays() async {
        var take = noisy
        take.isQuiet = true
        take.first = ["мы идем в магозин утром"]
        take.plain = "Мы идём в магазин утром."
        take.leading = "Мы идём магазин утром."
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Мы идём в магазин утром"])
        XCTAssertEqual(asked.order, ["plain", "leading"])
        XCTAssertEqual(reports.map(\.led), [.quiet])
        XCTAssertEqual(reports.map(\.changes), [1])
        let without = await writeWithoutALesson(take)
        XCTAssertEqual(written, without)
    }

    /// It was recognized while the person spoke.
    func testATakeOfHalfAMinuteIsLed() async {
        var take = noisy
        take.seconds = 29
        take.pieces = [14]
        take.first = ["Мы идем на высадку картин.", "Потом поедем на вокзал."]
        take.leading = "Мы идём на выставку картин."
        let written = await write(take)
        XCTAssertEqual(asked.order.first, "leading")
        XCTAssertEqual(written.inserted.count, 1)
        XCTAssertTrue(written.inserted[0].hasPrefix("Мы идём на выставку картин."), written.inserted[0])
    }

    /// A take of a minute, cut twice in a pause.
    private var long: Take {
        var take = noisy
        take.seconds = 60
        take.pieces = [20, 20]
        take.first = ["Мы идем на высадку картин.", "Потом поедем на вокзал.", "И домой поедим вечером."]
        take.parts = ["Мы идём на выставку картин.", "Потом поедем на вокзал.", "И домой поедем вечером."]
        return take
    }

    func testALongTakeIsLedPartByPart() async {
        let written = await write(long)
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин. Потом поедем на вокзал. И домой поедем вечером."])
        XCTAssertEqual(asked.order, ["leading", "leading", "leading"])
        XCTAssertTrue(asked.pieces.joined().allSatisfy { $0.count <= SecondEarSource.longestTake })
        XCTAssertEqual(reports.map(\.led), [.led])
        XCTAssertEqual(written.words.count, 13)
    }

    /// With others in the take, a person waits for the longer of the two readings
    /// of its end and not for both.
    func testAmongOthersTheLastPartIsReadBesideTheFirstOne() async {
        let asked = asked
        var take = long
        take.wait = { what in
            guard what == "first 3" else { return }
            for _ in 0..<1000 where asked.pieces.count < 3 { try? await Task.sleep(for: .milliseconds(5)) }
            asked.note("the first one goes on")
        }
        let written = await write(take, after: 2)
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин. Потом поедем на вокзал. И домой поедем вечером."])
        XCTAssertEqual(asked.order, ["leading", "leading", "leading", "the first one goes on"])
    }

    /// Alone in a quiet place they wait for nobody but the first one, and it has
    /// the Mac to itself.
    func testInAQuietPlaceTheLastPartIsTheFirstOnes() async {
        let asked = asked
        var take = long
        take.isQuiet = true
        take.wait = { what in
            guard what == "first 3" else { return }
            try? await Task.sleep(for: .milliseconds(100))
            asked.note("the first one goes on")
        }
        let written = await write(take, after: 2)
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин. Потом поедем на вокзал. И домой поедим вечером."])
        XCTAssertEqual(asked.order, ["leading", "leading", "the first one goes on"])
    }

    /// What it is reading there at the key would slow the first one down.
    func testInAQuietPlaceItStopsReadingAtTheKey() async {
        var take = long
        take.isQuiet = true
        take.wait = { if $0 == "part 2" { try? await Task.sleep(for: .seconds(30)) } }
        take.parts[1] = "Потом пойдём на вокзал."
        let started = ContinuousClock.now
        let written = await write(take, after: 2)
        XCTAssertLessThan(started.duration(to: .now), .seconds(5))
        XCTAssertEqual(asked.order, ["leading", "leading", "leading stopped"])
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин. Потом поедем на вокзал. И домой поедим вечером."])
    }

    /// Begun at the key, it was read with a long pause in it. The rule was measured
    /// without them.
    func testALastPartWithALongPauseIsReadWithoutIt() async {
        var take = long
        take.pauses = [2: 3]
        take.parts.append(take.parts[2])
        // A busy machine is not what is asked here.
        take.patience = .seconds(20)
        let written = await write(take, after: 2)
        XCTAssertEqual(asked.pieces.map(\.count), [2, 2, 1, 2])
        XCTAssertEqual(written.words.suffix(4), ["И", "домой", "поедем", "вечером."])
    }

    /// Nothing cleaned is asked for there, and the look at it would slow the first
    /// one down. Any other take is cleaned to its end.
    func testNobodyCleansTheEndOfATakeThatIsLedInParts() async {
        var take = long
        let cleaner = Cleaner(), other = Cleaner()
        take.cleaner = cleaner
        _ = await write(take, after: 2)
        XCTAssertEqual(cleaner.asked, ["stop"])
        take.languages = [.english]
        (take.cleaner, take.hasLesson) = (other, false)
        _ = await write(take)
        XCTAssertEqual(other.asked, ["clean"])
    }

    /// Nobody waits longer for it than for the last words of any other take: what
    /// isn't read by then the first one has written.
    func testTheLastPartOfALongTakeMayBeLate() async {
        let stuck = Gate()
        var take = long
        take.wait = { if $0 == "part 3" { await stuck.pass() } }
        let started = ContinuousClock.now
        let written = await write(take)
        let waited = started.duration(to: .now)
        await stuck.open()
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин. Потом поедем на вокзал. И домой поедим вечером."])
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(500))
        XCTAssertLessThan(waited, .seconds(3))
    }

    func testAPartThatWasNotReadStaysTheFirstOnes() async {
        var take = long
        take.parts[0] = nil
        take.parts[2] = nil
        take.parts[1] = "Потом пойдём на вокзал."
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Мы идём на высадку картин. Потом пойдём на вокзал. И домой поедим вечером."])
    }

    /// Where the person says nothing in a part, a stranger's words stay out of it.
    func testStrangersStayOutOfALongTake() async {
        var take = long
        take.likeness = 0
        take.parts = ["", "", ""]
        let written = await write(take)
        XCTAssertEqual(written.inserted, [])
    }

    func testALongTakeInAnotherLanguageIsNotReadByIt() async {
        var take = long
        take.first = ["We meet at the harbor tomorrow.", "Then we take the boat.", "And we go home."]
        take.languages = [.russian, .english]
        await assertAsWithoutALesson(take, "English")
        XCTAssertEqual(asked.order, [])
    }

    func testALongTakeWithoutTheLockIsTheFirstOnes() async {
        var take = long
        take.isLocked = false
        await assertAsWithoutALesson(take, "Voice Lock is off")
    }

    func testPausesInsideASentenceEndNoSentence() async {
        var take = noisy
        take.pauses = [4: 2.5]
        take.leading = "Мы идём на выставку. Картин в субботу."
        let written = await write(take)
        XCTAssertEqual(asked.pieces.first?.count, 2)
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин в субботу."])
        // The first one ends a sentence there as well.
        take.first = ["Мы идем на высадку. Картин в субботу."]
        let ended = await write(take)
        XCTAssertEqual(ended.inserted, ["Мы идём на выставку. Картин в субботу."])
    }

    func testSomebodyElseAloneIsNotWritten() async {
        var take = noisy
        take.leading = ""
        take.likeness = 0.02
        let written = await write(take)
        XCTAssertEqual(written.inserted, [])
        XCTAssertEqual(written.history, [""], "the sound stays in History")
        XCTAssertEqual(reports.map(\.led), [.stranger])
    }

    func testThePersonsWordsStayWhereItHearsNothing() async {
        var take = noisy
        take.leading = ""
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Мы идём на высадку картин в субботу."])
        XCTAssertEqual(reports.map(\.led), [.filled])
    }

    func testAPersonWhoLeavesYoOutGetsNone() async {
        var take = noisy
        take.leavesYoOut = true
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Мы идем на выставку картин в субботу."])
    }

    // MARK: Two languages in one take

    /// The first one mishears the English, and the Russian one writes it in Latin
    /// letters as well as it can.
    private var mixed: Take {
        Take(
            first: ["Отправь письмо сегодня вечером and tell him we are red till noon."],
            leading: "Отправь письмо сегодня вечером and tel them we ar redy tomorrow noon.",
            english: ["And tell them we are ready tomorrow noon."],
            languages: [.russian, .english]
        )
    }

    func testEachLanguageIsReadByItsOwnHelper() async {
        let written = await write(mixed)
        XCTAssertEqual(written.inserted, ["Отправь письмо сегодня вечером and tell them we are ready tomorrow noon."])
        XCTAssertEqual(written.history, written.inserted)
        XCTAssertEqual(asked.order.first, "leading")
        XCTAssertEqual(asked.order.count, 2, "the Russian words are known from the first reading: \(asked.order)")
        XCTAssertTrue(asked.order.last?.hasSuffix(": and tell him we are red till noon.") == true, "\(asked.order)")
        XCTAssertEqual(reports.map(\.led), [.mixed])
        XCTAssertEqual(reports.map(\.changes), [1])
    }

    func testATakeThatIsMostlyEnglishIsReadThatWayToo() async {
        var take = mixed
        take.first = ["Please tell him we are red till noon tomorrow и отправь письмо"]
        take.leading = "Pleas tel them we ar redy til noon tomorrow и отправь письмо."
        take.english = ["Please tell them we are ready till noon tomorrow."]
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Please tell them we are ready till noon tomorrow и отправь письмо."])
        XCTAssertEqual(reports.map(\.led), [.mixed])
    }

    /// Without the English helper, or with one that is silent or late, the first
    /// one's English stands.
    func testWithoutTheEnglishOneTheFirstOnesWordsStand() async {
        let expected = "Отправь письмо сегодня вечером and tell him we are red till noon."
        var alone = mixed
        alone.languages = [.russian]
        var silent = mixed
        silent.english = [nil]
        var late = mixed
        late.limit = .milliseconds(400)
        late.wait = { what in if what == "english" { try? await Task.sleep(for: .seconds(5)) } }
        for (take, what) in [(alone, "none"), (silent, "silent"), (late, "late")] {
            let written = await write(take)
            XCTAssertEqual(written.inserted, [expected], what)
        }
    }

    /// Two borrowed words are no second language, and nobody reads for them.
    func testATakeInOneLanguageIsReadNoMoreThanBefore() async {
        var take = mixed
        take.first = ["Отправь pull request сегодня вечером после ужина."]
        take.leading = "Отправь пул реквест сегодня вечером после ужина."
        let written = await write(take)
        XCTAssertEqual(asked.order, ["leading"])
        XCTAssertEqual(reports.map(\.led), [.led])
        XCTAssertEqual(written.inserted, ["Отправь pull request сегодня вечером после ужина."])
        var english = mixed
        english.first = ["Please tell him we are ready till noon tomorrow."]
        await assertAsWithoutALesson(english, "English alone")
    }

    /// German and Russian mix as well, and the English helper would translate it.
    func testAnotherLanguageInLatinLettersIsNotReadAsEnglish() async {
        var take = mixed
        take.first = ["Отправь писмо сегодня вечером und sag ihm dass wir fertig sind."]
        take.leading = "Отправь письмо сегодня вечером und zak im das vir fertig sind."
        take.isEnglish = false
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Отправь письмо сегодня вечером und sag ihm dass wir fertig sind."])
        XCTAssertEqual(asked.order, ["leading"])
    }

    /// The first one has dropped the English, and says nothing about it. Seconds
    /// of speech without words do.
    func testAStretchTheFirstOneHasLostIsFound() async {
        var take = mixed
        take.seconds = 6
        take.first = ["Отправь письмо сегодня вечером."]
        take.leading = "Отправь письмо сегодня вечером."
        take.again = "x x x x x and tel them we ar redy tomorrow noon"
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Отправь письмо сегодня вечером. And tell them we are ready tomorrow noon."])
        XCTAssertEqual(reports.map(\.led), [.mixed])
        // Where that is no speech in another language, the take is what it was.
        take.again = ""
        asked = Asked()
        let same = await write(take)
        XCTAssertEqual(same.inserted, ["Отправь письмо сегодня вечером."])
        XCTAssertEqual(reports.map(\.led), [.mixed, .led])
    }

    func testATaughtWordStaysInTwoLanguagesAsWell() async {
        var take = mixed
        take.taught = [DictionaryReplacement(spoken: "red", written: "Redis", allowsPhoneticMatching: false)]
        let written = await write(take)
        XCTAssertEqual(written.inserted.count, 1)
        XCTAssertTrue(written.inserted[0].contains("Redis"), "\(written.inserted)")
    }

    // MARK: Everywhere else nothing changes

    func testEveryOtherTakeIsWrittenAsWithoutALesson() async {
        var unlocked = noisy, nobody = noisy, failed = noisy, file = noisy, english = noisy, other = noisy
        var latin = noisy
        unlocked.isLocked = false
        nobody.knowsTheVoice = false
        failed.leading = nil
        file.isInFile = true
        english.first = ["We meet at the harber tomorrow."]
        english.plain = "We meet at the harbor tomorrow."
        english.languages = [.russian, .english]
        other.languages = [.english]
        latin.first = ["Открой release build and test."]
        for (take, what) in [
            (unlocked, "Voice Lock is off"), (nobody, "the Lock knows nobody"), (failed, "it can't read"),
            (file, "a take that is only in its file"), (english, "an English take"),
            (other, "no second recognizer for Russian"), (latin, "mostly Latin letters"),
        ] {
            await assertAsWithoutALesson(take, what)
        }
    }

    func testInAQuietPlaceAFailureCostsNothingEither() async {
        var take = noisy
        take.isQuiet = true
        take.first = ["мы идем в магозин утром"]
        take.plain = "Мы идём в магазин утром."
        take.leading = nil
        await assertAsWithoutALesson(take, "it can't read")
        XCTAssertEqual(asked.order, ["plain", "plain", "leading"], "the plain reading is not made twice in a take")
    }

    /// It never answers and doesn't listen when told to stop. The person waits
    /// for the limit, the same as without a lesson, and the other way still has
    /// its half of it.
    func testALateAnswerLeavesTheTakeToTheOtherWay() async {
        let stuck = Gate()
        var take = noisy
        take.first = ["мы идем в магозин утром"]
        take.plain = "Мы идём в магазин утром."
        take.limit = .seconds(3)
        take.wait = { if $0 == "leading" { await stuck.pass() } }
        let started = ContinuousClock.now
        let written = await write(take)
        let waited = started.duration(to: .now)
        await stuck.open()
        XCTAssertEqual(written.inserted, ["Мы идём в магазин утром"])
        XCTAssertEqual(asked.order.prefix(2), ["leading", "plain"])
        XCTAssertEqual(reports.map(\.led), [nil])
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(1500))
        XCTAssertLessThan(waited, .seconds(3))
    }

    /// Nobody answers: the whole wait is one limit, not two.
    func testTwoLateAnswersAreOneWait() async {
        let stuck = Gate()
        var take = noisy
        take.limit = nil
        take.wait = { if $0 != "voice" { await stuck.pass() } }
        let written = await write(take)
        await stuck.open()
        XCTAssertEqual(written.inserted, ["Мы идём на высадку картин в субботу."])
        let waited = reports.first?.waited ?? .zero
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(850))
        XCTAssertLessThan(waited, .milliseconds(1500), "the limit is 900 ms")
    }

    /// Where even the look at the voice is late, no second reading is begun.
    func testALateLookAtTheVoiceIsTheEndOfIt() async {
        let stuck = Gate()
        var take = noisy
        take.limit = .seconds(4)
        take.wait = { if $0 == "voice" { await stuck.pass() } }
        let started = ContinuousClock.now
        let written = await write(take)
        let waited = started.duration(to: .now)
        await stuck.open()
        XCTAssertEqual(written.inserted, ["Мы идём на высадку картин в субботу."])
        XCTAssertEqual(asked.order, [])
        XCTAssertGreaterThanOrEqual(waited, .seconds(2))
        XCTAssertLessThan(waited, .milliseconds(3500))
    }

    func testACancelledTakeStopsItAndWritesNothing() async {
        var take = noisy
        take.wait = { if $0 == "leading" { try? await Task.sleep(for: .seconds(30)) } }
        let inserter = FakeInserter()
        let controller = makeController(take, inserter: inserter)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        let asked = asked
        await until { asked.order.contains("leading") }
        controller.cancel()
        await until { asked.order.contains("leading stopped") }
        await until { controller.state == .idle }
        try? await Task.sleep(for: .milliseconds(50))
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(history, [])
    }

    /// The filter took words out by the voice. The second one was not asked to
    /// judge that, so such a take is nobody's.
    func testATakeWithWordsLeftOutIsNotForIt() async {
        var take = noisy
        take.isLocked = false
        let inserter = FakeInserter()
        let controller = makeController(take, inserter: inserter)
        controller.filterVoiceLockWords = { _, _ in .keepSubset(keptIndices: [0, 1, 2]) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.state == .idle }
        XCTAssertEqual(asked.order, [])
    }

    // MARK: What acts on the person's behalf

    /// Only one of the two heard "отправь". The take is written the other way,
    /// and the key is pressed only if the first one heard it.
    func testNothingIsSentOnTheSecondOnesWord() async {
        var take = noisy
        take.first = ["Мы идем на высадку картин отправил."]
        take.leading = "Мы идём на выставку картин. Отправь."
        let written = await write(take)
        XCTAssertEqual(written.returns, 0)
        await assertAsWithoutALesson(take, "only the second one heard it")

        take.first = ["Мы идем на высадку картин. Отправь."]
        take.leading = "Мы идём на выставку картин отправил."
        let said = await write(take)
        XCTAssertEqual(said.returns, 1)
        await assertAsWithoutALesson(take, "only the first one heard it")
    }

    /// The first one leaves the last word out: it is not in its text at all.
    func testNothingIsSentWhenTheFirstOneHasNoWordThere() async {
        var take = noisy
        take.first = ["Мы идем на высадку картин."]
        take.leading = "Мы идём на выставку картин. Отправь."
        let written = await write(take)
        XCTAssertEqual(written.returns, 0)
        await assertAsWithoutALesson(take, "a word more")
    }

    func testWhatBothHeardIsSent() async {
        var take = noisy
        take.first = ["Мы идем на высадку картин. Отправь."]
        take.leading = "Мы идём на выставку картин. Отправь."
        let written = await write(take)
        XCTAssertEqual(written.returns, 1)
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин."])
        XCTAssertEqual(reports.map(\.led), [.led])
    }

    func testALineBreaksOnlyWhereBothHeardIt() async {
        var take = noisy
        take.mode = .prose
        let with = "Мы идём на выставку новая строка потом домой.", without = "Мы идём на выставку новая страна потом домой."
        for (first, leading) in [(with, without), (without, with)] {
            take.first = [first]
            take.leading = leading
            await assertAsWithoutALesson(take, first)
        }
        take.first = ["Мы идём на высадку новая строка потом домой."]
        take.leading = with
        let written = await write(take)
        XCTAssertEqual(reports.last?.led, .led)
        XCTAssertEqual(written.inserted.first?.filter(\.isNewline).count, 1)
    }

    /// The report says how many, and never which.
    func testANumberThatIsNotInTheTextIsReported() async {
        var take = noisy
        take.first = ["мы идём на 1234 56 утром"]
        take.leading = "Мы идём на высадку утром."
        _ = await write(take)
        XCTAssertEqual(reports.map(\.led), [.led])
        XCTAssertEqual(reports.map(\.numbersLeftOut), [1])
        take.leading = "Мы идём на 1234 56 утром."
        _ = await write(take)
        XCTAssertEqual(reports.map(\.numbersLeftOut), [1, 0])
    }

    func testASentenceIsTakenBackOnlyWhereBothHeardIt() async {
        var take = noisy
        let with = "Запиши адрес. Забудь это. Жди осень.", without = "Запиши адрес. Забудь лето. Жди осень."
        for (first, leading) in [(with, without), (without, with)] {
            take.first = [first]
            take.leading = leading
            await assertAsWithoutALesson(take, first)
        }
        take.first = ["Запиши одрес. Забудь это. Жди осинь."]
        take.leading = with
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Жди осень."])
        XCTAssertEqual(reports.last?.led, .led)
    }

    /// Paragraphs come from the pauses, and the two time a pause differently.
    func testAParagraphIsNoReasonToRefuse() async {
        var take = noisy
        take.mode = .prose
        take.pauses = [5: 1.75]
        take.first = ["Мы идем на высадку картин потом домой."]
        take.leading = "Мы идём на выставку картин. Потом домой."
        let written = await write(take)
        XCTAssertEqual(reports.map(\.led), [.led])
        XCTAssertEqual(written.inserted, ["Мы идём на выставку картин.\n\nПотом домой."])
    }

    func testAWordThePersonTaughtStays() async {
        var take = noisy
        take.taught = [DictionaryReplacement(spoken: "кубернетес", written: "Kubernetes")]
        take.first = ["Мы ставим кубернетис на сервир."]
        take.leading = "Мы ставим кабинетик на сервер."
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Мы ставим Kubernetes на сервер."])
        XCTAssertEqual(reports.map(\.led), [.led])
    }

    /// The first recognizer writes "война это" and keeps an empty word where the
    /// dash was. The places it gives must still be the places of its words.
    func testAnEmptyWordMovesNoPlace() {
        let taught = [DictionaryReplacement(spoken: "Анне", written: "Анне", allowsPhoneticMatching: false)]
        let source = SecondEarSource(taught: taught, readers: [:])
        func standing(_ texts: [String], in text: String) -> Set<Int>? {
            let words = texts.enumerated().map {
                ASRResult.Word(text: $1, start: Double($0), end: Double($0) + 0.5, confidence: 0.9)
            }
            return source.standing(in: text, words: words, afterDictionary: text)
        }
        XCTAssertEqual(standing(["это", "", "нужно", "Анне", "завтра"], in: "это нужно Анне завтра"), [3])
        XCTAssertEqual(standing(["это", "нужно", "Figma", "завтра"], in: "это нужно\u{2029}Figma завтра"), [2])
        XCTAssertNil(standing(["это", "нужно"], in: "это не нужно"))
    }

    func testALatinNameOfTheFirstOneStays() async {
        var take = noisy
        take.first = ["Мы открываем Figma на высадке картин."]
        take.leading = "Мы открываем фигуру на выставке картин."
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Мы открываем Figma на выставке картин."])
    }
}

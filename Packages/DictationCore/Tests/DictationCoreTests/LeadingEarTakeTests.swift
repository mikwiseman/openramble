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

    /// A take of a minute, cut twice in a pause.
    private var long: Take {
        var take = noisy
        take.seconds = 60
        take.pieces = [20, 20]
        take.first = ["Мы идем на высадку картин.", "Потом поедем на вокзал.", "И домой поедим вечером."]
        take.parts = ["Мы идём на выставку картин.", "Потом поедем на вокзал.", "И домой поедем вечером."]
        return take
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

    /// Where the person says nothing in a part, a stranger's words stay out of it.
    func testStrangersStayOutOfALongTake() async {
        var take = long
        take.likeness = 0
        take.parts = ["", "", ""]
        let written = await write(take)
        XCTAssertEqual(written.inserted, [])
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

    // MARK: What acts on the person's behalf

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

    func testMixedTakeRejectsLoopingEnglishStretch() async {
        let loop = String(repeating: "meet me at nine ", count: 6)
        let take = Take(
            first: ["мы купим билеты and then we go home"],
            leading: "мы купим билеты and then we go home",
            english: [loop],
            seconds: 5.0,
            languages: [.russian, .english]
        )
        let written = await write(take)
        let text = written.inserted.first ?? ""
        XCTAssertFalse(EnglishEyesRule.loops(text), "looping English stretch must not be pasted: \(text)")
        XCTAssertTrue(text.contains("and then we go home"), text)
    }
}

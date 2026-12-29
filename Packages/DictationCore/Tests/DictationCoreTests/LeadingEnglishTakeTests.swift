import Foundation
import XCTest
@testable import DictationCore

/// The English writer inside a dictation: what the person gets where it leads, and
/// letter for letter today's text everywhere else. Every sentence is invented.
@MainActor
final class LeadingEnglishTakeTests: XCTestCase {
    private actor Capture: AudioCapturing {
        private let samples: [Float]
        private let pieces: [Int]
        private var sink: (@Sendable ([Float]) -> Void)?
        private var live: (@Sendable ([Float]) -> Void)?
        private let file = URL(fileURLWithPath: "/tmp/leading-english-take.wav")
        private let isHeard: @Sendable (_ stretches: Int) async -> Void
        private let signs: AimSigns?
        private let lost: Duration?

        init(
            seconds: Double, pieces: [Int], signs: AimSigns?, lost: Duration?,
            isHeard: @escaping @Sendable (_ stretches: Int) async -> Void
        ) {
            (self.isHeard, self.signs, self.lost) = (isHeard, signs, lost)
            // Louder with each word, so that a reader can tell which ones it hears.
            samples = (0..<Int(seconds * 16_000)).map { Float($0 / 6_400 + 1) / 1_000 }
            self.pieces = pieces.map { $0 * 16_000 }
        }

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
        func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) { live = sink }
        func startRecording() async throws -> URL {
            var consumed = 0
            for (index, count) in pieces.enumerated() {
                // A stretch is over in a pause, and its words are there soon.
                sink?(Array(samples[consumed..<consumed + count]))
                await isHeard(index + 1)
                live?(Array(samples[consumed..<consumed + count]))
                consumed += count
            }
            live?(Array(samples[consumed...]))
            return file
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, Double(samples.count) / 16_000) }
        func takeBufferedSamples() async -> [Float]? { samples }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(
                url: file, duration: Double(samples.count) / 16_000, samples: samples,
                lostAudio: lost, consumedSampleCount: pieces.reduce(0, +)
            )
            recording.aimSigns = signs
            return recording
        }
        func abortRecording() async {}
        func readSamples() -> [Float] { samples }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var order: [String] { lock.withLock { all } }
        func note(_ what: String) { lock.withLock { all.append(what) } }
    }

    private struct Take {
        /// The first recognizer's text, one for each stretch.
        var first: [String]
        /// What the second one writes for a reader, by what the first one wrote there.
        var clean: @Sendable (_ first: String) -> String?
        /// The same by the number of each word it hears whole.
        var hears: (@Sendable (_ words: [Int]) -> String?)?
        /// What it writes today, word for word.
        var plain: String?
        /// Whether a second one is there for Russian, too.
        var readsRussian = false
        /// What the first one has heard when it is about to listen again.
        var heardFirst: String?
        /// Whether the first one knows the person's voice.
        var isLocked = true
        var leads = true
        /// How much the voice is the person's, where the second one listens for him
        /// because somebody else is louder.
        var likeness: Float?
        /// How much the loudest one is his.
        var loudest: Float = 0.1
        /// What it writes where it listens for him, if that is another text.
        var forHim: String?
        /// What the network said that aimed three microphones at him.
        var signs: AimSigns?
        /// How much of the sound never came.
        var lost: Duration?
        var seconds = 8.0
        var pieces: [Int] = []
        var taught: [DictionaryReplacement] = []
        var tone: ToneProfile?
        var mode = PromptMode.verbatim
        var limit = Duration.seconds(20)
        var wait: (@Sendable (_ what: String) async -> Void)?
        var isSlowAtTheEnd = false
        var cleaner: Cleaner?
    }

    /// Somebody else speaks in the take, too. It counts how often the first one is
    /// asked to read the cleaned one.
    private final class Cleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let finished = MeasurementBox<Int>()
        var delay = Duration.zero
        /// What the first one reads in the half cleaned take where it heard nobody.
        var quiet: String?
        var readsWordlessTakes: Bool { quiet != nil }
        var touchedRecognizer: Bool { false }
        func hear(_ samples: [Float]) {}
        func cancel() {}
        func hearsOthers(_ samples: [Float]) async -> Bool {
            try? await Task.sleep(for: delay)
            return true
        }
        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            finished.set((finished.get() ?? 0) + 1)
            guard let quiet, plainResult.text.isEmpty else { return nil }
            return CleanedTakeReading(
                result: ASRResult(
                    text: quiet, words: LeadingEnglishTakeTests.say(quiet), audioDuration: plainResult.audioDuration,
                    processingDuration: 0.01, usedSpeakerConditioning: true
                ),
                cleanedSamples: plainSamples
            )
        }
    }

    private struct Written: Equatable {
        var inserted: [String]
        var returns: Int
        var history: [String]
        var words: [String]
    }

    private var asked = Asked()
    private var reports: [SecondEarReport] = []
    private var history: [String] = []

    private nonisolated static func say(_ text: String) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { index, word in
            .init(text: String(word), start: Double(index) * 0.4, end: Double(index) * 0.4 + 0.3, confidence: 0.4)
        }
    }

    private func write(_ take: Take, atTheKey: () -> Void = {}) async -> Written {
        let inserter = FakeInserter()
        let calls = MeasurementBox<Int>()
        let capture = Capture(seconds: take.seconds, pieces: take.pieces, signs: take.signs, lost: take.lost) { count in
            for _ in 0..<500 where (calls.get() ?? 0) < count { try? await Task.sleep(for: .milliseconds(2)) }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let hear: @Sendable (Double) -> ASRResult = { length in
            let index = calls.get() ?? 0
            calls.set(index + 1)
            let words = Self.say(take.first[min(index, take.first.count - 1)])
            return ASRResult(
                text: words.map(\.text).joined(separator: " "), words: words, audioDuration: length,
                processingDuration: 0.01, usedSpeakerConditioning: take.isLocked
            )
        }
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in hear(take.seconds) },
            transcribeSamples: {
                let length = Double($0.count) / 16_000
                if let text = take.heardFirst {
                    FirstListen.current?.heard(ASRResult(
                        text: text, words: Self.say(text), audioDuration: length, processingDuration: 0.01,
                        usedSpeakerConditioning: take.isLocked
                    ))
                }
                return hear(length)
            },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in
                TextPipeline(
                    replacements: take.taught, allowPressReturnCommand: true, mode: take.mode, toneProfile: take.tone
                )
            }
        )
        let asked = Asked()
        self.asked = asked
        controller.secondEar = {
            let reader: SecondEarSource.Reader = { _, _ in
                asked.note("plain")
                return take.plain
            }
            var source = SecondEarSource(
                taught: take.taught, readers: take.readsRussian ? [.english: reader, .russian: reader] : [.english: reader],
                isEnglish: { !$0.contains("oui") }
            )
            source.limit = { _ in take.limit }
            guard take.leads else { return source }
            var voice: LeadingEarSource.Listener?
            if let likeness = take.likeness {
                voice = { _ in .init(mark: [1], lock: (0..<25).flatMap { _ in [2 * likeness - take.loudest, take.loudest, 0, 1] }) }
            }
            source.leadingEnglish = LeadingEnglishSource(voice: voice, hearAhead: { _, _ in }) { samples, first, person in
                let what = person != nil && take.forHim != nil ? "for him" : "clean"
                asked.note(what)
                await take.wait?(what)
                if take.isSlowAtTheEnd, asked.order.contains("key") { try? await Task.sleep(for: .seconds(30)) }
                if person != nil, let text = take.forHim { return text }
                guard let hears = take.hears else { return take.clean(first) }
                let counts = Dictionary(grouping: samples) { Int(($0 * 1_000).rounded()) - 1 }.mapValues(\.count)
                asked.note("\(samples.count / 16_000) s")
                return hears(counts.filter { $0.value > 3_200 }.keys.sorted())
            }
            source.leadingEnglish?.patience = take.limit
            return source
        }
        if let cleaner = take.cleaner { controller.voiceCleaner = { VoiceCleanerSource { cleaner } } }
        (reports, history) = ([], [])
        controller.onSecondEar = { [weak self] in self?.reports.append($0) }
        controller.onTakeFinished = { [weak self] text, _, _, _, _ in
            self?.history.append(text)
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        if take.hears != nil {
            // The person speaks for so long that all of it is read by the way. A busy
            // Mac takes a while until it begins.
            for _ in 0..<60 where asked.order.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            var before = -1
            // "clean" at the end: a reading is under way.
            while before != asked.order.count || asked.order.last == "clean" {
                before = asked.order.count
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        asked.note("key")
        atTheKey()
        controller.stop()
        await until { controller.state == .idle }
        return await Written(
            inserted: inserter.insertedTexts, returns: inserter.returnPresses, history: history,
            words: controller.lastTakeWords.map(\.text)
        )
    }

    private func until(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<4000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("it never came to that")
    }

    private func assertAsToday(_ take: Take, _ what: String, file: StaticString = #filePath, line: UInt = #line) async {
        var today = take
        today.leads = false
        let without = await write(today)
        let with = await write(take)
        XCTAssertEqual(with, without, what, file: file, line: line)
        XCTAssertEqual(reports.compactMap(\.led), [], what, file: file, line: line)
    }

    private var printer: Take {
        Take(
            first: ["um we we should call the printer tomorrow and ask about the paper"],
            clean: { _ in "We should call the printer tomorrow, and ask about the paper." },
            plain: "Um, we we should call the printer tomorrow and ask about the paper"
        )
    }

    func testOneVoiceIsWrittenForAReader() async {
        let written = await write(printer)
        XCTAssertEqual(written.inserted, ["We should call the printer tomorrow, and ask about the paper."])
        XCTAssertEqual(written.history, written.inserted)
        XCTAssertEqual(written.words.joined(separator: " "), written.inserted[0])
        XCTAssertEqual(asked.order, ["key", "clean"], "one reading")
        XCTAssertEqual(reports.map(\.led), [.led])
        var take = printer
        take.isLocked = false
        let unlocked = await write(take)
        XCTAssertEqual(unlocked, written)
    }

    /// Voice Lock keeps a stranger out of the first one's words. Without it nobody
    /// can say whose words only the second one has.
    func testWhereAStrangerSpeaksTheLocksWordsDecide() async {
        var take = printer
        let clean = "We should call the printer tomorrow, and ask about the paper."
        take.clean = { _ in clean + " Has anybody seen where the bus to the station stops?" }
        let written = await write(take)
        XCTAssertEqual(written.inserted, [clean])
        XCTAssertEqual(reports.map(\.led), [.led])
        take.isLocked = false
        await assertAsToday(take, "a stranger's words")
        XCTAssertEqual(asked.order, ["key", "clean"])
    }

    /// Three microphones were aimed at him. The first one missed half of what he said,
    /// and that isn't cut out of the text as a stranger's.
    func testAimedAtHimWhatWasWrittenForHimStands() async {
        let all = "We should call the printer tomorrow, and ask about the paper."
        var take = printer
        (take.first, take.likeness, take.loudest) = (["we should call the printer"], 0.6, 0.5)
        (take.clean, take.forHim) = ({ _ in all + " The bus stops there." }, all)
        take.signs = AimSigns([0, 0, 1, 0, 0, -3])
        let written = await write(take)
        XCTAssertEqual(written.inserted, [all])
        XCTAssertEqual(asked.order, ["key", "clean", "for him"])
        // Both heard the same: nobody waits for another reading.
        take.clean = { _ in "We should call the printer." }
        let same = await write(take)
        XCTAssertEqual(same.inserted, ["We should call the printer."])
        XCTAssertEqual(asked.order, ["key", "clean"])
        // One microphone: as ever.
        (take.clean, take.signs) = ({ _ in all + " The bus stops there." }, nil)
        let one = await write(take)
        XCTAssertEqual(one.inserted, ["We should call the printer."])
    }

    /// Both readings don't fit into the time: the one for everybody stands, cut as ever.
    func testAimedAtHimTheReadingForHimMayComeTooLate() async {
        let all = "We should call the printer tomorrow, and ask about the paper."
        var take = printer
        (take.first, take.likeness, take.loudest) = (["we should call the printer"], 0.6, 0.5)
        take.limit = .milliseconds(400)
        (take.clean, take.forHim) = ({ _ in all + " The bus stops there." }, all)
        take.signs = AimSigns([0, 0, 1, 0, 0, -3])
        take.wait = { if $0 == "for him" { try? await Task.sleep(for: .seconds(5)) } }
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["We should call the printer."])
    }

    /// A whisper with a gap in its sound isn't read as a whisper (`TwoReaders`). It is
    /// written as before, and somebody else's sentence is cut out.
    func testAimedAtHimAWhisperWithAGapIsWrittenAsEver() async {
        let all = "We should call the printer. Has anybody seen where the bus to the station stops on a Sunday?"
        var take = printer
        (take.first, take.likeness, take.loudest) = (["we should call the printer"], 0.6, 0.5)
        (take.clean, take.forHim, take.lost) = ({ _ in all }, all, .milliseconds(100))
        take.signs = AimSigns([1, 0, 0, 0, 0, -3])
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["We should call the printer."])
    }

    /// He says nothing, and others talk: whatever the second one writes, nothing goes in.
    func testAimedAtHimWhereTheFirstOneHearsNobodyNothingIsWritten() async {
        var take = printer
        (take.first, take.likeness, take.plain) = ([""], 0, "Has anybody seen where the bus stops?")
        (take.clean, take.forHim) = ({ _ in "Has anybody seen where the bus stops?" }, "Has anybody seen where the bus stops?")
        for signs in [[0, 0, 1, 0, 0, -3], [0, 0, 0, 0, 1, -20]] as [[Double]] {
            take.signs = AimSigns(signs)
            let written = await write(take)
            XCTAssertEqual(written.inserted, [])
        }
    }

    /// Whoever was asked for the whole take and wrote another one isn't asked for
    /// single words of it as well.
    func testWhereItsTextIsRefusedTheFirstOnesStandsAtOnce() async {
        var take = printer
        take.isLocked = false
        take.plain = "um we we should call the primer tomorrow and ask about the paper"
        let clean = "We should call the primer tomorrow, and ask about the paper."
        take.clean = { _ in clean + " Has anybody seen where the bus to the station stops?" }
        let written = await write(take)
        XCTAssertFalse(written.inserted.joined().contains("primer"))
        XCTAssertTrue(written.inserted.joined().contains("printer"))
        XCTAssertEqual(asked.order, ["key", "clean"])
        XCTAssertEqual(reports.map(\.led), [nil])
        XCTAssertEqual(reports.map(\.answered), [true], "it was in time, and refused")
        XCTAssertEqual(reports.map(\.changes), [0])

        // Where it only checks single words, that one is respelled.
        take.leads = false
        let checked = await write(take)
        XCTAssertTrue(checked.inserted.joined().contains("primer"))
        XCTAssertEqual(asked.order, ["key", "plain"])

        take.leads = true
        take.limit = .milliseconds(300)
        take.wait = { if $0 == "clean" { try? await Task.sleep(for: .seconds(5)) } }
        let late = await write(take)
        XCTAssertEqual(late, written)
        XCTAssertEqual(asked.order, ["key", "clean"])
        XCTAssertEqual(reports.map(\.answered), [false])
    }

    /// Three words don't say which language it is, so nobody asks for the whole take.
    /// What the first one hears later doesn't change that, and its single words are checked.
    func testWhereNobodyAskedForTheWholeTakeSingleWordsAreChecked() async {
        var take = printer
        take.isLocked = false
        take.heardFirst = "call the primer"
        let long = "um we we should call the primer tomorrow and ask about the paper"
        for (first, seconds) in [("call the primer tomorrow", 2.0), (long, 6)] {
            (take.first, take.seconds) = ([first], seconds)
            take.plain = first.replacing("primer", with: "printer")
            let written = await write(take)
            XCTAssertTrue(written.inserted.joined().contains("printer"), first)
            XCTAssertEqual(asked.order, ["key", "plain"], first)
            XCTAssertEqual(reports.map(\.changes), [1], first)
            XCTAssertEqual(reports.map(\.answered), [true], first)
        }
        // Asked without Voice Lock, and it answered nothing: that is no refusal either.
        (take.heardFirst, take.clean) = (nil, { _ in nil })
        let written = await write(take)
        XCTAssertTrue(written.inserted.joined().contains("printer"))
        XCTAssertEqual(asked.order, ["key", "clean", "plain"])

        // Under Voice Lock, a nil writer does not fall back to an unlocked single-word check.
        take.isLocked = true
        let lockedWritten = await write(take)
        XCTAssertTrue(lockedWritten.inserted.joined().contains("primer"))
        XCTAssertEqual(asked.order, ["key", "clean"])
        XCTAssertEqual(reports.map(\.answered), [false])
    }

    /// Point 4: ordinary single-word checking runs only when the whole-take English
    /// writer was never asked — never after it was asked and returned `nil`.
    private func checkEnglishWriterFallback(
        _ first: String,
        earlier: String? = nil,
        whole: String?,
        plain: String,
        locked: Bool = false,
        delay: Duration = .zero,
        shouldAsk: Bool,
        shouldCheck: Bool,
        expected: String
    ) async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.2, count: 32_000))
        let wrote = MeasurementBox<Bool>(), checked = MeasurementBox<Bool>()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                if let earlier {
                    FirstListen.current?.heard(ASRResult(
                        text: earlier,
                        words: Self.say(earlier),
                        audioDuration: 2,
                        processingDuration: 0.01,
                        usedSpeakerConditioning: locked
                    ))
                }
                return ASRResult(
                    text: first,
                    words: Self.say(first),
                    audioDuration: 2,
                    processingDuration: 0.01,
                    usedSpeakerConditioning: locked
                )
            },
            inserter: paste,
            overlay: FakeOverlay(),
            sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { _, _ in
                    checked.set(true)
                    try? await Task.sleep(for: delay)
                    return plain
                }],
                isEnglish: { _ in true }
            )
            source.leadingEnglish = LeadingEnglishSource { _, _ in
                wrote.set(true)
                return whole
            }
            return source
        }
        var saved = [String]()
        controller.onTakeFinished = { text, _, _, _, _ in
            saved.append(text)
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<500 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .listening)
        let start = ContinuousClock.now
        controller.stop()
        for _ in 0..<900 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        let elapsed = start.duration(to: .now)
        XCTAssertEqual(controller.state, .idle)
        let output = await paste.insertedTexts
        XCTAssertEqual(saved, output)
        XCTAssertEqual(wrote.get() == true, shouldAsk, "writer \(elapsed)")
        XCTAssertEqual(checked.get() == true, shouldCheck, "check \(elapsed)")
        XCTAssertTrue(output.joined().lowercased().contains(expected), "pasted \(output) in \(elapsed)")
    }

    func testUnaskedEnglishWriterCanFixWrongWord() async throws {
        try await checkEnglishWriterFallback(
            "call the primer tomorrow",
            earlier: "call the primer",
            whole: nil,
            plain: "call the printer tomorrow",
            shouldAsk: false,
            shouldCheck: true,
            expected: "printer"
        )
    }

    func testEnglishWriterFallbackPureTable() {
        let cases: [(EnglishWriterFallback, Bool?)] = [
            (.neverAsked, nil),
            (.askedSilent(inTime: true, isLocked: false), nil),
            (.askedSilent(inTime: true, isLocked: true), false),
            (.askedSilent(inTime: false, isLocked: false), false),
            (.askedSilent(inTime: false, isLocked: true), false),
            (.askedDisagreed, true),
            (.askedAgreed, true),
        ]
        for (state, expected) in cases {
            XCTAssertEqual(state.firstStandsInTime, expected, "\(state)")
        }
    }

    func testUnlockedNilEnglishWriterStillAllowsSingleWordCorrection() async throws {
        try await checkEnglishWriterFallback(
            "um we we should call the primer tomorrow and ask about the paper",
            whole: nil,
            plain: "um we we should call the printer tomorrow and ask about the paper",
            locked: false,
            shouldAsk: true,
            shouldCheck: true,
            expected: "printer"
        )
    }

    func testRefusedEnglishWriterStillKeepsCorrectWord() async throws {
        try await checkEnglishWriterFallback(
            "call the printer tomorrow",
            whole: "A big yellow boat is down the road behind the house.",
            plain: "call the primer tomorrow",
            shouldAsk: true,
            shouldCheck: false,
            expected: "printer"
        )
    }

    func testLockedNilEnglishWriterDoesNotReplaceOwnersWord() async throws {
        try await checkEnglishWriterFallback(
            "call the printer tomorrow",
            whole: nil,
            plain: "call the primer tomorrow",
            locked: true,
            shouldAsk: true,
            shouldCheck: false,
            expected: "printer"
        )
    }

    /// The one for English writes no Russian take, and the check of its words stays.
    func testARussianTakeKeepsTheCheckOfItsWords() async {
        var take = printer
        take.isLocked = false
        take.readsRussian = true
        take.first = ["завтра надо позвонить в типографию и спросить про бомагу для листовок"]
        take.plain = "завтра надо позвонить в типографию и спросить про бумагу для листовок"
        let written = await write(take)
        XCTAssertTrue(written.inserted.joined().contains("бумагу"))
        XCTAssertEqual(asked.order.last, "plain")
        XCTAssertEqual(reports.map(\.language), [.russian])
        XCTAssertEqual(reports.map(\.changes), [1])
    }

    /// Once it has learned the person's voice, it says itself whose words they are.
    func testWhereItKnowsTheVoiceItsWordsAreHis() async {
        var take = printer
        take.clean = { _ in "We should call the printer tomorrow, and ask about the paper and also the blue folders." }
        take.likeness = 0.6
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["We should call the printer tomorrow, and ask about the paper and also the blue folders."])

        take.clean = { _ in "" }
        take.likeness = 0.1
        let others = await write(take)
        XCTAssertEqual(others.inserted, [])
        XCTAssertEqual(others.history, [""], "the sound stays in History")
        XCTAssertEqual(reports.map(\.led), [.stranger])

        take.likeness = 0.6
        await assertAsToday(take, "it heard nobody where he spoke")
    }

    func testAPersonWhoWantsEveryWordKeepsThem() async {
        var take = printer
        take.tone = .literal
        await assertAsToday(take, "word for word")
        XCTAssertEqual(asked.order, ["key", "plain"], "single words are still checked")
        XCTAssertFalse(asked.order.contains("clean"))
    }

    func testAnotherLanguageIsTodays() async {
        var take = printer
        take.first = ["oui on va appeler l'imprimeur demain"]
        await assertAsToday(take, "French")
        take = printer
        take.clean = { _ in "oui" }
        await assertAsToday(take, "it answers in French")
    }

    func testWhereItFailsTheTakeIsTodays() async {
        var take = printer
        for answer in [nil, "", "We should call."] {
            take.clean = { _ in answer }
            await assertAsToday(take, answer ?? "nothing")
        }
        take = printer
        take.limit = .milliseconds(300)
        take.wait = { if $0 == "clean" { try? await Task.sleep(for: .seconds(5)) } }
        let began = ContinuousClock.now
        let written = await write(take)
        XCTAssertEqual(reports.compactMap(\.led), [])
        XCTAssertEqual(written.inserted.count, 1)
        XCTAssertLessThan(began.duration(to: .now), .seconds(4), "late is late")
    }

    // MARK: What acts on the person's behalf

    func testSpokenCommandsWorkOnItsText() async {
        var take = printer
        take.first = ["um call the the printer, new line"]
        take.clean = { _ in "Call the printer. New line." }
        var written = await write(take)
        XCTAssertEqual(written.inserted, ["Call the printer.\n"])
        XCTAssertEqual(reports.map(\.led), [.led])
        take.first = ["um call the the printer. press enter."]
        take.clean = { _ in "Call the printer. Press enter." }
        written = await write(take)
        XCTAssertEqual(written.inserted, ["Call the printer."])
        XCTAssertEqual(written.returns, 1)
        // Where it doesn't hear the command, or hears one nobody gave, today's text goes in.
        take.clean = { _ in "Call the printer, press the enter." }
        await assertAsToday(take, "the command is gone")
        take.first = ["call the printer and ask about the paper"]
        take.clean = { _ in "Call the printer and ask about the paper. Press enter." }
        await assertAsToday(take, "a command nobody gave")
    }

    func testTheDictionaryKeepsItsNames() async {
        var take = printer
        take.taught = [DictionaryReplacement(spoken: "jana", written: "Zhanna", inflects: false)]
        take.first = ["please ask jana about the paper"]
        take.clean = { _ in "Please ask Yana about the paper." }
        let written = await write(take)
        XCTAssertEqual(written.inserted, ["Please ask Zhanna about the paper."])
    }

    // MARK: Long takes

    /// Sentences of ten words and four seconds, cut every twenty seconds while the person spoke.
    private func ramble(_ sentences: Int, pieces: [Int]) -> (take: Take, text: String) {
        let papers = ["red", "blue", "green", "white", "black", "brown", "pink", "gray", "orange", "purple",
                      "yellow", "silver", "golden", "violet", "plain", "thick", "thin", "glossy", "matte", "rough"]
        let all = (0..<sentences).map { "Then the \(papers[$0 % 20]) paper goes to the shop there today." }
        let said: (ArraySlice<String>) -> String = { $0.joined(separator: " ").lowercased().replacing(".", with: "") }
        var take = printer
        take.seconds = Double(sentences * 4)
        take.pieces = pieces
        let each = pieces.isEmpty ? sentences : 5
        take.first = stride(from: 0, to: sentences, by: each).map { said(all[$0..<min($0 + each, sentences)]) }
        // It ends whatever it hears with a full stop and begins it with a capital.
        let words = all.joined(separator: " ").split(separator: " ").map(String.init)
        take.hears = { heard in
            let text = heard.map { words[$0] }.joined(separator: " ")
            guard let capital = text.first?.uppercased() else { return "" }
            return capital + text.dropFirst() + (text.hasSuffix(".") ? "" : ".")
        }
        return (take, all.joined(separator: " "))
    }

    /// With pauses and without one, half a minute or four.
    func testALongTakeIsWrittenWhileThePersonSpeaks() async {
        for (sentences, pieces) in [(8, []), (20, [20, 20, 20]), (60, Array(repeating: 20, count: 11)), (30, [])] {
            let (take, text) = ramble(sentences, pieces: pieces)
            let written = await write(take)
            if pieces.isEmpty {
                // Nobody knows the sentences yet where it is cut, and a pause alone
                // is no end of one.
                XCTAssertEqual(written.inserted.map(plain), [plain(text)], "\(sentences): \(asked.order)")
            } else {
                XCTAssertEqual(written.inserted, [text], "\(sentences) \(pieces): \(asked.order)")
            }
            XCTAssertEqual(reports.map(\.led), [.led])
            let read = asked.order.compactMap { $0.hasSuffix(" s") ? Int($0.dropLast(2)) : nil }
            XCTAssertLessThanOrEqual(read.max() ?? 0, 16, "never much at once: \(read)")
            let after = asked.order.drop { $0 != "key" }
            XCTAssertLessThanOrEqual(after.count { $0 == "clean" }, 1, "little is left: \(asked.order)")
        }
    }

    /// What isn't read in time the first one has written, and only that.
    func testOnlyThePieceThatIsLateIsTheFirstOnes() async {
        let (paused, text) = ramble(22, pieces: [20, 20, 20, 20])
        var take = paused
        take.limit = .milliseconds(600)
        take.isSlowAtTheEnd = true
        let written = await write(take)
        XCTAssertEqual(reports.map(\.led), [.repaired], "\(asked.order)")
        XCTAssertNotEqual(written.inserted, [text])
        XCTAssertEqual(written.inserted.first?.prefix(80), text.prefix(80))
        XCTAssertEqual(written.inserted.map(plain), [plain(text)], "every word is there")
    }

    /// Over half a minute that takes longer than a person waits.
    func testALongTakeIsNotReadOnceMoreByTheFirstOne() async {
        let (paused, text) = ramble(22, pieces: [20, 20, 20, 20])
        var long = paused
        (long.cleaner, long.limit, long.isSlowAtTheEnd) = (Cleaner(), .milliseconds(600), true)
        let written = await write(long)
        XCTAssertNil(long.cleaner?.finished.get())
        XCTAssertEqual(written.inserted.map(plain), [plain(text)], "every word is there")

        var short = printer
        (short.cleaner, short.clean) = (Cleaner(), { _ in nil })
        _ = await write(short)
        XCTAssertEqual(short.cleaner?.finished.get(), 1)
    }

    /// The look at the voices of a long take may be late, too. The person waits once.
    func testOfALongTakeAPersonWaitsOnce() async {
        let (paused, text) = ramble(22, pieces: [20, 20, 20, 20])
        var take = paused
        (take.cleaner, take.limit, take.isSlowAtTheEnd) = (Cleaner(), .seconds(3), true)
        take.cleaner?.delay = .seconds(2)
        let key = MeasurementBox<ContinuousClock.Instant>()
        let written = await write(take) { key.set(.now) }
        XCTAssertLessThan(key.get()?.duration(to: .now) ?? .seconds(60), .milliseconds(4_300))
        XCTAssertEqual(written.inserted.map(plain), [plain(text)], "every word is there")
    }

    private func plain(_ text: String) -> String { text.lowercased().replacing(".", with: "") }

    /// The person may have been too quiet beside others: only where the half cleaned
    /// take has English words is anybody else asked.
    func testATakeWithoutWordsIsReadOnceMoreHalfCleaned() async {
        let quiet = "we should call the printer tomorrow", clean = "We should call the printer tomorrow."
        for (what, heard, second, inserted, reads, notes) in [
            ("not in use", String?.none, Optional(clean), [String](), Int?.none, 0),
            ("he was too quiet", quiet, clean, [clean], 1, 1),
            ("the second one fails", quiet, nil, ["We should call the printer tomorrow"], 1, 1),
            ("nobody there either", "", clean, [], 1, 0),
            ("a language nobody has counted", "мы завтра утром идём в магазин", clean, [], 1, 0),
        ] {
            let cleaner = Cleaner()
            cleaner.quiet = heard
            var take = Take(first: [""], clean: { _ in second })
            take.cleaner = cleaner
            let written = await write(take)
            XCTAssertEqual(written.inserted, inserted, what)
            XCTAssertEqual(cleaner.finished.get(), reads, what)
            XCTAssertEqual(asked.order.count { $0 == "clean" }, notes, what)
        }
    }

    func testUntimedEnglishSkipsReplacementTouchingRefusedRange() async {
        let kept = "please put the violet envelope on my desk"
        let words = kept.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.6, end: Double(index) * 0.6 + 0.35)
        }
        let samples = [Float](repeating: 0.5, count: 8 * 16_000)
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "Please put the violet envelope on my desk. Cancel it." }],
            isEnglish: { _ in true }
        )
        source.leadingEnglish = LeadingEnglishSource { _, _ in
            "Please put the violet envelope on my desk. Cancel it."
        }
        let first = ASRResult(text: kept, words: words, audioDuration: 8, processingDuration: 0, usedSpeakerConditioning: true)
        let preStarted = EnglishWriting(source, samples: samples, early: nil)
        preStarted.begin(first)

        for writing in [nil, preStarted] as [EnglishWriting?] {
            let answer = await DictationController.hearAgain(SecondHearing(
                text: kept, words: words, samples: samples, stretches: [.init(range: samples.indices, text: kept)],
                early: nil, source: source, isLocked: true, pipeline: TextPipeline(), displaced: false, cleaning: nil,
                writing: writing, refused: RefusedSound(5 * 16_000 ..< 7 * 16_000)
            ))
            XCTAssertTrue(answer.run.output.text.lowercased().contains("violet envelope"), answer.run.output.text)
            XCTAssertFalse(answer.run.output.text.lowercased().contains("cancel"), answer.run.output.text)
        }
    }

    func testRefusedEnglishStreamedEndingCannotReturnThroughHelper() async throws {
        actor RefusedCuts: AudioCapturing {
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
            let samples = [Float](repeating: 0.4, count: 8 * 16_000) + [Float](repeating: 0.6, count: 9 * 16_000)
            private var sink: (@Sendable ([Float]) -> Void)?
            func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
            func startRecording() async throws -> URL {
                sink?(Array(samples.prefix(8 * 16_000)))
                sink?(Array(samples[(8 * 16_000)..<(16 * 16_000)]))
                return url
            }
            func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 17) }
            func freezeRecording() async throws -> CapturedRecording {
                CapturedRecording(url: url, duration: 17, samples: samples, consumedSampleCount: 16 * 16_000)
            }
            func abortRecording() async {}
        }

        let paste = FakeInserter()
        let wanted = "please put the violet envelope on my desk"
        let controller = DictationController(
            capture: RefusedCuts(), transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let short = samples.count == 8 * 16_000
                let text = short ? (samples.first == 0.4 ? wanted : "cancel it") : ""
                let tokens = text.split(separator: " ")
                let duration = Double(samples.count) / 16_000
                let spacing = duration / Double(max(tokens.count, 1))
                let words = tokens.enumerated().map { index, token in
                    ASRResult.Word(text: String(token), start: Double(index) * spacing, end: (Double(index) + 0.7) * spacing)
                }
                return ASRResult(text: text, words: words, audioDuration: duration, processingDuration: 0, usedSpeakerConditioning: true)
            }, inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0) }
        controller.secondEar = {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.leadingEnglish = LeadingEnglishSource { sound, _ in
                guard sound.count > 9 * 16_000 else { return nil }
                return "Please put the violet envelope on my desk. Cancel it."
            }
            return ear
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<1000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(4)) }
        controller.stop()
        for _ in 0..<1000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(4)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(pasted.count, 1)
        XCTAssertFalse(pasted.joined().lowercased().contains("cancel it"), "\(pasted)")
    }

    func testRefusedEndingCannotReturnThroughWhisperHelper() async {
        let sound = [Float](repeating: 0.1, count: 8 * 16_000)
        for (phrase, ending) in [
            ("please leave the blue parcel by the door", "cancel it"),
            ("оставь синий пакет у двери", "отмени заказ"),
            ("оставь blue parcel у двери", "отмени заказ"),
        ] {
            let words = phrase.split(separator: " ").enumerated().map { index, word in
                ASRResult.Word(text: String(word), start: Double(index) * 0.5, end: Double(index) * 0.5 + 0.35)
            }
            let helper = phrase + " " + ending
            let reader: SecondEarSource.Reader = { _, _ in helper }
            var source = SecondEarSource(taught: [], readers: [.russian: reader, .english: reader], isEnglish: { _ in true })
            source.whisperVoice = { _ in
                let steps = (0..<100).map { index in
                    WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.4, loudness: Float(index) * 0.01, isVoiced: true)
                }
                return .init(mark: [], lock: [], whisperSteps: steps)
            }
            let answer = await DictationController.hearAgain(SecondHearing(
                text: phrase, words: words, samples: sound, stretches: [.init(range: sound.indices, text: phrase)],
                early: nil, source: source, isLocked: true, pipeline: TextPipeline(), displaced: false, cleaning: nil,
                refused: RefusedSound((5 * 16_000)..<(7 * 16_000))
            ))
            XCTAssertFalse(answer.run.output.text.lowercased().contains(ending), answer.run.output.text)
        }
    }
}

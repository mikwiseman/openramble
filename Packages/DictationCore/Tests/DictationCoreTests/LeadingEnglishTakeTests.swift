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

        init(seconds: Double, pieces: [Int], isHeard: @escaping @Sendable (_ stretches: Int) async -> Void) {
            self.isHeard = isHeard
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
            CapturedRecording(
                url: file, duration: Double(samples.count) / 16_000, samples: samples,
                consumedSampleCount: pieces.reduce(0, +)
            )
        }
        func abortRecording() async {}
        func readSamples() -> [Float] { samples }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var order: [String] { lock.withLock { all } }
        /// How long the pieces were that the second one has read, in seconds.
        var read: [Int] { order.compactMap { $0.hasSuffix(" s") ? Int($0.dropLast(2)) : nil } }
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
        var seconds = 8.0
        var pieces: [Int] = []
        var taught: [DictionaryReplacement] = []
        var tone: ToneProfile?
        var mode = PromptMode.verbatim
        var limit = Duration.seconds(20)
        var wait: (@Sendable (_ what: String) async -> Void)?
        var isSlowAtTheEnd = false
        /// So many pieces are read before the key comes up. The sound of minutes is here in a
        /// moment, so a busy Mac has to be waited for, as nobody has to wait who speaks.
        var readsAhead = 0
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
        let capture = Capture(seconds: take.seconds, pieces: take.pieces) { count in
            for _ in 0..<30_000 where (calls.get() ?? 0) < count { try? await Task.sleep(for: .milliseconds(2)) }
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
                voice = { _ in .init(mark: [1], lock: (0..<25).flatMap { _ in [2 * likeness - 0.1, 0.1, 0, 1] }) }
            }
            source.leadingEnglish = LeadingEnglishSource(voice: voice, hearAhead: { _, _ in }) { samples, first, _ in
                asked.note("clean")
                await take.wait?("clean")
                if take.isSlowAtTheEnd, asked.order.contains("key") { try? await Task.sleep(for: .seconds(30)) }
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
            for _ in 0..<1_200 where asked.order.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            for _ in 0..<1_200 where asked.read.count < take.readsAhead { try? await Task.sleep(for: .milliseconds(50)) }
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
        for _ in 0..<12_000 {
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
        // In a longer take three words would leave out speech and be no measure.
        let long = "um we we should call the primer tomorrow"
        for (first, seconds) in [("call the primer tomorrow", 2.0), (long, 4)] {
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

    func testAnotherLanguageIsTodays() async {
        var take = printer
        take.first = ["oui on va appeler l'imprimeur demain"]
        await assertAsToday(take, "French")
        take = printer
        take.clean = { _ in "oui" }
        await assertAsToday(take, "it answers in French")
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
            let (spoken, text) = ramble(sentences, pieces: pieces)
            var take = spoken
            take.readsAhead = sentences * 4 / 10
            let written = await write(take)
            if pieces.isEmpty {
                // Nobody knows the sentences yet where it is cut, and a pause alone
                // is no end of one.
                XCTAssertEqual(written.inserted.map(plain), [plain(text)], "\(sentences): \(asked.order)")
            } else {
                XCTAssertEqual(written.inserted, [text], "\(sentences) \(pieces): \(asked.order)")
            }
            XCTAssertEqual(reports.map(\.led), [.led])
            XCTAssertLessThanOrEqual(asked.read.max() ?? 0, 16, "never much at once: \(asked.read)")
            let after = asked.order.drop { $0 != "key" }
            XCTAssertLessThanOrEqual(after.count { $0 == "clean" }, 1, "little is left: \(asked.order)")
        }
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
}

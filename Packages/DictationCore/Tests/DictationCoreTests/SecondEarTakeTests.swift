import XCTest
@testable import DictationCore

/// The second ear inside a dictation.
///
/// `SecondEarTests` pin the rule. These pin what the person gets: the second
/// recognizer's spelling where the rule allows it, and the first one's text
/// whenever the second fails, is late, or has no business with the take. Every
/// sentence is invented.
@MainActor
final class SecondEarTakeTests: XCTestCase {
    /// A capture with the samples in memory, which may hand parts of them over
    /// while the key is still down.
    private actor Capture: AudioCapturing {
        private let samples: [Float]
        private let pieces: [Int]
        private let fileBacked: Bool
        private var sink: (@Sendable ([Float]) -> Void)?
        private var consumed = 0
        private let file = URL(fileURLWithPath: "/tmp/second-ear-take.wav")

        init(seconds: Double, pieces: [Int], fileBacked: Bool) {
            samples = [Float](repeating: 0.5, count: Int(seconds * 16_000))
            self.pieces = pieces.map { $0 * 16_000 }
            self.fileBacked = fileBacked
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
                samples: fileBacked ? nil : samples, consumedSampleCount: consumed
            )
        }

        func abortRecording() async {}
        func readSamples() -> [Float] { samples }
    }

    /// What the second recognizer was asked, and what became of it.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [Int] = []
        private var words: [String] = []
        private var stops = 0

        var samples: [Int] { lock.withLock { counts } }
        /// What the first one wrote for the same sound.
        var told: [String] { lock.withLock { words } }
        var stopped: Int { lock.withLock { stops } }
        func ask(_ count: Int, _ first: String) { lock.withLock { counts.append(count); words.append(first) } }
        func stop() { lock.withLock { stops += 1 } }
    }

    private let inserter = FakeInserter()
    private let asked = Asked()
    private var reports: [SecondEarReport] = []

    /// A controller whose recognizer hears `first`, one text for each piece,
    /// and is unsure of every word.
    private func makeController(
        _ first: String...,
        second: String?,
        taught: [DictionaryReplacement] = [],
        seconds: Double = 5,
        pieces: [Int] = [],
        fileBacked: Bool = false,
        sure: Double? = 0.5,
        leavesYoOut: Bool = false,
        languages: Set<SecondEar.Language> = [.russian],
        isEnglish: Bool = true,
        asksTheVoice: Set<SecondEar.Language> = [],
        limit: Duration? = .seconds(20),
        read: (@Sendable () async -> Void)? = nil,
        ear: AcousticSpanScorer? = nil
    ) -> DictationController {
        let capture = Capture(seconds: seconds, pieces: pieces, fileBacked: fileBacked)
        let calls = MeasurementBox<Int>()
        let hear: @Sendable (Double) -> ASRResult = { length in
            let index = calls.get() ?? 0
            calls.set(index + 1)
            let text = first[min(index, first.count - 1)]
            let words = text.split(separator: " ").enumerated().map {
                ASRResult.Word(
                    text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.3, confidence: sure
                )
            }
            return ASRResult(text: text, words: words, audioDuration: length, processingDuration: 0.01)
        }
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in hear(seconds) },
            transcribeSamples: { hear(Double($0.count) / 16_000) },
            readSamples: { _ in await capture.readSamples() },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in
                TextPipeline(replacements: taught, context: DictationContext(leavesYoOut: leavesYoOut))
            },
            scoreSpan: ear
        )
        let asked = asked
        controller.secondEar = {
            let read: SecondEarSource.Reader = { samples, first in
                asked.ask(samples.count, first)
                await read?()
                if Task.isCancelled {
                    asked.stop()
                    return nil
                }
                return second
            }
            var source = SecondEarSource(
                taught: taught, leavesYoOut: leavesYoOut, asksTheVoice: asksTheVoice,
                readers: Dictionary(uniqueKeysWithValues: languages.map { ($0, read) }), isEnglish: { _ in isEnglish }
            )
            if let limit { source.limit = { _ in limit } }
            return source
        }
        controller.onSecondEar = { [weak self] in self?.reports.append($0) }
        return controller
    }

    private func until(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<12_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("it never came to that")
    }

    private func dictate(_ controller: DictationController) async -> String? {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.state == .idle }
        return await inserter.insertedTexts.last
    }

    // MARK: What it changes

    func testAWordTheFirstWasUnsureOfIsRespelled() async {
        let text = await dictate(makeController("мы идем в магозин утром", second: "Мы идём в магазин утром."))
        XCTAssertEqual(text, "Мы идём в магазин утром")
        XCTAssertEqual(asked.samples, [5 * 16_000])
        XCTAssertEqual(asked.told, ["мы идем в магозин утром"])
        XCTAssertEqual(reports.map(\.changes), [1])
        XCTAssertEqual(reports.map(\.answered), [true])
        XCTAssertEqual(reports.map(\.audio), [.seconds(5)])
    }

    /// Without a second one, and without knowing how sure the first was, the
    /// text is what it always was.
    func testSwitchedOffNothingIsAskedAndNothingChanges() async {
        let controller = makeController("мы идем в магозин утром", second: "мы идем в магазин утром")
        controller.secondEar = { nil }
        let text = await dictate(controller)
        XCTAssertEqual(text, "Мы идём в магозин утром")
        XCTAssertEqual(asked.samples, [])
        XCTAssertEqual(reports, [])
    }

    func testWordsWhoseCertaintyIsUnknownStay() async {
        let text = await dictate(makeController("мы идем в магозин утром", second: "мы идем в магазин утром", sure: nil))
        XCTAssertEqual(text, "Мы идём в магозин утром")
    }

    /// A piece recognized while the person still spoke, and the rest after it:
    /// the second one hears the whole take.
    func testATakeRecognizedWhileItWasSpokenIsRespelledAsAWhole() async {
        let text = await dictate(makeController(
            "мы идем в магозин", "а потом в библатеку",
            second: "мы идем в магазин а потом в библиотеку", seconds: 12, pieces: [7]
        ))
        XCTAssertEqual(text, "Мы идём в магазин а потом в библиотеку")
        XCTAssertEqual(asked.samples, [12 * 16_000])
        XCTAssertEqual(asked.told, ["мы идем в магозин а потом в библатеку"])
        XCTAssertEqual(reports.map(\.changes), [2])
    }

    /// Every word was there before the key went up. The text still waits for the
    /// second one, and goes in once.
    func testATakeThatWasReadBeforeTheKeyWentUpIsWrittenOnce() async {
        let text = await dictate(makeController(
            "мы идем в магозин", "а потом в библатеку",
            second: "мы идем в магазин а потом в библиотеку", seconds: 12, pieces: [7, 5],
            read: { try? await Task.sleep(for: .milliseconds(100)) }
        ))
        XCTAssertEqual(text, "Мы идём в магазин а потом в библиотеку")
        let all = await inserter.insertedTexts
        XCTAssertEqual(all, ["Мы идём в магазин а потом в библиотеку"])
        XCTAssertEqual(asked.samples, [12 * 16_000])
    }

    /// Who writes "еще" gets no "чёрный" from it either, but a name they taught
    /// with ё keeps it.
    func testAPersonWhoLeavesYoOutGetsNoneFromIt() async {
        let first = "вот чюрный дом сименова", second = "Вот чёрный дом Семёнова."
        let with = await dictate(makeController(first, second: second))
        XCTAssertEqual(with, "Вот чёрный дом Семёнова")
        let without = await dictate(makeController(first, second: second, leavesYoOut: true))
        XCTAssertEqual(without, "Вот черный дом Семенова")
        let taught = DictionaryReplacement(spoken: "Семёнов", written: "Семёнов", allowsPhoneticMatching: false)
        let named = await dictate(makeController(first, second: second, taught: [taught], leavesYoOut: true))
        XCTAssertEqual(named, "Вот черный дом Семёнова")
    }

    // MARK: The first one as the judge

    /// One that writes down strangers and noise as well is heard only where the first
    /// one decides by ear, and has no word of its own anywhere.
    func testOneThatNeverWritesAloneIsAlwaysJudgedByEar() {
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in "да" }])
        XCTAssertNotNil(source.aloneInRussian)
        XCTAssertEqual(source.asksTheVoice, [])
        source.russianNeverWritesAlone = true
        XCTAssertNil(source.aloneInRussian)
        XCTAssertEqual(source.asksTheVoice, [.russian])
        XCTAssertEqual(source.language(of: "мы идем домой"), .russian)
    }

    /// The same take three times: "школу" and "магазин" don't sound alike, so
    /// only the ear can tell. It is asked away from the main thread, because it
    /// waits for the engine.
    func testTheFirstOneDecidesByEar() async {
        let first = "мы идем в школу утром", second = "Мы идём в магазин утром."
        let onMain = MeasurementBox<Bool>()
        let near: AcousticSpanScorer = { _, _, _ in
            onMain.set(onMain.get() == true || Thread.isMainThread)
            return -1
        }
        let asked = await dictate(makeController(first, second: second, asksTheVoice: [.russian], ear: near))
        XCTAssertEqual(asked, "Мы идём в магазин утром")
        XCTAssertEqual(onMain.get(), false)
        XCTAssertEqual(reports.map(\.changes), [1])
        XCTAssertNotNil(reports.last?.decided)

        let far: AcousticSpanScorer = { text, _, _ in text.contains("школу") ? -1 : -3 }
        let refused = await dictate(makeController(first, second: second, asksTheVoice: [.russian], ear: far))
        XCTAssertEqual(refused, "Мы идём в школу утром")

        let switchedOff = await dictate(makeController(first, second: second, ear: near))
        XCTAssertEqual(switchedOff, "Мы идём в школу утром")
        let onlyInEnglish = await dictate(makeController(first, second: second, asksTheVoice: [.english], ear: near))
        XCTAssertEqual(onlyInEnglish, "Мы идём в школу утром")
        XCTAssertEqual(reports.suffix(2).map(\.decided), [nil, nil])
    }

    /// Each language is switched on by itself. Where the ear is on for Russian
    /// only, an English take is written by the text rule, and the engine isn't
    /// asked anything.
    func testTheEarForRussianLeavesEnglishToTheRule() async {
        let first = "we will all eat at noon", second = "stop will all eat at noon"
        let questions = MeasurementBox<Int>()
        let near: AcousticSpanScorer = { _, _, _ in
            questions.set((questions.get() ?? 0) + 1)
            return -1
        }
        func take(_ languages: Set<SecondEar.Language>) async -> String? {
            await dictate(makeController(
                first, second: second, languages: [.russian, .english], asksTheVoice: languages, ear: near
            ))
        }
        let russian = await take([.russian])
        XCTAssertEqual(russian, "We will all eat at noon")
        XCTAssertNil(questions.get())
        XCTAssertEqual(reports.map(\.language), [.english])
        XCTAssertEqual(reports.map(\.decided), [nil])

        // The same take does tell the two apart.
        let english = await take([.english])
        XCTAssertEqual(english, "Stop will all eat at noon")
    }

    /// The engine has only its last piece at hand, so the words decide as they
    /// do without an ear.
    func testATakeReadInPiecesIsNotScored() async {
        let text = await dictate(makeController(
            "мы идем в магозин", "а потом в школу",
            second: "мы идем в магазин а потом в библиотеку", seconds: 12, pieces: [7],
            asksTheVoice: [.russian], ear: { _, _, _ in -1 }
        ))
        XCTAssertEqual(text, "Мы идём в магазин а потом в школу")
    }

    /// When the engine's last run is no longer the sound that counted, no
    /// scorer is given and the take falls back to the text rule in both
    /// languages rather than listening in the wrong sound.
    func testWithoutAScorerTheTextRuleStandsInBothLanguages() async {
        let russian = await dictate(makeController(
            "мы идем в школу утром", second: "мы идем в магазин утром",
            languages: [.russian], asksTheVoice: [.russian], ear: nil
        ))
        XCTAssertEqual(russian, "Мы идём в школу утром")
        let english = await dictate(makeController(
            "we will all eat at noon", second: "stop will all eat at noon",
            languages: [.english], asksTheVoice: [.english], ear: nil
        ))
        XCTAssertEqual(english, "We will all eat at noon")
        XCTAssertEqual(reports.map(\.decided), [nil, nil])
    }

    // MARK: Each language has its own

    func testAnEnglishTakeAsksTheOneForEnglish() async {
        let controller = makeController(
            "we meet at the harber tomorrow", second: "We meet at the harbor tomorrow.", languages: [.english]
        )
        let text = await dictate(controller)
        XCTAssertEqual(text, "We meet at the harbor tomorrow")
        XCTAssertEqual(reports.map(\.language), [.english])
        XCTAssertEqual(reports.map(\.changes), [1])
    }

    /// The person has one language's second recognizer and dictates in another.
    func testALanguageWithoutOneAsksNobody() async {
        let english = await dictate(makeController(
            "we meet at the harber tomorrow", second: "we meet at the harbor tomorrow", languages: [.russian]
        ))
        XCTAssertEqual(english, "We meet at the harber tomorrow")
        let russian = await dictate(makeController(
            "мы идем в магозин утром", second: "мы идем в магазин утром", languages: [.english]
        ))
        XCTAssertEqual(russian, "Мы идём в магозин утром")
        XCTAssertEqual(asked.samples, [])
        XCTAssertEqual(reports, [])
    }

    func testAnotherLanguageInLatinLettersAsksNobody() async {
        let text = await dictate(makeController(
            "wir treffen uns am hafn morgen", second: "we're treating us on heaven morning",
            languages: [.russian, .english], isEnglish: false
        ))
        XCTAssertEqual(text, "Wir treffen uns am hafn morgen")
        XCTAssertEqual(asked.samples, [])
    }

    /// One recognizer at most is asked about a take, also in two languages.
    func testATakeInTwoLanguagesIsRussians() async {
        let text = await dictate(makeController(
            "открой harber и магозин", second: "открой харбор и магазин", languages: [.russian, .english]
        ))
        XCTAssertEqual(text, "Открой harber и магазин")
        XCTAssertEqual(reports.map(\.language), [.russian])
        XCTAssertEqual(asked.samples.count, 1)
    }

    // MARK: What it may not change

    func testAWordThePersonTaughtStays() async {
        let taught = DictionaryReplacement(spoken: "магозин", written: "Магозин")
        let text = await dictate(makeController(
            "мы идем в магозин на олицу", second: "мы идем в магазин на улицу", taught: [taught]
        ))
        XCTAssertEqual(text, "Мы идём в Магозин на улицу")
    }

    /// "Комит" is no entry by itself. The dictionary's own guess makes it the
    /// taught word, and a guess it made is kept like one.
    func testAWordTheDictionaryPutInStays() async {
        let taught = DictionaryReplacement(spoken: "кубернетес", written: "Kubernetes")
        let first = "мы ставим кубернетис на сервир"
        XCTAssertEqual(
            TextPipeline(replacements: [taught]).process(first).text, "Мы ставим Kubernetes на сервир",
            "the test needs a word the dictionary guesses"
        )
        let text = await dictate(makeController(first, second: "мы ставим кабинетик на сервер", taught: [taught]))
        XCTAssertEqual(text, "Мы ставим Kubernetes на сервер")
    }

    /// The second one writes the word the entry waits for, and the dictionary
    /// turns it into the name.
    func testANameItWritesGoesThroughTheDictionary() async {
        let taught = DictionaryReplacement(
            spoken: "жорж", written: "Георгий Иванович", inflects: false, allowsPhoneticMatching: false
        )
        XCTAssertEqual(
            TextPipeline(replacements: [taught]).process("позвони жоржо завтра").text, "Позвони жоржо завтра",
            "the test needs a word the dictionary does not know"
        )
        let text = await dictate(makeController(
            "позвони жоржо завтра", second: "позвони жорж завтра", taught: [taught]
        ))
        XCTAssertEqual(text, "Позвони Георгий Иванович завтра")
    }

    func testTheCommandAtTheEndStays() async {
        let text = await dictate(makeController(
            "мы идем в магозин новая строка", second: "мы идем в магазин новая строчка"
        ))
        XCTAssertEqual(text, "Мы идём в магазин\n")
    }

    /// And none may appear that the person did not say.
    func testNoCommandComesFromTheSecondOne() {
        let first = "мы идем туда новая страка", pipeline = TextPipeline()
        XCTAssertFalse(SecondEarSource.mayReplace(
            pipeline.run(first), of: first, by: pipeline.run("мы идем туда новая строка")
        ))
        XCTAssertTrue(SecondEarSource.mayReplace(
            pipeline.run(first), of: first, by: pipeline.run("мы идем туда новая страница")
        ))
    }

    /// A spoken "new line" breaks the text in its middle as well: the second
    /// one neither adds such a break nor takes one away.
    func testNoLineBreakInTheMiddleComesOrGoes() {
        let pipeline = TextPipeline(mode: .prose)
        for (said, misheard) in [
            ("мы идем туда новая строка потом домой", "мы идем туда новая страка потом домой"),
            ("мы идем туда новый абзац потом домой", "мы идем туда новый абзатц потом домой"),
        ] {
            let with = pipeline.run(said), without = pipeline.run(misheard)
            XCTAssertTrue(with.output.text.dropLast().contains(where: \.isNewline), said)
            XCTAssertFalse(without.output.text.contains(where: \.isNewline), misheard)
            XCTAssertFalse(SecondEarSource.mayReplace(without, of: misheard, by: with), "a break nobody said")
            XCTAssertFalse(SecondEarSource.mayReplace(with, of: said, by: without), "a break that was said is gone")
        }
        // The same break in both, and another word put right.
        let first = "мы идем в магозин новая строка потом домой"
        XCTAssertTrue(SecondEarSource.mayReplace(
            pipeline.run(first), of: first, by: pipeline.run("мы идем в магазин новая строка потом домой")
        ))
    }

    /// "Forget this" and "scratch that" take a sentence away: the second one
    /// neither says so for the person nor keeps them from saying it.
    func testNoSentenceIsTakenBackOnTheSecondOnesWord() {
        for (pipeline, said, misheard) in [
            (TextPipeline(), "Запиши адрес. Забудь это. Жди осень.", "Запиши адрес. Забудь лето. Жди осень."),
            (TextPipeline(), "Take the bus. Scratch that. Take the train.", "Take the bus. Scratch hat. Take the train."),
        ] {
            let with = pipeline.run(said), without = pipeline.run(misheard)
            XCTAssertLessThan(with.output.text.count, without.output.text.count, "a sentence is gone")
            XCTAssertFalse(SecondEarSource.mayReplace(without, of: misheard, by: with))
            XCTAssertFalse(SecondEarSource.mayReplace(with, of: said, by: without))
        }
        // It is taken back in both, and another word is put right.
        let first = "Идем в магозин. Забудь это. Жди осень.", pipeline = TextPipeline()
        XCTAssertTrue(SecondEarSource.mayReplace(
            pipeline.run(first), of: first, by: pipeline.run("Идем в магазин. Забудь это. Жди осень.")
        ))
    }

    func testASecondReadingWithAHesitationCannotEraseASentence() async {
        let original = "Take the bus. Scratch, uh, hat. Take the train."
        let command = "Take the bus. Scratch, uh, that. Take the train."
        let pipeline = TextPipeline()
        XCTAssertEqual(pipeline.process(command).text, "Take the train.")
        XCTAssertFalse(SecondEarSource.mayReplace(pipeline.run(original), of: original, by: pipeline.run(command)))
        let inserted = await dictate(makeController(original, second: command, languages: [.english]))
        XCTAssertEqual(inserted, pipeline.process(original).text)
        XCTAssertEqual(asked.samples, [5 * 16_000])
    }

    func testASecondReadingCannotMoveATakeBackToAnotherSentence() async {
        let first = "Запиши адрес. Забудь это. Запиши время. Забудь, эм, лето. Жди осень."
        let other = "Запиши адрес. Забудь лето. Запиши время. Забудь, эм, это. Жди осень."
        let pipeline = TextPipeline()
        XCTAssertFalse(SecondEarSource.mayReplace(pipeline.run(first), of: first, by: pipeline.run(other)))
        let inserted = await dictate(makeController(first, second: other))
        XCTAssertEqual(inserted, pipeline.process(first).text)
        XCTAssertEqual(reports.map(\.changes), [0])
    }

    func testASecondReadingCannotMoveAStopBeforeATakeBack() async {
        // Both commands open sentence three, but only the second would take back "сиводня".
        let first = "Купи молако сиводня. Па звани маме. Забудь это. Жди осень."
        let other = "Купи молоко. Сегодня позвони маме. Забудь это. Жди осень."
        let pipeline = TextPipeline()
        XCTAssertFalse(SecondEarSource.mayReplace(pipeline.run(first), of: first, by: pipeline.run(other)))
        let inserted = await dictate(makeController(first, second: other))
        XCTAssertEqual(inserted, pipeline.process(first).text)
        XCTAssertEqual(reports.map(\.changes), [0])
    }

    func testATextMayNotVanish() {
        let first = "ама", pipeline = TextPipeline()
        XCTAssertFalse(SecondEarSource.mayReplace(pipeline.run(first), of: first, by: pipeline.run("")))
    }

    // MARK: When it fails

    func testAnEarThatFailsLeavesTheFirstText() async {
        let text = await dictate(makeController("мы идем в магозин утром", second: nil))
        XCTAssertEqual(text, "Мы идём в магозин утром")
        XCTAssertEqual(reports.map(\.answered), [false])
        XCTAssertEqual(reports.map(\.changes), [0])
    }

    func testAnEarThatHearsSomethingElseLeavesTheFirstText() async {
        for other in ["", " ", "здесь говорят совсем о другом и другие люди"] {
            let text = await dictate(makeController("мы идем в магозин утром", second: other))
            XCTAssertEqual(text, "Мы идём в магозин утром", other)
        }
    }

    /// It never answers and does not listen when told to stop. The person
    /// waits for the limit and not for it.
    func testAnEarThatNeverAnswersIsLeftBehind() async {
        let stuck = Gate()
        let controller = makeController(
            "мы идем в магозин утром", second: "мы идем в магазин утром",
            limit: nil
        ) {
            await stuck.pass()
        }
        let started = ContinuousClock.now
        let text = await dictate(controller)
        let waited = started.duration(to: .now)
        await stuck.open()
        XCTAssertEqual(text, "Мы идём в магозин утром")
        XCTAssertEqual(reports.map(\.answered), [false])
        XCTAssertGreaterThanOrEqual(waited, SecondEarSource.limit(forSamples: 5 * 16_000))
        XCTAssertLessThan(waited, .seconds(20))
    }

    func testTheLimitGrowsWithTheTake() {
        XCTAssertEqual(SecondEarSource.limit(forSamples: 5 * 16_000), .milliseconds(900))
        XCTAssertEqual(SecondEarSource.limit(forSamples: 30 * 16_000), .milliseconds(1900))
    }

    /// Escape while it reads: nothing is written, and it is told to stop.
    func testACancelledTakeStopsIt() async {
        let controller = makeController("мы идем в магозин утром", second: "мы идем в магазин утром") {
            try? await Task.sleep(for: .seconds(30))
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        let asked = asked
        await until { !asked.samples.isEmpty }
        controller.cancel()
        await until { asked.stopped == 1 }
        await until { controller.state == .idle }
        try? await Task.sleep(for: .milliseconds(50))
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
    }

    // MARK: Takes that are not for it

    func testAnotherLanguageIsNotForIt() async {
        let text = await dictate(makeController("we go to the shop", second: "ви гоу ту зе шоп"))
        XCTAssertEqual(text, "We go to the shop")
        XCTAssertEqual(asked.samples, [])
    }

    func testALongTakeIsNotForIt() async {
        _ = await dictate(makeController("мы идем в магозин", second: "мы идем в магазин", seconds: 30))
        XCTAssertEqual(asked.samples.count, 1)
        let text = await dictate(makeController("мы идем в магозин", second: "мы идем в магазин", seconds: 30.1))
        XCTAssertEqual(text, "Мы идём в магозин")
        XCTAssertEqual(asked.samples.count, 1)
    }

    func testATakeThatIsOnlyInItsFileIsNotForIt() async {
        let text = await dictate(makeController("мы идем в магозин", second: "мы идем в магазин", fileBacked: true))
        XCTAssertEqual(text, "Мы идём в магозин")
        XCTAssertEqual(asked.samples, [])
    }

    /// The filter took somebody else's words out. The second one hears
    /// everybody, so it is not asked about such a take.
    func testATakeWithWordsLeftOutIsNotForIt() async {
        let controller = makeController("мы идем в магозин а ты куда", second: "мы идем в магазин а ты куда")
        controller.filterVoiceLockWords = { _, _ in .keepSubset(keptIndices: [0, 1, 2, 3]) }
        let text = await dictate(controller)
        XCTAssertEqual(text, "Мы идём в магозин")
        XCTAssertEqual(asked.samples, [])
    }

    func testATakeTheFilterLetsThroughIsForIt() async {
        let controller = makeController("мы идем в магозин", second: "мы идем в магазин")
        controller.filterVoiceLockWords = { words, _ in .keepSubset(keptIndices: Array(words.indices)) }
        let text = await dictate(controller)
        XCTAssertEqual(text, "Мы идём в магазин")
    }
}

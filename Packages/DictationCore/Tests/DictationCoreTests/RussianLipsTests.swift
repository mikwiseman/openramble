import XCTest
@testable import DictationCore

/// When the sentence of a reader that hears and sees may stand where Ramble's Russian one stood,
/// and how it looks there.
final class RussianLipsTests: XCTestCase {
    // MARK: - What it is asked about

    func testOnlyRussianWordsAreAskedAbout() {
        XCTAssertEqual(RussianLips.words(of: "Ещё раз, кто-то ушёл — и всё!"), ["еще", "раз", "кто", "то", "ушел", "и", "все"])
        XCTAssertEqual(RussianLips.words(of: "за\u{0301}мок"), ["замок"], "an accent is no letter")
        XCTAssertEqual(RussianLips.words(of: "и\u{0306}од"), ["йод"], "a letter in two parts is one")
        for text in ["", " … ", "Открой GitHub", "Нам нужно 5 штук", "Приїхав", "hello"] {
            XCTAssertNil(RussianLips.words(of: text), text)
        }
    }

    func testAnswerCountsOnlyWithTheRightFaceAndWhereItIsClearlySurer() {
        XCTAssertTrue(RussianLips.Answer(fit: 0.2, words: ["да"], gain: 6.1).counts)
        XCTAssertFalse(RussianLips.Answer(fit: 0.2, words: ["да"], gain: 6).counts, "not surer enough")
        XCTAssertFalse(RussianLips.Answer(fit: 0.1, words: ["да"], gain: 50).counts, "somebody else's face")
        XCTAssertFalse(RussianLips.Answer(fit: 0.2, words: [], gain: 50).counts, "nothing was said")
        XCTAssertFalse(RussianLips.Answer(fit: .nan, words: ["да"], gain: 50).counts)
        XCTAssertFalse(RussianLips.Answer(fit: 0.2, words: ["да"], gain: .nan).counts)
        XCTAssertTrue(RussianLips.Answer(fit: RussianLips.alone + 0.01, words: ["да"]).standsAlone)
        XCTAssertFalse(RussianLips.Answer(fit: RussianLips.alone, words: ["да"]).standsAlone, "a mouth at rest beside a colleague")
        XCTAssertFalse(RussianLips.Answer(fit: 9).standsAlone, "nothing was said")
        XCTAssertFalse(RussianLips.Answer(fit: .nan, words: ["да"]).standsAlone)
        XCTAssertGreaterThanOrEqual(RussianLips.alone, RussianLips.fits, "never easier than beside Ramble's own words")
    }

    // MARK: - Its words in Ramble's clothes

    private func dress(_ said: String, like heard: String) -> String {
        RussianLips.dress(said.split(separator: " ").map(String.init), like: heard)
    }

    func testWordsThatBothHaveKeepTheirLookAndTheirMarks() {
        let heard = "Ну, ещё раз: «Кто-то» ушёл… Да?"
        XCTAssertEqual(dress("ну еще раз кто то ушел да", like: heard), heard)
    }

    func testAChangedWordTakesTheLetterAndTheMarksOfTheOldOne() {
        XCTAssertEqual(dress("мама мыла раму", like: "Дама мыла раму."), "Мама мыла раму.")
        XCTAssertEqual(dress("мы пришли домой вчера", like: "Мы пришли, домой завтра."), "Мы пришли, домой вчера.")
        XCTAssertEqual(dress("я видел олега там", like: "Я видел Альбу там."), "Я видел Олега там.")
    }

    func testAnAddedWordStandsBeforeTheEndOfASentence() {
        XCTAssertEqual(dress("я иду домой сейчас", like: "Я иду домой."), "Я иду домой сейчас.")
        XCTAssertEqual(dress("я иду домой ты тоже идешь", like: "Я иду. Ты тоже идёшь."), "Я иду домой. Ты тоже идёшь.")
        XCTAssertEqual(dress("я очень иду домой", like: "Я иду домой"), "Я очень иду домой")
        XCTAssertEqual(dress("и я иду", like: "Я иду."), "И я иду.")
    }

    func testAWordThatIsLeftOutLeavesTheEndOfItsSentence() {
        XCTAssertEqual(dress("я иду", like: "Я иду домой."), "Я иду.")
        XCTAssertEqual(dress("я иду ты стоишь", like: "Я иду домой. Ты стоишь."), "Я иду. Ты стоишь.")
        XCTAssertEqual(dress("иду домой", like: "Я иду домой."), "Иду домой.")
        XCTAssertEqual(dress("я иду", like: "Я иду домой"), "Я иду")
    }

    func testHalfOfAWordWithAHyphenLeavesNoHyphen() {
        XCTAssertEqual(dress("кто ушел", like: "Кто-то ушёл."), "Кто ушёл.")
        XCTAssertEqual(dress("кто бы ушел", like: "Кто-то ушёл."), "Кто бы ушёл.")
    }

    // MARK: - One take

    private final class Reader: RussianLipsReading, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [RussianLips.Take] = []
        private let answer: RussianLips.Answer?
        var takes: [RussianLips.Take] { lock.withLock { asked } }

        init(_ answer: RussianLips.Answer?) { self.answer = answer }

        func read(_ take: RussianLips.Take) async -> RussianLips.Answer? {
            lock.withLock { asked.append(take) }
            return answer
        }
    }

    private let sound = [Float](repeating: 0.5, count: 32_000)
    private let rows = EncoderTapFrames(frames: Array(repeating: 1, count: 25 * 1024), frameCount: 25, dim: 1024)

    private func film(seenFor pictures: Int = 50) -> LipCutTakeSnapshot {
        LipCutTakeSnapshot(
            cameraUID: "fake", audioStartTimestamp: 100, audioEndTimestamp: 102,
            cuts: (0..<50).map { index in
                guard index < pictures else { return .unseen(at: 100 + Double(index) / 25) }
                let crop = [UInt8](repeating: UInt8(index + 1), count: LipCutFrame.pixelsPerCrop)
                return LipCutFrame(timestampSeconds: 100 + Double(index) / 25, lip: crop, face: crop, faceSeen: true)
            }
        )
    }

    private func ask(
        _ reader: Reader, about text: String = "Дама мыла раму.", samples: [Float]? = nil, hearing: EncoderTapFrames?,
        film: LipCutTakeSnapshot, told: MeasurementBox<[Bool]> = MeasurementBox()
    ) async -> Result<String, LipsReport.Outcome> {
        let source = RussianLipsSource(reader: reader) { _, answer in told.set((told.get() ?? []) + [answer?.isSaid == true]) }
        return await source.sentence(
            for: text, samples: (samples ?? sound).count, hearing: hearing,
            film: { [count = (samples ?? sound).count] in
                await RussianLipsSource.film(for: count, pictures: { film }, finder: GridLipCropFinder())
            },
            session: DictationSessionID(), clock: ContinuousClock(), until: .now + .seconds(20)
        )
    }

    func testItsSentenceStandsInForRambles() async {
        let reader = Reader(.init(fit: 0.4, words: ["мама", "мыла", "раму"], gain: 9)), told = MeasurementBox<[Bool]>()
        let said = await ask(reader, hearing: rows, film: film(), told: told)
        XCTAssertEqual(said, .success("Мама мыла раму."))
        XCTAssertEqual(told.get(), [true], "one line in the journal for one take")
        XCTAssertEqual(reader.takes.first?.words, ["дама", "мыла", "раму"])
        XCTAssertEqual(reader.takes.first?.film.frameCount, 50, "25 pictures a second for the whole sound")
        XCTAssertEqual(reader.takes.first?.hearing.frameCount, 25)
    }

    func testRamblesSentenceStaysWithAnotherFaceOrADoubtfulAnswer() async {
        let words = ["мама", "мыла", "раму"]
        for answer in [RussianLips.Answer(fit: -0.3), .init(fit: 0.05, words: words, gain: 90), .init(fit: 0.4, words: words, gain: 2),
                       .init(fit: 0.4, words: ["дама", "мыла", "раму"], gain: 9)] {
            let said = await ask(Reader(answer), hearing: rows, film: film())
            XCTAssertEqual(said, .failure(.noSay))
        }
        let silent = await ask(Reader(nil), hearing: rows, film: film())
        XCTAssertEqual(silent, .failure(.noAnswer))
    }

    func testWhereRambleWroteNothingTheFaceHasToFitMoreClearly() async {
        func alone(_ answer: RussianLips.Answer?, hearing: EncoderTapFrames?) async -> (Result<String, LipsReport.Outcome>, [RussianLips.Take]) {
            let reader = Reader(answer)
            let said = await RussianLipsSource(reader: reader).sentenceAlone(
                samples: sound.count, hearing: hearing,
                film: { [count = sound.count, film = film()] in
                    await RussianLipsSource.film(for: count, pictures: { film }, finder: GridLipCropFinder())
                },
                session: DictationSessionID(), clock: ContinuousClock(), until: .now + .seconds(20)
            )
            return (said, reader.takes)
        }
        let words = ["мама", "мыла", "раму"]
        let (said, asked) = await alone(.init(fit: RussianLips.alone + 0.1, words: words), hearing: rows)
        XCTAssertEqual(said, .success("Мама мыла раму."))
        XCTAssertEqual(asked.map(\.words), [[]])
        let (still, _) = await alone(.init(fit: RussianLips.alone - 0.05, words: words, gain: 90), hearing: rows)
        XCTAssertEqual(still, .failure(.notSure))
        let (silent, _) = await alone(nil, hearing: rows)
        XCTAssertEqual(silent, .failure(.noAnswer))
        let (deaf, nobody) = await alone(.init(fit: 9, words: words), hearing: nil)
        XCTAssertEqual(deaf, .failure(.notAsked))
        XCTAssertTrue(nobody.isEmpty)
    }

    func testNobodyIsAskedWithoutAFaceOrWithoutWhatWasHeard() async {
        let reader = Reader(.init(fit: 0.4, words: ["мама"], gain: 9)), long = [Float](repeating: 0.5, count: 12 * 16_000 + 1)
        let results = [
            await ask(reader, hearing: nil, film: film()),
            await ask(reader, samples: long, hearing: rows, film: film()),
            await ask(reader, about: "Открой GitHub", hearing: rows, film: film()),
            await ask(reader, hearing: rows, film: film(seenFor: 0)),
            await ask(reader, hearing: rows, film: film(seenFor: 20)),
            await ask(reader, hearing: rows, film: .empty),
        ]
        XCTAssertEqual(results, [.failure(.notAsked), .failure(.notAsked), .failure(.notAsked), .failure(.noFace), .failure(.noFace), .failure(.noPictures)])
        XCTAssertTrue(reader.takes.isEmpty)
    }
}

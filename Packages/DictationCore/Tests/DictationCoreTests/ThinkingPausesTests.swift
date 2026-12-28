import XCTest
@testable import DictationCore

/// A stop the recognizer wrote for a pause in the middle of a Russian sentence.
final class ThinkingPausesTests: XCTestCase {
    /// Sound for `parts`: seconds of speech and, below zero, seconds of quiet.
    private func sound(_ parts: Double...) -> [Float] {
        parts.flatMap { part in
            (0..<Int(abs(part) * 16_000)).map { part > 0 ? ($0 % 40 < 20 ? 0.2 : -0.2) : 0.001 }
        }
    }

    private func words(_ list: [(String, Double)]) -> [ASRResult.Word] {
        list.map { ASRResult.Word(text: $0.0, start: $0.1, end: $0.1 + 0.3) }
    }

    private func result(_ list: [(String, Double)]) -> ASRResult {
        ASRResult(
            text: list.map(\.0).joined(separator: " "), words: words(list), audioDuration: 0, processingDuration: 0.1
        )
    }

    // MARK: - Which stops

    func testAStopAtALongPauseBeforeACapitalIsDoubted() {
        let doubts = ThinkingPauses.doubts(
            in: words([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 3.1), ("туда.", 3.6)]), samples: sound(1, -2, 1)
        )
        XCTAssertEqual(doubts.map(\.word), [2])
        XCTAssertEqual(doubts.first?.quiet, 16_000..<48_000)
    }

    func testAShortPauseIsNotDoubted() {
        let short = words([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 1.6)])
        XCTAssertEqual(ThinkingPauses.doubts(in: short, samples: sound(1, -0.5, 1)), [])
    }

    func testAClickInAPauseIsStillOnePause() {
        let doubts = ThinkingPauses.doubts(
            in: words([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 4.1)]), samples: sound(1, -1.4, 0.1, -1.5, 1)
        )
        XCTAssertEqual(doubts.map(\.word), [2])
        XCTAssertEqual(doubts.first?.quiet.lowerBound, 16_000)
        XCTAssertGreaterThan(doubts.first?.quiet.upperBound ?? 0, 60_000)
    }

    func testOnlyRussianSentencesAreDoubted() {
        for (last, next) in [
            ("wanted.", "To"), ("хотели.", "Raycast"), ("хотели", "Поехать"), ("хотели,", "Поехать"),
            ("хотели.", "поехать"), ("хотели!", "Поехать"), ("тыс.", "Рублей"), ("г.", "Москва"), ("2026.", "Потом"),
            // What the rules after this one read by the stop before it.
            ("вторник.", "Нет,"), ("вторник.", "Точнее,"), ("абзац.", "Поехать"), ("вторник.", "Ну"),
        ] {
            let list = words([("Новый", 0.1), (last, 0.5), (next, 3.1), ("пункт", 3.6)])
            XCTAssertEqual(ThinkingPauses.doubts(in: list, samples: sound(1, -2, 1)), [], "\(last) \(next)")
        }
    }

    func testCapitalizedOpenersWithCommasKeepTheirStop() {
        let samples = sound(1, -2, 1)
        for opener in ["Первое,", "Затем,"] {
            let take = words([("План", 0.1), ("готов.", 0.5), (opener, 3.1), ("позвонить.", 3.6)])
            XCTAssertTrue(ThinkingPauses.doubts(in: take, samples: samples).isEmpty, opener)
        }
    }

    // MARK: - What is heard again

    func testThePauseIsShortenedAndItsMiddleIsKnown() {
        let list = words([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 5.1), ("туда.", 5.6)])
        let samples = sound(1, -4, 1)
        let listens = ThinkingPauses.listens(
            for: ThinkingPauses.doubts(in: list, samples: samples), words: list, samples: samples
        )
        XCTAssertEqual(listens.count, 1)
        XCTAssertEqual(listens.first?.samples.count, 40_000)
        XCTAssertEqual(listens.first?.middles.first?.time ?? 0, 1.25, accuracy: 0.03)
    }

    func testPausesNearEachOtherAreHeardAtOnceAndFarOnesAreNot() {
        let near = words([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 3.1), ("туда.", 3.5), ("Летом", 6.1)])
        let nearSound = sound(1, -2, 1, -2, 1)
        let once = ThinkingPauses.listens(
            for: ThinkingPauses.doubts(in: near, samples: nearSound), words: near, samples: nearSound
        )
        XCTAssertEqual(once.map { $0.middles.map(\.doubt.word) }, [[2, 4]])

        let far = words([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 3.1), ("туда.", 32.5), ("Летом", 35.1)])
        let farSound = sound(1, -2, 30, -2, 1)
        let twice = ThinkingPauses.listens(
            for: ThinkingPauses.doubts(in: far, samples: farSound), words: far, samples: farSound
        )
        XCTAssertEqual(twice.map { $0.middles.map(\.doubt.word) }, [[2], [4]])
        XCTAssertLessThan(twice[0].samples.count, 9 * 16_000)
    }

    // MARK: - What the answer means

    private func answer(_ last: String, _ next: String, _ heard: String...) -> ThinkingPauses.Answer? {
        ThinkingPauses.answer(heard.map { ASRResult.Word(text: $0, start: 0, end: 0) }, between: last, and: next)
    }

    func testTheMarkOfTheSecondListenIsTaken() {
        XCTAssertEqual(answer("хотели.", "Поехать", "мы", "хотели", "поехать", "туда"), .init(mark: "", goesOn: true))
        XCTAssertEqual(answer("хотели.", "Поехать", "хотели,", "поехать"), .init(mark: ",", goesOn: true))
        XCTAssertEqual(answer("хотели.", "Мария", "хотели", "Мария"), .init(mark: "", goesOn: false))
        // A word or two letters apart is the same word.
        XCTAssertEqual(answer("хотели.", "Поехать", "хотела", "поехать"), .init(mark: "", goesOn: true))
    }

    func testTheStopStaysWhereItIsHeardAgainOrTheWordsAreOthers() {
        XCTAssertNil(answer("хотели.", "Поехать", "хотели.", "Поехать"))
        XCTAssertNil(answer("хотели.", "Поехать", "хотели?", "Поехать"))
        XCTAssertNil(answer("хотели.", "Поехать", "хотели", "и", "поехать"))
        XCTAssertNil(answer("хотели.", "Поехать", "думали", "поехать"))
        XCTAssertNil(answer("хотели.", "Поехать"))
    }

    func testRussianWritesItsCommaBeforeWhich() {
        XCTAssertEqual(answer("город.", "Который", "город", "который"), .init(mark: ",", goesOn: true))
        XCTAssertEqual(answer("потому.", "Что", "потому", "что"), .init(mark: "", goesOn: true))
    }

    func testOnlyTheMarkAndTheLetterChange() {
        let list = words([("Мы", 0), ("хотели...", 1), ("Поехать", 4), ("туда.", 5), ("«Летом»", 8)])
        let changed = ThinkingPauses.applying(
            [2: .init(mark: "", goesOn: true), 4: .init(mark: ",", goesOn: true)], to: list
        )
        XCTAssertEqual(changed.map(\.text), ["Мы", "хотели", "поехать", "туда,", "«летом»"])
        XCTAssertEqual(changed.map(\.start), list.map(\.start))
    }

    // MARK: - A whole take

    /// Answers by the length of the sound, and counts the questions.
    private final class Ear: @unchecked Sendable {
        private let lock = NSLock()
        private var heard: [Int] = []
        var lengths: [Int] { lock.withLock { heard } }
        func note(_ samples: [Float]) { lock.withLock { heard.append(samples.count) } }
    }

    func testAFinishedTakeLosesTheStopOfAPause() async {
        let again = result([("Мы", 0.1), ("хотели", 0.5), ("поехать", 1.5), ("туда.", 2.0)])
        let listener = PauseListener { _ in again }
        let take = result([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 3.1), ("туда.", 3.6)])
        let settled = await listener.settled(take, samples: sound(1, -2, 1))
        XCTAssertEqual(settled.text, "Мы хотели поехать туда.")
        XCTAssertEqual(settled.words.map(\.start), take.words.map(\.start))
        XCTAssertEqual(settled.processingDuration, 0.2, accuracy: 0.001)
    }

    func testOrdinaryWordsAfterAPauseTakeNothingBack() async {
        let again = result([("хотели", 0.5), ("поехать", 1.6)])
        let samples = sound(1, -2, 4)
        for end in ["Удали последнее сообщение.", "Не забудь это.", "Сотри последнее слово."] {
            let tail = end.split(separator: " ").enumerated().map { (String($1), 4.5 + Double($0) * 0.4) }
            let take = result([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 3.1), ("туда.", 3.6)] + tail)
            let settled = await PauseListener { _ in again }.settled(take, samples: samples)
            XCTAssertEqual(settled.text, "Мы хотели поехать туда. \(end)")
            XCTAssertEqual(TextPipeline().process(settled.text).text, settled.text)
        }
    }

    func testTakingBackASentenceCannotCrossAStopThatWasHeardFirst() async {
        let again = result([("десять,", 0.8), ("договор", 1.6)])
        let take = result([
            ("Встреча", 0.1), ("в", 0.5), ("десять.", 0.8), ("Договор", 3.1), ("готов.", 3.5),
            ("Удали", 4), ("последнее.", 4.5),
        ])
        let listener = PauseListener { _ in again }
        let settled = await listener.settled(take, samples: sound(1, -2, 2))
        XCTAssertEqual(settled.text, take.text)
        XCTAssertEqual(TextPipeline().process(settled.text).text, "Встреча в 10.")
    }

    func testThePairAtThePauseDecidesEvenWhenThePreviousPairFits() async {
        let take = result([("Проверка", 0.1), ("проекта.", 0.5), ("Проект", 3.1), ("готов.", 3.6)])
        let samples = sound(1, -2, 1)
        let again = result([("Проверка", 0.1), ("проекта.", 0.5), ("Проект", 1.6), ("готов.", 2.1)])
        let listener = PauseListener { _ in again }
        let settled = await listener.settled(take, samples: samples)
        XCTAssertEqual(settled.text, take.text)
    }

    func testATakeWithoutSuchAPauseIsNotHeardAgain() async {
        let ear = Ear()
        let listener = PauseListener { ear.note($0); throw CancellationError() }
        let take = result([("Мы", 0.1), ("хотели", 0.5), ("поехать.", 3.1)])
        let settled = await listener.settled(take, samples: sound(1, -2, 1))
        XCTAssertEqual(settled, take)
        XCTAssertEqual(ear.lengths, [])
    }

    func testAFailedOrSlowSecondListenChangesNothing() async {
        let take = result([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 3.1), ("туда.", 3.6)])
        let failing = PauseListener { _ in throw CancellationError() }
        let afterFailure = await failing.settled(take, samples: sound(1, -2, 1))
        XCTAssertEqual(afterFailure, take)

        let slow = PauseListener { _ in
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        let started = ContinuousClock.now
        let afterWaiting = await slow.settled(take, samples: sound(1, -2, 1))
        XCTAssertEqual(afterWaiting, take)
        XCTAssertLessThan(started.duration(to: .now), .seconds(20))
    }

    func testATaughtPhraseAcrossAPauseKeepsItsCutOnlyOnThePieces() async {
        let first = result([("Выбери", 0.1), ("реал.", 0.5)])
        let second = result([("Тайм", 1.1), ("сегодня.", 1.8)])
        let again = result([("реал", 0.5), ("тайм", 1.6)])
        let ear = Ear()
        let stream = StreamedSegmentRecognizer { samples in
            ear.note(samples)
            let cut = RecognitionCut.current
            switch ear.lengths.count {
            case 1:
                XCTAssertFalse(cut.before)
                XCTAssertTrue(cut.after)
                return first
            case 2:
                XCTAssertTrue(cut.before && cut.after)
                return second
            default:
                XCTAssertFalse(cut.before || cut.after)
                return again
            }
        }
        stream.submit(sound(1, -1))
        stream.submit(sound(-1, 1))
        guard case let .recognized(parts) = await stream.finish() else { return XCTFail("the take is lost") }
        XCTAssertEqual(parts, [first.text, second.text])
        let take = result([("Выбери", 0.1), ("реал.", 0.5), ("Тайм", 3.1), ("сегодня.", 3.8)])
        let settled = await stream.settled(take, samples: sound(1, -2, 1))
        let pipeline = TextPipeline(replacements: [.init(spoken: "реал тайм", written: "RealTime")])
        XCTAssertEqual(pipeline.process(settled.text).text, "Выбери RealTime сегодня.")
        XCTAssertEqual(ear.lengths.count, 3)
    }

    func testKeyUpAllowsAPauseInProgressToAnswerOnce() async {
        let take = result([("Мы", 0.1), ("хотели.", 0.5), ("Поехать", 3.1), ("туда.", 3.6)])
        let again = result([("Мы", 0.1), ("хотели", 0.5), ("поехать", 1.5), ("туда.", 2.0)])
        let gate = AsyncStream<Void>.makeStream()
        let listener = PauseListener { _ in
            for await _ in gate.stream {}
            try Task.checkCancellation()
            return again
        }
        let samples = sound(1, -2, 1)
        let work = Task {
            await listener.listen(to: take, samples: samples, baseOffset: 0, isKept: false) { true }
        }
        defer { gate.continuation.finish() }
        let started = ContinuousClock.now
        while !listener.hasListened {
            guard started.duration(to: .now) < .seconds(5) else { return XCTFail("pause never started") }
            try? await Task.sleep(for: .milliseconds(5))
        }
        listener.keyUp()
        gate.continuation.finish()
        await work.value
        XCTAssertEqual(listener.settled(take).text, "Мы хотели поехать туда.")
    }

    func testAPauseHeardBeforeReleaseDoesNotChargeForTheLastWords() async {
        let first = result([("План", 0.1), ("готов.", 0.5), ("Сейчас", 3.1), ("едем.", 4)])
        let again = result([("готов.", 0.5), ("Сейчас", 1.6), ("хотели", 4.5), ("поехать", 5.6)])
        let listener = PauseListener { _ in again }
        let head = sound(1, -2, 4)
        await listener.listen(to: first, samples: head, baseOffset: 0, isKept: true) { true }
        XCTAssertTrue(listener.hasListened)
        let take = result([
            ("План", 0.1), ("готов.", 0.5), ("Сейчас", 3.1), ("едем.", 4),
            ("Мы", 7.1), ("хотели.", 7.5), ("Поехать", 10.1), ("туда.", 10.6),
        ])
        listener.keyUp()
        try? await Task.sleep(for: PauseListener.patience)
        let settled = await listener.settled(take, samples: head + sound(1, -2, 2))
        XCTAssertEqual(settled.text, "План готов. Сейчас едем. Мы хотели поехать туда.")
    }

    func testFinishDoesNotWaitForAnUninterruptiblePause() async {
        let first = result([("Мы", 0.1), ("долго", 1.0), ("хотели.", 6.5)])
        let second = result([("Поехать", 1.1), ("туда", 2.0), ("летом.", 6.5)])
        let ear = Ear()
        let recognizer = StreamedSegmentRecognizer { samples in
            ear.note(samples)
            switch ear.lengths.count {
            case 1: return first
            case 2: return second
            default:
                // Like native work that cannot see cancellation until it returns.
                try await Task.detached { try await Task.sleep(for: .seconds(2)) }.value
                throw CancellationError()
            }
        }
        recognizer.submit(sound(7, -1))
        recognizer.submit(sound(-1, 6))
        let whole = result([
            ("Мы", 0.1), ("долго", 1.0), ("хотели.", 6.5), ("Поехать", 9.1), ("туда", 10.0), ("летом.", 14.5),
        ])
        let samples = sound(7, -2, 6)
        let waiting = ContinuousClock.now
        while ear.lengths.count < 3 {
            guard waiting.duration(to: .now) < .seconds(5) else { return XCTFail("pause never started") }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let up = ContinuousClock.now
        guard case let .recognized(texts) = await recognizer.finish() else { return XCTFail("the take is lost") }
        XCTAssertEqual(texts, [first.text, second.text])
        // One wait for all pauses: a second one, or the engine, would take longer.
        XCTAssertLessThan(up.duration(to: .now), PauseListener.patience * 2)
        let settled = await recognizer.settled(whole, samples: samples)
        XCTAssertEqual(settled.text, whole.text)
        XCTAssertLessThan(up.duration(to: .now), PauseListener.patience * 2)
        XCTAssertEqual(ear.lengths.count, 3)
    }

    /// A take cut at a pause: the halves are heard one by one, and the pause
    /// between them again when the second half is there.
    func testThePauseAtACutIsHeardWhileThePersonStillSpeaks() async {
        let first = result([("Мы", 0.1), ("долго", 1.0), ("хотели.", 6.5)])
        let second = result([("Поехать", 1.1), ("туда", 2.0), ("летом.", 6.5)])
        let again = result([("хотели", 6.5), ("поехать", 7.6), ("туда", 8.5)])
        let ear = Ear()
        let recognizer = StreamedSegmentRecognizer { samples in
            ear.note(samples)
            switch ear.lengths.count {
            case 1: return first
            case 2: return second
            default: return again
            }
        }
        recognizer.submit(sound(7, -1))
        recognizer.submit(sound(-1, 6))
        while ear.lengths.count < 3 { try? await Task.sleep(for: .milliseconds(5)) }
        let outcome = await recognizer.finish()
        guard case let .recognized(texts) = outcome else { return XCTFail("the take is lost") }
        XCTAssertEqual(texts, ["Мы долго хотели.", "Поехать туда летом."])

        let whole = result([
            ("Мы", 0.1), ("долго", 1.0), ("хотели.", 6.5), ("Поехать", 9.1), ("туда", 10.0), ("летом.", 14.5),
        ])
        let settled = await recognizer.settled(whole, samples: sound(7, -2, 6))
        XCTAssertEqual(settled.text, "Мы долго хотели поехать туда летом.")
        XCTAssertEqual(ear.lengths.count, 3, "nothing is left to hear when the key comes up")
    }
}

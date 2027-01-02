import DictationCore
import XCTest
@testable import OpenRamble

/// An engine for the page: answers with how many seconds it was given, and
/// remembers every stretch it heard.
private actor Ear {
    struct Call: Equatable {
        let samples: Int
        let gaveWay: Bool
    }

    private(set) var calls: [Call] = []
    /// How many decodes have begun.
    private(set) var started = 0
    private var failing = false
    private var slow = 0
    private var holds = false

    func fail(_ now: Bool = true) { failing = now }
    /// The next decodes take until they are told to stop.
    func slowNext(_ count: Int) { slow = count }
    /// Decodes take until `letGo`, unless they are told to stop.
    func hold() { holds = true }
    func letGo() { holds = false }

    func hear(_ samples: [Float], _ shouldYield: @Sendable () -> Bool) async throws -> ASRResult {
        started += 1
        if failing { throw ASREngineError.inferenceFailed("boom") }
        if slow > 0 {
            slow -= 1
            while !shouldYield() { try await Task.sleep(for: .milliseconds(2)) }
            calls.append(Call(samples: samples.count, gaveWay: true))
            throw ASREngineError.cancelled
        }
        while holds, !shouldYield() { try await Task.sleep(for: .milliseconds(2)) }
        if shouldYield() {
            calls.append(Call(samples: samples.count, gaveWay: true))
            throw ASREngineError.cancelled
        }
        calls.append(Call(samples: samples.count, gaveWay: false))
        let text = "heard \(samples.count / 16_000) seconds"
        let words = Reading.words(text).enumerated().map { index, word in
            ASRResult.Word(text: word, start: Double(index), end: Double(index) + 0.5)
        }
        return ASRResult(text: text, words: words, audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
    }
}

/// What the engine's ear for speech was asked: where the end begins, and how much sound there is.
private actor Asked {
    private(set) var questions: [[Int]] = []
    func ask(_ after: Int, _ count: Int) { questions.append([after, count]) }
}

@MainActor
final class LiveWritingTests: XCTestCase {
    private func page(_ ear: Ear, hasSpeech: LiveWriting.HasSpeech? = nil) -> LiveWriting {
        LiveWriting(listen: { samples, shouldYield in try await ear.hear(samples, shouldYield) }, hasSpeech: hasSpeech)
    }

    /// A sound under what counts as speech, and over what is surely none.
    private func soft(seconds: Double) -> [Float] { speech(seconds: seconds).map { $0 / 30 } }

    func testWordsAppearAtABreath() async {
        let ear = Ear()
        let page = page(ear)

        page.hear(speech(seconds: 3))
        XCTAssertEqual(page.text, "", "nothing is shown in the middle of a sentence")
        page.hear(quiet(seconds: 0.5))
        await page.idle()

        XCTAssertEqual(page.tentative, "Heard 3 seconds", "cleaned up like the final words")
        XCTAssertEqual(page.settled, "")
        let calls = await ear.calls
        XCTAssertEqual(calls, [.init(samples: 52_800, gaveWay: false)])
    }

    func testAShortTakeIsHeardWholeWhenItEnds() async throws {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 3))
        page.hear(quiet(seconds: 0.5))
        await page.idle()
        page.hear(speech(seconds: 2))

        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        XCTAssertEqual(heard.text, "heard 5 seconds", "the engine's own words; cleanup is the owner's")
        XCTAssertEqual(heard.words.map(\.text), ["heard", "5", "seconds"])
        let calls = await ear.calls
        XCTAssertEqual(calls.map(\.samples), [52_800, 88_000], "the look, then the whole take")
    }

    func testNoReaderNoLooks() async throws {
        let ear = Ear()
        let page = page(ear)
        page.hasReader = false
        page.hear(speech(seconds: 3))
        page.hear(quiet(seconds: 1))
        await page.idle()
        let before = await ear.calls
        XCTAssertEqual(before, [], "nothing is recognized just to be shown to nobody")

        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)
        XCTAssertEqual(heard.text, "heard 4 seconds")
    }

    func testALookGivesWayToTheEndOfTheTake() async throws {
        let ear = Ear()
        await ear.slowNext(1)
        let page = page(ear)
        page.hear(speech(seconds: 3))
        page.hear(quiet(seconds: 0.5))
        // Let the look begin, go on, and stop the take while it still runs.
        while await ear.started == 0 { await Task.yield() }
        page.hear(speech(seconds: 1))

        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        XCTAssertEqual(heard.text, "heard 4 seconds")
        let calls = await ear.calls
        XCTAssertEqual(calls, [
            .init(samples: 52_800, gaveWay: true),
            .init(samples: 72_000, gaveWay: false),
        ], "the look stopped at once; the last words did not wait for it")
        XCTAssertEqual(page.tentative, "", "a look that gave way shows nothing")
    }

    func testMissingPieceAtTheEndUsesThePreviousAudio() async {
        let page = LiveWriting(listen: { samples, _ in
            let text = switch samples.count {
            case 320_000: "the first part and the rest"
            case 250_000...270_000: "The first part."
            default: ""
            }
            return ASRResult(text: text, audioDuration: Double(samples.count) / 16_000, processingDuration: 0)
        }, hasSpeech: { _, _ in true })
        page.hasReader = false
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 1))
        await page.idle()
        page.hear(speech(seconds: 3))
        let heard = await page.finish()
        XCTAssertEqual(heard?.text, "The first part. and the rest")
    }

    func testALongTakeIsKeptPieceByPiece() async throws {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 1))
        await page.idle()

        XCTAssertEqual(page.settled, "Heard 16 seconds", "the piece is on the page for keeps")
        XCTAssertEqual(page.tentative, "")

        page.hear(speech(seconds: 3))
        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        XCTAssertEqual(heard.text, "heard 16 seconds heard 3 seconds")
        let calls = await ear.calls
        // The piece ends in the breath that was looked at, and is that look.
        XCTAssertEqual(calls.map(\.samples), [260_800, 58_400], "only the tail is left when the take stops")
        // The tail's words are timed from the start of the take.
        for (start, expected) in zip(heard.words.map(\.start), [0, 1, 2, 16.35, 17.35, 18.35]) {
            XCTAssertEqual(start, expected, accuracy: 0.0001)
        }
        XCTAssertEqual(heard.words.count, 6)
    }

    /// The engine is asked in two ways: a look into speech leaves out the
    /// marks that would come and go, and everything that may stay has them.
    func testALookIsHeardApartFromWhatIsKept() async throws {
        func answer(_ text: String) -> LiveWriting.Listen {
            { samples, _ in ASRResult(text: text, audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01) }
        }
        let page = LiveWriting(listen: answer("what is kept."), look: answer("what is seen"))
        page.hear(speech(seconds: 4))
        await page.idle()
        XCTAssertEqual(page.tentative, "What is seen")
        page.hear(quiet(seconds: 0.5))
        await page.idle()
        XCTAssertEqual(page.tentative, "What is kept.")
        let heard = await page.finish()
        XCTAssertEqual(heard?.text, "what is kept.")
    }

    // MARK: - The words are there when the take ends

    func testTheLookAtTheLastBreathIsTheEnd() async throws {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 3))
        page.hear(quiet(seconds: 0.5))
        await page.idle()
        page.hear(quiet(seconds: 1))

        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        XCTAssertEqual(heard.text, "heard 3 seconds")
        XCTAssertEqual(heard.words.map(\.start), [0, 1, 2])
        let calls = await ear.calls
        XCTAssertEqual(calls, [.init(samples: 52_800, gaveWay: false)], "nothing is heard twice")
    }

    func testALookThatStillRunsIsWaitedFor() async throws {
        let ear = Ear()
        await ear.hold()
        let page = page(ear)
        page.hear(speech(seconds: 3))
        page.hear(quiet(seconds: 0.5))
        while await ear.started == 0 { await Task.yield() }

        async let answer = page.finish()
        try await Task.sleep(for: .milliseconds(50))
        await ear.letGo()
        let heard = await answer

        XCTAssertEqual(heard?.text, "heard 3 seconds")
        let calls = await ear.calls
        XCTAssertEqual(calls, [.init(samples: 52_800, gaveWay: false)], "it was not stopped, and not begun again")
        XCTAssertEqual(page.tentative, "", "the page is over")
    }

    func testALookIntoSpeechGivesWayToTheBreath() async throws {
        let ear = Ear()
        await ear.slowNext(1)
        let page = page(ear)
        page.hear(speech(seconds: 4))
        while await ear.started == 0 { await Task.yield() }
        page.hear(quiet(seconds: 0.5))

        let heard = await page.finish()

        XCTAssertEqual(heard?.text, "heard 4 seconds")
        let calls = await ear.calls
        XCTAssertEqual(calls, [.init(samples: 64_000, gaveWay: true), .init(samples: 68_800, gaveWay: false)])
    }

    /// It stands out of the quiet, so nobody has to be asked.
    func testASoftLastWordIsHeard() async throws {
        for pause in [0.3, 1.0] {
            let ear = Ear()
            let page = page(ear, hasSpeech: { _, _ in false })
            page.hear(speech(seconds: 3))
            page.hear(quiet(seconds: 0.3))
            await page.idle()
            page.hear(soft(seconds: 0.2))
            page.hear(quiet(seconds: pause))

            let heard = await page.finish()

            XCTAssertNotNil(heard)
            let calls = await ear.calls
            XCTAssertEqual(calls.map(\.samples), [52_800, 60_800], "heard at the breath after it")
        }
    }

    /// In a loud room a soft word does not stand out.
    func testTheDetectorDecidesInALoudRoom() async throws {
        let answers: [(LiveWriting.HasSpeech?, Int)] = [
            ({ _, _ in true }, 2),
            ({ _, _ in false }, 1),
            // Nobody to ask, or no answer: the take is heard again.
            (nil, 2),
            ({ _, _ in nil }, 2),
            ({ _, _ in throw ASREngineError.cancelled }, 2),
        ]
        for (index, (hasSpeech, runs)) in answers.enumerated() {
            let ear = Ear(), asked = Asked()
            let ask: LiveWriting.HasSpeech = { after, samples in
                await asked.ask(after, samples.count)
                return try await hasSpeech?(after, samples)
            }
            let page = page(ear, hasSpeech: hasSpeech == nil ? nil : ask)
            page.hear(speech(seconds: 3))
            page.hear(soft(seconds: 0.3))
            await page.idle()
            page.hear(soft(seconds: 0.4))

            let heard = await page.finish()

            XCTAssertNotNil(heard)
            let calls = await ear.calls
            XCTAssertEqual(calls.map(\.samples), Array([52_800, 59_200].prefix(runs)), "case \(index)")
            let questions = await asked.questions
            XCTAssertEqual(questions, hasSpeech == nil ? [] : [[32_000, 38_400]], "two seconds before it, for comparison")
        }
    }

    func testALookThatHeardNothingOrFailedIsNoEnd() async throws {
        for fails in [true, false] {
            let ear = Ear()
            if fails { await ear.fail() }
            let page = LiveWriting(listen: { samples, shouldYield in
                let heard = try await ear.hear(samples, shouldYield)
                guard samples.count > 52_800 else { return ASRResult(text: " ", audioDuration: 3, processingDuration: 0) }
                return heard
            })
            page.hear(speech(seconds: 3))
            page.hear(quiet(seconds: 0.5))
            await page.idle()
            await ear.fail(false)
            let heard = await page.finish()
            XCTAssertEqual(heard?.text, "heard 3 seconds", "the whole take, as without a look")
        }
    }

    func testSilenceAfterAPieceIsNotHeardAgain() async throws {
        for hasReader in [true, false] {
            let ear = Ear()
            let page = page(ear)
            page.hasReader = hasReader
            page.hear(speech(seconds: 16))
            page.hear(quiet(seconds: 1))

            let heard = await page.finish()

            XCTAssertEqual(heard?.text, "heard 16 seconds")
            let calls = await ear.calls
            XCTAssertEqual(calls.map(\.samples), [hasReader ? 260_800 : 261_600], "the piece, once")
        }
    }

    /// With the phone locked nobody looks at the pause, so nobody noticed the
    /// soft word in it either, and the engine does not hear it.
    func testASoftWordInThePauseOfAPieceIsHeardOnALockedPhone() async throws {
        let ear = Ear()
        let page = page(ear, hasSpeech: { _, _ in false })
        page.hasReader = false
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 0.4))
        page.hear(soft(seconds: 0.2))
        page.hear(quiet(seconds: 0.3))
        _ = await page.finish()
        let calls = await ear.calls
        XCTAssertEqual(calls.last?.samples, 16 * 16_000 + 14_400, "all of it is recognized")
    }

    /// A long silence is asked about in stretches: a keyboard has little memory.
    func testALongSilenceIsNotAskedAboutAtOnce() async throws {
        let ear = Ear(), asked = Asked()
        let page = page(ear, hasSpeech: { after, samples in
            await asked.ask(after, samples.count)
            return false
        })
        page.hear(speech(seconds: 16))
        page.hear(soft(seconds: 30))
        _ = await page.finish()
        let questions = await asked.questions
        XCTAssertGreaterThan(questions.count, 3)
        XCTAssertLessThanOrEqual(questions.map { $0[1] }.max() ?? 0, 8 * 16_000)
        let calls = await ear.calls
        XCTAssertEqual(calls.count, 1, "the piece, once")
    }

    /// A piece without words is heard once more with the quiet after it.
    func testABlankPieceIsHeardAgain() async throws {
        let page = LiveWriting(listen: { samples, _ in
            ASRResult(text: samples.count > 17 * 16_000 ? "готово" : "", audioDuration: 1, processingDuration: 0)
        }, hasSpeech: { _, _ in false })
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 1.5))
        let heard = await page.finish()
        XCTAssertEqual(heard?.text, "готово")
    }

    func testASoftWordAfterAPieceIsHeard() async throws {
        let ear = Ear()
        let page = page(ear, hasSpeech: { _, _ in false })
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 0.7))
        page.hear(soft(seconds: 0.4))

        let heard = await page.finish()

        XCTAssertEqual(heard?.text, "heard 17 seconds", "together with the piece before it")
        let calls = await ear.calls
        XCTAssertEqual(calls.map(\.samples), [260_800, 273_600])
    }

    /// A piece that comes while its breath is still being looked at waits for
    /// that look; one that comes while an older look runs stops it.
    func testAPieceWaitsForTheLookAtItsBreath() async throws {
        let ear = Ear()
        await ear.hold()
        let page = page(ear)
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 0.3))
        while await ear.started == 0 { await Task.yield() }
        page.hear(quiet(seconds: 0.7))
        await ear.letGo()
        await page.idle()

        XCTAssertEqual(page.settled, "Heard 16 seconds")
        let calls = await ear.calls
        XCTAssertEqual(calls, [.init(samples: 260_800, gaveWay: false)])
    }

    func testAShortLookAfterAPieceIsNoEnd() async throws {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 0.7))
        await page.idle()
        page.hear(speech(seconds: 2))
        page.hear(quiet(seconds: 0.3))
        await page.idle()

        let heard = await page.finish()

        XCTAssertEqual(heard?.text, "heard 19 seconds")
        let calls = await ear.calls
        XCTAssertEqual(calls.map(\.samples), [260_800, 42_400, 304_000], "under three seconds it is heard with the piece before it")
    }

    func testADiscardedTakeStopsItsLook() async throws {
        let ear = Ear()
        await ear.hold()
        let page = page(ear)
        page.hear(speech(seconds: 3))
        page.hear(quiet(seconds: 0.5))
        while await ear.started == 0 { await Task.yield() }
        page.cancel()
        await page.idle()
        let calls = await ear.calls
        XCTAssertEqual(calls, [.init(samples: 52_800, gaveWay: true)])
    }

    func testBlankShortTailRetryKeepsSettledWordsAndTimes() async throws {
        let page = LiveWriting(listen: { samples, _ in
            let blank = samples.count == 18 * 16_000
            return ASRResult(text: blank ? " " : "готово",
                             words: blank ? [] : [.init(text: "готово", start: 5, end: 6)],
                             audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
        })
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 1))
        page.hear(speech(seconds: 1))
        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)
        XCTAssertEqual(heard.text, "готово")
        XCTAssertEqual(heard.words.first?.start, 5)
    }

    func testFilteredShortTailStaysBlank() async throws {
        let page = LiveWriting(listen: { samples, _ in
            let filtered = samples.count == 18 * 16_000
            return ASRResult(text: filtered ? "" : "someone nearby", audioDuration: Double(samples.count) / 16_000,
                             processingDuration: 0.01, usedSpeakerConditioning: filtered)
        })
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 1))
        page.hear(speech(seconds: 1))
        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)
        XCTAssertEqual(heard.text, "")
        XCTAssertTrue(heard.usedSpeakerConditioning)
    }

    func testATailTooShortToStandAloneIsHeardWithThePieceBeforeIt() async throws {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 1))
        page.hear(speech(seconds: 1))

        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        let calls = await ear.calls
        XCTAssertEqual(calls.map(\.samples), [260_800, 288_000], "the piece again, with the tail")
        XCTAssertEqual(heard.text, "heard 18 seconds", "one answer, not the piece twice")
        XCTAssertEqual(heard.words.first?.start, 0)
    }

    func testAPieceThatFailsSendsTheWholeTakeBackToItsFile() async {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 16))
        await ear.fail()
        page.hear(quiet(seconds: 1))
        page.hear(speech(seconds: 3))

        let heard = await page.finish()

        XCTAssertNil(heard, "half a take is never offered as the take")
    }

    func testSpeechThatNeverPausesIsLeftToTheFile() async {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 4))
        await page.idle()
        XCTAssertEqual(page.tentative, "Heard 4 seconds")
        page.hear(speech(seconds: 57))

        XCTAssertEqual(page.text, "Heard 4 seconds", "the words already shown stay on the page")
        let heard = await page.finish()

        XCTAssertNil(heard)
        let calls = await ear.calls
        XCTAssertEqual(calls.map(\.samples), [64_000], "and nothing is recognized after giving up")
    }

    func testNothingHeardIsNoAnswer() async {
        let heard = await page(Ear()).finish()
        XCTAssertNil(heard)
    }

    func testADiscardedTakeIsNotRecognized() async {
        let ear = Ear()
        let page = page(ear)
        page.hear(speech(seconds: 3))
        page.cancel()
        page.hear(quiet(seconds: 1))
        await page.idle()

        let calls = await ear.calls
        XCTAssertEqual(calls, [])
        let heard = await page.finish()
        XCTAssertNil(heard)
    }

    func testAudioMayArriveInAnySizeOfChunk() async {
        let ear = Ear()
        let page = page(ear)
        // One chunk holding the speech and the breath after it.
        page.hear(speech(seconds: 3) + quiet(seconds: 0.5))
        await page.idle()

        let calls = await ear.calls
        XCTAssertEqual(calls.map(\.samples), [52_800], "the breath is found inside the chunk")
    }

    // MARK: - Thinking pauses

    /// Says the next of `answers` each time it hears something, and the last
    /// one until it is told to stop when it `hangs`.
    private actor Speaker {
        private let answers: [[(String, Double)]]
        private let hangs: Bool
        private(set) var lengths: [Int] = []

        init(_ answers: [[(String, Double)]], hangs: Bool = false) {
            self.answers = answers
            self.hangs = hangs
        }

        func hear(_ samples: [Float], _ shouldYield: @Sendable () -> Bool) async throws -> ASRResult {
            lengths.append(samples.count)
            let next = lengths.count - 1
            if hangs, next >= answers.count {
                while !shouldYield() { try await Task.sleep(for: .milliseconds(2)) }
                throw ASREngineError.cancelled
            }
            let words = answers[min(next, answers.count - 1)].map {
                ASRResult.Word(text: $0.0, start: $0.1, end: $0.1 + 0.3)
            }
            return ASRResult(
                text: words.map(\.text).joined(separator: " "), words: words,
                audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01
            )
        }
    }

    private func page(_ speaker: Speaker) -> LiveWriting {
        let page = LiveWriting(listen: { samples, shouldYield in try await speaker.hear(samples, shouldYield) })
        page.hasReader = false
        return page
    }

    private let brokenInTwo = [("Мы", 0.1), ("хотели.", 1.4), ("Поехать", 4.1), ("туда.", 5.4)]

    func testAShortTakeLosesTheStopOfAPause() async throws {
        let speaker = Speaker([brokenInTwo, [("хотели", 1.4), ("поехать", 2.6), ("туда.", 3.9)]])
        let page = page(speaker)
        page.hear(speech(seconds: 2))
        page.hear(quiet(seconds: 2))
        page.hear(speech(seconds: 2))

        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        XCTAssertEqual(heard.text, "Мы хотели поехать туда.")
        XCTAssertEqual(heard.words.map(\.start), [0.1, 1.4, 4.1, 5.4])
        let lengths = await speaker.lengths
        XCTAssertEqual(lengths, [96_000, 72_000], "the take, and once more with half a second of the pause")
    }

    func testNobodyWaitsLongForAPause() async throws {
        let speaker = Speaker([brokenInTwo], hangs: true)
        let page = page(speaker)
        page.hear(speech(seconds: 2))
        page.hear(quiet(seconds: 2))
        page.hear(speech(seconds: 2))

        let started = ContinuousClock.now
        let answer = await page.finish()

        XCTAssertEqual(answer?.text, "Мы хотели. Поехать туда.")
        XCTAssertLessThan(started.duration(to: .now), .seconds(20))
    }

    /// The pause a piece was cut at is heard while the person still speaks.
    func testThePauseBetweenTwoPiecesIsHeardBeforeTheEnd() async throws {
        let speaker = Speaker([
            [("Мы", 0.1), ("хотели.", 15.4)],
            [("Поехать", 1.8), ("туда", 8.0), ("летом.", 17.2)],
            [("хотели", 5.4), ("поехать", 6.6), ("туда", 12.0)],
            [("Да.", 1.2)],
        ])
        let page = page(speaker)
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 2))
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 2))
        // What is asked for while it waits, too.
        for _ in 0..<4 { await page.idle() }
        let before = await speaker.lengths
        XCTAssertEqual(before.count, 3, "two pieces, and the pause between them")

        page.hear(speech(seconds: 4))
        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        XCTAssertEqual(heard.text, "Мы хотели поехать туда летом. Да.")
        let lengths = await speaker.lengths
        XCTAssertEqual(lengths.count, 5, "the end, and the pause before it, which nobody had heard again")
    }

    /// The person stops while the piece before the last words is still being
    /// recognized. The pause between the two is heard all the same.
    func testThePauseBeforeTheLastWordsIsHeardWhenThePieceIsLate() async throws {
        let speaker = Speaker([
            [("Мы", 0.1), ("хотели.", 15.4)],
            [("Поехать", 1.8), ("туда.", 5.0)],
            [("хотели", 5.4), ("поехать", 6.6), ("туда.", 9.8)],
        ])
        let page = page(speaker)
        page.hear(speech(seconds: 16))
        page.hear(quiet(seconds: 2))
        page.hear(speech(seconds: 4))

        // Nothing has been recognized yet: this is all one turn of the page.
        let answer = await page.finish()

        XCTAssertEqual(answer?.text, "Мы хотели поехать туда.")
    }
}

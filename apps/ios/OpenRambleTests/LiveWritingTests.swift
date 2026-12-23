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

    func fail() { failing = true }
    /// The next decodes take until they are told to stop.
    func slowNext(_ count: Int) { slow = count }

    func hear(_ samples: [Float], _ shouldYield: @Sendable () -> Bool) async throws -> ASRResult {
        started += 1
        if failing { throw ASREngineError.inferenceFailed("boom") }
        if slow > 0 {
            slow -= 1
            while !shouldYield() { try await Task.sleep(for: .milliseconds(2)) }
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

@MainActor
final class LiveWritingTests: XCTestCase {
    private func page(_ ear: Ear) -> LiveWriting {
        LiveWriting(listen: { samples, shouldYield in try await ear.hear(samples, shouldYield) })
    }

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
        // Let the look begin, then stop the take while it is still running.
        while await ear.started == 0 { await Task.yield() }

        let answer = await page.finish()
        let heard = try XCTUnwrap(answer)

        XCTAssertEqual(heard.text, "heard 3 seconds")
        let calls = await ear.calls
        XCTAssertEqual(calls, [
            .init(samples: 52_800, gaveWay: true),
            .init(samples: 56_000, gaveWay: false),
        ], "the look stopped at once; the last words did not wait for it")
        XCTAssertEqual(page.tentative, "", "a look that gave way shows nothing")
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
        // The look at the breath was overtaken by the piece and never ran.
        XCTAssertEqual(calls.map(\.samples), [261_600, 58_400], "only the tail is left when the take stops")
        // The tail's words are timed from the start of the take.
        for (start, expected) in zip(heard.words.map(\.start), [0, 1, 2, 16.35, 17.35, 18.35]) {
            XCTAssertEqual(start, expected, accuracy: 0.0001)
        }
        XCTAssertEqual(heard.words.count, 6)
    }

    /// The engine is asked in two ways: a look leaves out the marks that would
    /// come and go, and everything that stays has them.
    func testALookIsHeardApartFromWhatIsKept() async throws {
        func answer(_ text: String) -> LiveWriting.Listen {
            { samples, _ in ASRResult(text: text, audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01) }
        }
        let page = LiveWriting(listen: answer("what is kept."), look: answer("what is seen"))
        page.hear(speech(seconds: 3))
        page.hear(quiet(seconds: 0.5))
        await page.idle()
        XCTAssertEqual(page.tentative, "What is seen")
        let heard = await page.finish()
        XCTAssertEqual(heard?.text, "what is kept.")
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
        XCTAssertEqual(calls.map(\.samples), [261_600, 288_000], "the piece again, with the tail")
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
}

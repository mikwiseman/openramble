import XCTest
@testable import DictationCore

final class TakeLanguageTests: XCTestCase {
    func testOnlyTheExpectedHelperReadsBeforeTheFirstWords() async throws {
        let sound = [Float](repeating: 0.3, count: 25 * 16_000)
        for english in [false, true] {
            for audioFirst in [false, true] {
                let russianRead = MeasurementBox<Bool>()
                var source = SecondEarSource(
                    taught: [], readers: [.english: { _, _ in nil }, .russian: { _, _ in nil }], isEnglish: { _ in true }
                )
                source.leadingEnglish = LeadingEnglishSource { _, _ in "unconfirmed words from a piece" }
                source.leading = LeadingEarSource(
                    voice: { _ in .init(mark: [], lock: [1, 1, 1, 1]) },
                    isExpected: { english } // A later prediction now says the opposite.
                ) { _, _, _ in
                    russianRead.set(true)
                    return []
                }
                let take = try XCTUnwrap(source.follow(expectsEnglish: english))
                let writer = try XCTUnwrap(take.english)
                if audioFirst { writer.hear(sound) }
                take.submit(.unbroken(samples: sound, baseOffset: 0))
                _ = await take.leading?.reading(of: sound.indices)
                if !audioFirst { writer.hear(sound) }
                XCTAssertEqual(writer.hasBegun, english)
                XCTAssertEqual(russianRead.get() == true, !english)
                take.cancel()
            }
        }
    }

    func testAChangeOfMicrophoneMixKeepsThePrediction() async throws {
        let called = MeasurementBox<Bool>()
        let leading = LeadingEnglishSource(hearAhead: { _ in called.set(true) }) { _, _ in nil }
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }, .english: { _, _ in nil }])
        source.leadingEnglish = leading
        let early = try XCTUnwrap(source.follow(expectsEnglish: false)?.english)
        early.hear([Float](repeating: 0.3, count: 32_000))
        let writing = EnglishWriting(source, samples: [Float](repeating: 0.4, count: 32_000), early: early)
        writing.hearAhead()
        try await Task.sleep(for: .milliseconds(100))
        writing.cancel()
        XCTAssertNil(called.get())
    }

    @MainActor
    func testOnlyConfirmedWordsChangeTheNextPrediction() async throws {
        for (text, suppressed, previous, expected) in [
            ("we should call the printer", true, false, false),
            ("we should call the printer", false, false, true),
            ("давайте позвоним завтра", false, true, false),
            ("OK", false, true, true),
        ] {
            let capture = FakeCapture()
            await capture.setBufferedSamples([Float](repeating: 0.2, count: 32_000))
            let answer = ASRResult(text: text, audioDuration: 2, processingDuration: 0)
            let controller = DictationController(
                capture: capture, transcribe: { _ in answer }, transcribeSamples: { _ in answer },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
            )
            controller.expectsEnglish = previous
            var confirmed: [SecondEar.Language] = []
            controller.onConfirmedLanguage = { confirmed.append($0) }
            controller.secondEar = {
                SecondEarSource(taught: [], readers: [.english: { _, _ in nil }, .russian: { _, _ in nil }], isEnglish: { _ in true })
            }
            if suppressed { controller.evaluateVoiceLock = { _ in .suppressStranger(score: 0) } }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<500 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(controller.state, .listening)
            controller.stop()
            for _ in 0..<500 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(controller.state, .idle)
            XCTAssertEqual(confirmed, suppressed || text == "OK" ? [] : [expected ? .english : .russian])
            XCTAssertEqual(controller.expectsEnglish, expected, "\(text), suppressed \(suppressed)")
        }
    }
}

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
        let another = "これは明日の朝の会議です"
        for (text, suppressed, previous, expected) in [
            (another, false, true, false),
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
            var kept: [LastLanguage] = []
            controller.onLastLanguage = { kept.append($0) }
            controller.secondEar = {
                SecondEarSource(taught: [], readers: [.english: { _, _ in nil }, .russian: { _, _ in nil }], isEnglish: { _ in true })
            }
            if suppressed { controller.evaluateVoiceLock = { _ in .suppressStranger(score: 0) } }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(controller.state, .listening)
            controller.stop()
            for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(controller.state, .idle)
            XCTAssertEqual(confirmed, suppressed || text == "OK" || text == another ? [] : [expected ? .english : .russian])
            XCTAssertEqual(controller.expectsEnglish, expected, "\(text), suppressed \(suppressed)")
            // What the next start is told is what this one expects now.
            XCTAssertEqual(kept, text == another ? [.another] : confirmed.map { LastLanguage($0) })
            if let last = kept.last {
                let start = LastLanguage.atTheStart(kept: last.rawValue, newest: "ru", ramble: "ru")
                XCTAssertEqual(start.expectsEnglish, controller.expectsEnglish)
            }
        }
    }

    func testAStartKnowsTheLastDictation() {
        typealias Start = LastLanguage.AtTheStart
        let english = Start(expectsEnglish: true, previous: .english), russian = Start(expectsEnglish: false, previous: .russian)
        let another = Start(expectsEnglish: false, previous: nil)
        // The note is newer than History, which may be off.
        for newest in ["ru", "de", nil] {
            XCTAssertEqual(LastLanguage.atTheStart(kept: "en", newest: newest, ramble: "ru"), english)
        }
        for newest in ["en", nil] {
            XCTAssertEqual(LastLanguage.atTheStart(kept: "ru", newest: newest, ramble: "en"), russian)
            XCTAssertEqual(LastLanguage.atTheStart(kept: "another", newest: newest, ramble: "en"), another)
        }
        // Up to 0.78.0 nobody noted it. A note that can't be read is none.
        for kept in [nil, "", "english"] {
            XCTAssertEqual(LastLanguage.atTheStart(kept: kept, newest: "en-US", ramble: "ru"), english)
            XCTAssertEqual(LastLanguage.atTheStart(kept: kept, newest: "ru", ramble: "en"), russian)
            XCTAssertEqual(LastLanguage.atTheStart(kept: kept, newest: "de", ramble: "en"), another)
        }
    }

    /// Nobody has dictated yet. What Ramble speaks itself is a guess and no dictation.
    func testTheVeryFirstStartGoesByTheLanguageOfRamble() {
        XCTAssertEqual(LastLanguage.atTheStart(kept: nil, newest: nil, ramble: "en"), .init(expectsEnglish: true, previous: nil))
        for ramble in ["ru", "de", ""] {
            XCTAssertEqual(LastLanguage.atTheStart(kept: nil, newest: nil, ramble: ramble), .init(expectsEnglish: false, previous: nil))
        }
    }

    @MainActor
    func testTakeRecoveredFromSilenceConfirmsLanguage() async throws {
        let capture = FakeCapture()
        await capture.setBufferedSamples([Float](repeating: 0.1, count: 32_000))
        let empty = ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture, transcribe: { _ in empty }, transcribeSamples: { _ in empty },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline() }
        )
        controller.expectsEnglish = true
        var confirmed: [SecondEar.Language] = []
        controller.onConfirmedLanguage = { confirmed.append($0) }
        var kept: [LastLanguage] = []
        controller.onLastLanguage = { kept.append($0) }
        let steps = (0..<20).map {
            WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.4, loudness: Float($0) / 10 - 1, isVoiced: true)
        }
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { _, _ in nil }, .russian: { _, _ in "давайте позвоним завтра" }],
                isEnglish: { _ in true }
            )
            source.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }
            return source
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Давайте позвоним завтра"])
        XCTAssertEqual(confirmed, [.russian])
        XCTAssertFalse(controller.expectsEnglish)
        XCTAssertEqual(kept, [.russian])
    }
}

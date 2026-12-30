import XCTest
@testable import DictationCore

/// Pure rule and controller wiring for loud cafe takes that Voice Lock leaves
/// without a word (`LoudEmptyTake`).
@MainActor
final class LoudEmptyTakeTests: XCTestCase {
    private nonisolated static let speech = [Float](repeating: 0.1, count: 48_000)

    /// `steps` 80 ms rows with identical short/long likeness, energy and voiced flag.
    nonisolated private static func uniformVoice(
        short: Float,
        long: Float,
        loudness: Float = 1,
        voiced: Float = 1,
        steps: Int = 25
    ) -> LeadingEarSource.Voice {
        .init(
            mark: [1],
            lock: (0..<steps).flatMap { _ in [short, long, loudness, voiced] }
        )
    }

    /// 25 voiced steps where every fifth step is loudest (`loudness = 1`) with
    /// `loudLong` and the other four are quieter (`loudness = 0`) with `quietLikeness`.
    nonisolated private static func splitLoudnessVoice(
        loudShort: Float,
        loudLong: Float,
        quietLikeness: Float,
        steps: Int = 25
    ) -> LeadingEarSource.Voice {
        .init(
            mark: [1],
            lock: (0..<steps).flatMap { index in
                if index % 5 == 4 {
                    [loudShort, loudLong, Float(1), Float(1)]
                } else {
                    [quietLikeness, quietLikeness, Float(0), Float(1)]
                }
            }
        )
    }

    // MARK: - Pure numbers

    func testExactThresholdsAndBothBorders() {
        // Exact boundary: loudest == 0.12 (top 20%), likeness == 0.10 across all 25 voiced steps.
        XCTAssertTrue(LoudEmptyTake.ownerLikelySpoke(
            in: Self.splitLoudnessVoice(loudShort: 0.08, loudLong: 0.12, quietLikeness: 0.10)
        ))
        XCTAssertTrue(LoudEmptyTake.ownerLikelySpoke(in: Self.uniformVoice(short: 0.20, long: 0.25)))

        // Loudest fifth below 0.12 fails even when overall likeness >= 0.10.
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: Self.uniformVoice(short: 0.30, long: 0.119)))

        // Overall likeness below 0.10 fails even when loudest fifth >= 0.12.
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: Self.uniformVoice(short: 0.07, long: 0.12)))

        // Loudest fifth specifically inspects the top 20% by loudness.
        XCTAssertTrue(LoudEmptyTake.ownerLikelySpoke(
            in: Self.splitLoudnessVoice(loudShort: 0.12, loudLong: 0.12, quietLikeness: 0.10)
        ))
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(
            in: Self.splitLoudnessVoice(loudShort: 0.11, loudLong: 0.11, quietLikeness: 0.50)
        ))
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(
            in: Self.splitLoudnessVoice(loudShort: 0.30, loudLong: 0.30, quietLikeness: 0.0)
        ))
    }

    func testShortUnvoicedAndMalformedRowsSayNo() {
        // Too short (< 19 steps = 1.52 s): tap or tiny clip.
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: Self.uniformVoice(short: 0.5, long: 0.5, steps: 18)))
        XCTAssertTrue(LoudEmptyTake.ownerLikelySpoke(in: Self.uniformVoice(short: 0.5, long: 0.5, steps: 19)))

        // Unvoiced steps cannot satisfy loudest fifth.
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: Self.uniformVoice(short: 0.5, long: 0.5, voiced: 0)))
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: Self.uniformVoice(short: 0.5, long: 0.5, voiced: 0.5)))

        // Empty, ragged, NaN, or infinite rows fail closed.
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: .init(mark: [1], lock: [])))
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: .init(mark: [1], lock: Array(repeating: 0.5, count: 77))))
        var withNaN = Self.uniformVoice(short: 0.5, long: 0.5).lock
        withNaN[1] = .nan
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: .init(mark: [1], lock: withNaN)))
        var withInf = Self.uniformVoice(short: 0.5, long: 0.5).lock
        withInf[1] = .infinity
        XCTAssertFalse(LoudEmptyTake.ownerLikelySpoke(in: .init(mark: [1], lock: withInf)))
    }

    /// Each helper writes whispers of its own language better, and nothing else.
    func testTheWordsOfABlankWhisperComeFromTheHelperOfItsLanguage() async {
        func words(_ own: String, _ helped: String?) async -> (String?, asked: SecondEar.Language?) {
            var asked: SecondEar.Language?
            let text = await LoudEmptyTake.whisper(own, isEnglish: { $0.contains("Meet") }) { asked = $0; return helped }
            return (text, asked)
        }
        let own = "Встретимся завтра у старой аптеки.", english = "Meet me at the old pharmacy."
        for (own, helped, expected, asks) in [
            (own, "Встретимся завтра у старой библиотеки.", "Встретимся завтра у старой библиотеки.", .russian),
            (own, nil, own, .russian), (own, "", own, .russian), (own, "…", own, .russian),
            // Too little of it, or not Russian.
            (own, "Встретимся завтра.", own, .russian),
            (own, "Meet me tomorrow at the pharmacy.", own, .russian),
            (english, "Meet me at the old library.", "Meet me at the old library.", .english),
            (english, nil, english, .english), (english, "Meet me.", english, .english),
            (english, "Мит ми эт зе олд фармаси.", english, .english),
            // What it doesn't know stays, and so does every other language.
            ("Открой Safari и найди аптеку.", "Открой сафари и найди аптеку.", "Открой Safari и найди аптеку.", nil),
            ("Triff mich an der alten Apotheke.", "Trip me at the old pharmacy.", "Triff mich an der alten Apotheke.", nil),
            ("Зустрінемося завтра біля аптеки.", "Встретимся завтра у аптеки.", "Зустрінемося завтра біля аптеки.", nil),
        ] as [(String, String?, String, SecondEar.Language?)] {
            let (text, asked) = await words(own, helped)
            XCTAssertEqual(text, expected)
            XCTAssertEqual(asked, asks, own)
        }
        // Where others are in the sound, only the Russian helper's words are the person's.
        for (own, helped, expected) in [
            (own, "Встретимся завтра у старой библиотеки.", "Встретимся завтра у старой библиотеки."),
            (own, nil, nil), (own, "Встретимся завтра.", nil), (english, "Meet me at the old library.", nil),
            ("Открой Safari и найди аптеку.", "Открой сафари и найди аптеку.", nil),
        ] as [(String, String?, String?)] {
            let text = await LoudEmptyTake.whisper(own, besidePeople: true, isEnglish: { $0.contains("Meet") }) { _ in helped }
            XCTAssertEqual(text, expected)
        }
    }

    func testShouldShowCardRequiresEveryCondition() {
        let likely = Self.uniformVoice(short: 0.15, long: 0.18)
        let unlikely = Self.uniformVoice(short: 0.05, long: 0.08)

        XCTAssertTrue(LoudEmptyTake.shouldShowCard(
            kept: true, leftOutByLock: true, lockCouldNotCheck: false, isTap: false, cleanedMixVoice: likely
        ))
        XCTAssertFalse(LoudEmptyTake.shouldShowCard(
            kept: false, leftOutByLock: true, lockCouldNotCheck: false, isTap: false, cleanedMixVoice: likely
        ), "not kept in History")
        XCTAssertFalse(LoudEmptyTake.shouldShowCard(
            kept: true, leftOutByLock: false, lockCouldNotCheck: false, isTap: false, cleanedMixVoice: likely
        ), "not left out by Voice Lock")
        XCTAssertFalse(LoudEmptyTake.shouldShowCard(
            kept: true, leftOutByLock: true, lockCouldNotCheck: true, isTap: false, cleanedMixVoice: likely
        ), "Voice Lock could not check voices")
        XCTAssertFalse(LoudEmptyTake.shouldShowCard(
            kept: true, leftOutByLock: true, lockCouldNotCheck: false, isTap: true, cleanedMixVoice: likely
        ), "tap by mistake")
        XCTAssertFalse(LoudEmptyTake.shouldShowCard(
            kept: true, leftOutByLock: true, lockCouldNotCheck: false, isTap: false,
            historyEndsWithApp: true, cleanedMixVoice: likely
        ), "History is turned off")
        XCTAssertFalse(LoudEmptyTake.shouldShowCard(
            kept: true, leftOutByLock: true, lockCouldNotCheck: false, isTap: false, cleanedMixVoice: nil
        ), "no cleaned mix numbers")
        XCTAssertFalse(LoudEmptyTake.shouldShowCard(
            kept: true, leftOutByLock: true, lockCouldNotCheck: false, isTap: false, cleanedMixVoice: unlikely
        ), "numbers say stranger or noise")
    }

    // MARK: - Helper retry language ordering & output filtering

    func testHelperOrderPrefersEntryLanguageThenLastConfirmed() {
        let both: Set<SecondEar.Language> = [.english, .russian]
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: "en-US", lastConfirmed: .russian, installed: both),
            [.english, .russian]
        )
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: "ru-RU", lastConfirmed: .english, installed: both),
            [.russian, .english]
        )
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: nil, lastConfirmed: .english, installed: both),
            [.english, .russian]
        )
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: nil, lastConfirmed: .russian, installed: both),
            [.russian, .english]
        )
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: nil, lastConfirmed: nil, installed: both),
            [.russian, .english]
        )
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: "de", lastConfirmed: .english, installed: [.english]),
            [.english]
        )
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: "en", lastConfirmed: .english, installed: [.russian]),
            [.russian]
        )
        XCTAssertEqual(
            LoudEmptyTake.helperOrder(entryLanguage: "en", lastConfirmed: .english, installed: []),
            []
        )
    }

    func testAcceptsHelperTextChecksLanguageAndSpokenContent() {
        XCTAssertTrue(LoudEmptyTake.acceptsHelperText("Send the draft tonight.", for: .english))
        XCTAssertTrue(LoudEmptyTake.acceptsHelperText("Yes", for: .english))
        XCTAssertFalse(LoudEmptyTake.acceptsHelperText("...", for: .english))
        XCTAssertFalse(LoudEmptyTake.acceptsHelperText("   ", for: .english))
        XCTAssertFalse(LoudEmptyTake.acceptsHelperText("Отправь письмо вечером", for: .english))

        XCTAssertTrue(LoudEmptyTake.acceptsHelperText("Отправь письмо вечером.", for: .russian))
        XCTAssertTrue(LoudEmptyTake.acceptsHelperText("Отправил PR", for: .russian))
        XCTAssertFalse(LoudEmptyTake.acceptsHelperText("Send the draft tonight.", for: .russian))
        XCTAssertFalse(LoudEmptyTake.acceptsHelperText("...", for: .russian))
        XCTAssertFalse(LoudEmptyTake.acceptsHelperText("Привіт, як справи?", for: .russian))
    }

    func testReadInPiecesRejectsIncompleteTakeAndKeepsCompleteOrSilentEnd() async {
        let samples = [Float](repeating: 0.1, count: 30 * 16_000) + [Float](repeating: 0.2, count: 3 * 16_000)

        let incompleteEnglish = await LoudEmptyTake.readInPieces(samples) { slice in
            slice.first == 0.1 ? "Approve the order" : nil
        }
        XCTAssertNil(incompleteEnglish, "a failed piece must discard earlier pieces")

        let incompleteRussian = await LoudEmptyTake.readInPieces(samples) { slice in
            slice.first == 0.1 ? "Подтверди заказ" : nil
        }
        XCTAssertNil(incompleteRussian)

        let complete = await LoudEmptyTake.readInPieces(samples) { slice in
            slice.first == 0.1 ? "Approve the order" : "only after inspection"
        }
        XCTAssertEqual(complete, "Approve the order only after inspection")

        let silentTail = await LoudEmptyTake.readInPieces(samples) { slice in
            slice.first == 0.1 ? "Approve the order" : ""
        }
        XCTAssertEqual(silentTail, "Approve the order")
    }

    func testReadInPiecesReturnsNilWhenCancelledWhileLastSliceIsSuspended() async throws {
        let samples = [Float](repeating: 0.1, count: 30 * 16_000) + [Float](repeating: 0.2, count: 3 * 16_000)
        let enteredLast = Gate()
        let releaseLast = Gate()
        defer { Task { await releaseLast.open() } }

        let task = Task {
            await LoudEmptyTake.readInPieces(samples) { slice in
                if slice.first == 0.1 { return "Wash" }
                await enteredLast.open()
                await releaseLast.pass()
                return "the cup"
            }
        }
        await enteredLast.pass()
        task.cancel()
        await releaseLast.open()
        let result = await task.value
        XCTAssertNil(result, "cancellation while the final slice was suspended must discard its output")
    }

    func testHelperRetryDeadlineIsGenerousAndScalesWithAudio() {
        XCTAssertEqual(LoudEmptyTake.helperRetryDeadline(forSamples: 0), .seconds(10))
        XCTAssertEqual(LoudEmptyTake.helperRetryDeadline(forSamples: 2 * 16_000), .seconds(11))
        XCTAssertEqual(LoudEmptyTake.helperRetryDeadline(forSamples: 30 * 16_000), .seconds(25))
        XCTAssertEqual(LoudEmptyTake.helperRetryDeadline(forSamples: 33 * 16_000), .milliseconds(26_500))
    }

    func testFirstReaderRetryDeadlineIsGenerousAndScalesWithDuration() {
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: nil), .seconds(15))
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: 0), .seconds(15))
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: -4), .seconds(15))
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: .nan), .seconds(15))
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: .infinity), .seconds(15))
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: 2), .seconds(16))
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: 30), .seconds(30))
        XCTAssertEqual(LoudEmptyTake.firstReaderRetryDeadline(forDuration: 33), .milliseconds(31_500))
    }

    func testReadWithHelpersTimesOutStalledHelperAndFallsThroughToNext() async {
        let stall = Gate()
        defer { Task { await stall.open() } }
        let asked = MeasurementBox<[SecondEar.Language]>()
        let started = ContinuousClock.now
        let text = await LoudEmptyTake.readWithHelpers(
            order: [.russian, .english],
            deadline: .milliseconds(80)
        ) { language in
            asked.set((asked.get() ?? []) + [language])
            if language == .russian {
                await stall.pass()
                return "Позвони Вере завтра."
            }
            return "Call Vera tomorrow."
        }
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))
        XCTAssertEqual(asked.get(), [.russian, .english])
        XCTAssertEqual(text, "Call Vera tomorrow.")

        let allStalled = Gate()
        defer { Task { await allStalled.open() } }
        let startedAll = ContinuousClock.now
        let none = await LoudEmptyTake.readWithHelpers(
            order: [.english, .russian],
            deadline: .milliseconds(60)
        ) { _ in
            await allStalled.pass()
            return "Never in time."
        }
        XCTAssertLessThan(startedAll.duration(to: .now), .seconds(2))
        XCTAssertNil(none)
    }

    // MARK: - DictationController integration

    private final class StubCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let answer: @Sendable () async -> LeadingEarSource.Voice?
        private let lock = NSLock()
        private var cancelled = 0
        var cancelCount: Int { lock.withLock { cancelled } }

        init(_ answer: @escaping @Sendable () async -> LeadingEarSource.Voice?) {
            self.answer = answer
        }

        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
        func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? { await answer() }
        func cancel() { lock.withLock { cancelled += 1 } }
    }

    private struct RunOutcome {
        var notices: [DictationNotice] = []
        var archived: [String] = []
        var attentionPlays = 0
        var cleanerCancels = 0
    }

    private actor TimedCapture: AudioCapturing {
        private let duration: TimeInterval
        private let samples: [Float]
        private let file = URL(fileURLWithPath: "/tmp/loud-empty-take-test.wav")
        /// How long the file is still being written after the key came up.
        private let writing: Duration

        init(duration: TimeInterval, samples: [Float], writing: Duration = .zero) {
            self.duration = duration
            self.samples = samples
            self.writing = writing
        }

        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, duration) }
        func takeBufferedSamples() async -> [Float]? { samples }
        func freezeRecording() async throws -> CapturedRecording {
            let written = Task { [file, writing] () async throws -> URL in
                try await Task.sleep(for: writing)
                return file
            }
            return CapturedRecording(
                url: file, duration: duration, samples: samples, readableTask: written, durableTask: written
            )
        }
        func abortRecording() async {}
    }

    private func runWordlessLockedTake(
        duration: TimeInterval = 3,
        kept: Bool = true,
        historyOff: Bool = false,
        filterSuppresses: Bool = false,
        samples: [Float] = speech,
        mixVoice: @escaping @Sendable () async -> LeadingEarSource.Voice?
    ) async throws -> RunOutcome {
        let capture = TimedCapture(duration: duration, samples: samples)
        let inserter = FakeInserter()
        let overlay = FakeOverlay()
        let sounds = FakeSounds()
        let cleaner = StubCleaner(mixVoice)
        let text = filterSuppresses ? "Can I get a latte?" : ""
        let conditioned = !filterSuppresses
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: text, audioDuration: duration, processingDuration: 0, usedSpeakerConditioning: conditioned) },
            transcribeSamples: { _ in ASRResult(text: text, audioDuration: duration, processingDuration: 0, usedSpeakerConditioning: conditioned) },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds
        )
        if filterSuppresses {
            controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0.08) }
        }
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        if historyOff { controller.historyEndsWithApp = { true } }
        var outcome = RunOutcome()
        controller.onTakeFinished = { text, _, _, _, _ in
            guard kept else { return false }
            outcome.archived.append(text)
            return true
        }
        controller.onNotice = { outcome.notices.append($0) }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .idle)
        // Let overlay / sound dispatchers drain.
        try await Task.sleep(for: .milliseconds(30))
        outcome.attentionPlays = await sounds.attentionPlays
        outcome.cleanerCancels = cleaner.cancelCount
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
        return outcome
    }

    func testLoudEmptyTakeShowsQuietActionableCardWhenMixSaysOwnerSpoke() async throws {
        let voice = Self.uniformVoice(short: 0.14, long: 0.16)
        let result = try await runWordlessLockedTake { voice }

        XCTAssertEqual(result.archived, [""])
        XCTAssertEqual(result.notices.count, 1)
        let notice = try XCTUnwrap(result.notices.first)
        XCTAssertEqual(notice.kind, .info)
        XCTAssertEqual(notice.message, "Too noisy to be sure what you said. The recording is in Ramble.")
        XCTAssertEqual(notice.wordsDidNotLand, false, "no attention sound")
        XCTAssertNotNil(notice.readAgainSession)
        XCTAssertEqual(result.attentionPlays, 0, "quiet card plays no sound")
        XCTAssertGreaterThanOrEqual(result.cleanerCancels, 1)
    }

    /// No card with a button then, only what every take without words says.
    func testLoudEmptyTakeOffersNothingWhenNumbersSayNo() async throws {
        let voice = Self.uniformVoice(short: 0.05, long: 0.08)
        let result = try await runWordlessLockedTake { voice }

        XCTAssertEqual(result.archived, [""])
        XCTAssertEqual(result.notices.map(\.message), ["Nothing was recognized. The recording is in Ramble."])
        XCTAssertNil(result.notices.first?.readAgainSession)
    }

    /// The two numbers of a room without a voice are made of noise and can say yes, too.
    func testARoomWithoutAVoiceWasNotTooLoud() async throws {
        let voice = Self.uniformVoice(short: 0.20, long: 0.25)
        let room = BlankWhisperTests.sound(breath: 0, voice: 0, room: 0.05)
        XCTAssertFalse(SilentTakePolicy.isQuiet(room))
        for refusesWords in [false, true] {
            let result = try await runWordlessLockedTake(filterSuppresses: refusesWords, samples: room) { voice }
            XCTAssertEqual(result.archived, [""])
            XCTAssertEqual(result.notices.map(\.message), ["Too quiet to hear. The recording is in Ramble."])
            XCTAssertNil(result.notices.first?.readAgainSession)
        }
    }

    func testLoudEmptyTakeShowsNoCardWhenHistoryRefuses() async throws {
        let voice = Self.uniformVoice(short: 0.20, long: 0.25)
        let result = try await runWordlessLockedTake(kept: false) { voice }

        XCTAssertTrue(result.archived.isEmpty)
        XCTAssertEqual(result.notices.count, 1)
        XCTAssertNil(result.notices.first?.readAgainSession)
        XCTAssertNotEqual(result.notices.first?.message, "Too noisy to be sure what you said. The recording is in Ramble.")
    }

    func testLoudEmptyTakeShowsNoCardWhenHistoryIsOff() async throws {
        let voice = Self.uniformVoice(short: 0.20, long: 0.25)
        let result = try await runWordlessLockedTake(historyOff: true) { voice }

        XCTAssertEqual(result.archived, [""])
        XCTAssertEqual(
            result.notices.map(\.message), ["Nothing was recognized. The recording stays only until you quit Ramble."]
        )
        XCTAssertNil(result.notices.first?.readAgainSession)
    }

    func testAccidentalTapNeverShowsLoudEmptyCard() async throws {
        let voice = Self.uniformVoice(short: 0.30, long: 0.35)
        let result = try await runWordlessLockedTake(duration: 0.2) { voice }

        XCTAssertNil(result.notices.first?.readAgainSession)
        XCTAssertNotEqual(result.notices.first?.message, "Too noisy to be sure what you said. The recording is in Ramble.")
    }

    func testSlowMixVoiceTimesOutQuietly() async throws {
        let started = ContinuousClock.now
        let result = try await runWordlessLockedTake {
            try? await Task.sleep(for: .seconds(20))
            return Self.uniformVoice(short: 0.30, long: 0.35)
        }
        XCTAssertLessThan(started.duration(to: .now), .seconds(5))
        XCTAssertEqual(result.archived, [""])
        XCTAssertEqual(result.notices.map(\.message), ["Nothing was recognized. The recording is in Ramble."])
        XCTAssertNil(result.notices.first?.readAgainSession)
    }

    /// Nothing was written, so he says it again at once. The question whether it was too
    /// loud doesn't keep his next take from being written.
    func testTheNextTakeDoesNotWaitForTheQuestion() async throws {
        let speech = Self.speech, asked = MeasurementBox<Bool>()
        let cleaner = StubCleaner {
            asked.set(true)
            // It never answers, and only ends when nobody waits for it any more.
            try? await Task.sleep(for: .seconds(3600))
            return nil
        }
        let empty = ASRResult(text: "", audioDuration: 3, processingDuration: 0, usedSpeakerConditioning: true)
        let controller = DictationController(
            // The next key goes down before the file is there: the question stays open all the same.
            capture: TimedCapture(duration: 3, samples: speech, writing: .milliseconds(60)), transcribe: { _ in empty },
            transcribeSamples: { _ in empty }, inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        // The question's own time stands still here: only the next take can end it.
        let clock = HandClock()
        controller.takeClock = clock
        var kept = 0
        controller.onTakeFinished = { _, _, _, _, _ in kept += 1; return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<30_000 where asked.get() != true { try await Task.sleep(for: .milliseconds(2)) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where !controller.isNextTakeOpen { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(kept, 0, "the question is still open")
        controller.stop()
        for _ in 0..<12_000 where kept == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(kept, 1, "the next take ends it at once")
        // Nobody waits behind the second one, so its question may take its time.
        for _ in 0..<1000 where controller.state != .idle {
            clock.advance(by: .milliseconds(100))
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(kept, 2)
    }

    func testVoiceLockSuppressedTakeShowsQuietCardWhenMixSaysOwnerSpoke() async throws {
        let voice = Self.uniformVoice(short: 0.14, long: 0.16)
        let result = try await runWordlessLockedTake(filterSuppresses: true) { voice }

        XCTAssertEqual(result.archived, [""])
        XCTAssertEqual(result.notices.count, 1)
        XCTAssertEqual(result.notices.first?.message, "Too noisy to be sure what you said. The recording is in Ramble.")
        XCTAssertEqual(result.notices.first?.wordsDidNotLand, false)
        XCTAssertNotNil(result.notices.first?.readAgainSession)
        XCTAssertEqual(result.attentionPlays, 0)
    }
}

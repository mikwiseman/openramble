import Foundation
import XCTest
@testable import DictationCore

/// Deterministic regression suite for the whisper & dual-helper cadence bugs:
/// 1. Cleaner `mix()` stall (245 ms) before whisper `hearAhead` and when `isKnownNotToClean`.
/// 2. Doomed non-whisper `CohereSecondEar` decodes & late cancellation of `take.writing` in `whisperLead`.
/// 3. Duplicate WeSpeaker scans bypassing `TakeScope.whisperVoice` (`hearAhead`, `firstReading`, `lead`, `englishFromSilence`, `recoverLostWords`).
/// 4. Inactive `take.writing` clamping Russian `source.limit` to English's 350 ms `patience`.
/// 5. `TakeScope` non-cancelling waiter join, `RefusedSound` key isolation, and immediate `cancel()`/`endOptionalWaits()` wakeup.
final class WhisperCadenceRegressionTests: XCTestCase {
    // MARK: - Helpers

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private final class Stamp: @unchecked Sendable {
        private let lock = NSLock()
        private var instant: ContinuousClock.Instant?
        func markIfUnset() {
            lock.withLock { if instant == nil { instant = ContinuousClock.now } }
        }
        var value: ContinuousClock.Instant? { lock.withLock { instant } }
    }

    private final class StubCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let isKnownNotToClean: Bool
        let mixDelay: Duration
        let mixCalls = Counter()
        let mixVoiceCalls = Counter()

        init(isKnownNotToClean: Bool = false, mixDelay: Duration = .zero) {
            self.isKnownNotToClean = isKnownNotToClean
            self.mixDelay = mixDelay
        }

        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
        func mix(_: [Float]) async -> [Float]? {
            mixCalls.increment()
            if mixDelay > .zero { try? await Task.sleep(for: mixDelay) }
            return nil
        }
        func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? {
            mixVoiceCalls.increment()
            return nil
        }
        func cancel() {}
    }

    private final class CountingPipeline: TextProcessing, @unchecked Sendable {
        private let inner = TextPipeline(replacements: [])
        let runCalls = Counter()
        var isWordForWord: Bool { inner.isWordForWord }

        func run(_ text: String) -> TextPipeline.Run {
            runCalls.increment()
            return inner.run(text)
        }

        func run(
            _ text: String,
            timedWords: [TimedWordSpan],
            scoreSpan: AcousticSpanScorer?
        ) -> TextPipeline.Run {
            runCalls.increment()
            return inner.run(text, timedWords: timedWords, scoreSpan: scoreSpan)
        }
    }

    private static func makeSamples(seconds: Double) -> [Float] {
        [Float](repeating: 0.05, count: Int(seconds * 16_000))
    }

    private static func makeWords(_ text: String, duration: TimeInterval) -> [ASRResult.Word] {
        let parts = text.split(separator: " ").map(String.init)
        guard !parts.isEmpty else { return [] }
        let step = duration / Double(parts.count)
        return parts.enumerated().map { idx, word in
            ASRResult.Word(text: word, start: Double(idx) * step, end: Double(idx + 1) * step, confidence: 0.8)
        }
    }

    private static func activeWhisperSteps(count: Int = 20) -> [WhisperMode.Step] {
        (0..<count).map { _ in
            WhisperMode.Step(spokenLong: 0.20, whisperedLong: 0.55, loudness: 0.5, isVoiced: true)
        }
    }

    private static func spokenOnlySteps(count: Int = 20) -> [WhisperMode.Step] {
        (0..<count).map { _ in
            WhisperMode.Step(spokenLong: 0.72, whisperedLong: 0.22, loudness: 0.7, isVoiced: true)
        }
    }

    private static func fullVoice(whisperSteps: [WhisperMode.Step], lockRows: Int = 16) -> LeadingEarSource.Voice {
        var lock: [Float] = []
        lock.reserveCapacity(lockRows * 4)
        for _ in 0..<lockRows {
            // [sim_short, sim_long, rel_energy, voiced]
            lock.append(contentsOf: [0.85, 0.85, 0.5, 1.0])
        }
        return LeadingEarSource.Voice(
            mark: [Float](repeating: 0.25, count: 256),
            lock: lock,
            whisperSteps: whisperSteps,
            spokenWholeSimilarity: 0.35
        )
    }

    private static func isLatinEnglish(_ text: String) -> Bool {
        !text.isEmpty && !text.contains(where: { ("а"..."я").contains($0) || ("А"..."Я").contains($0) })
    }

    // MARK: - 1. Short English whisper: no 245 ms cleaner stall, 1 voice scan, 0 doomed decodes

    func testWhisperHearAheadBypassesCleanerMixAndAvoidsDoomedDecodes() async throws {
        let samples = Self.makeSamples(seconds: 3.0)
        let scope = TakeScope(end: ContinuousClock.now + .seconds(3), expectsEnglish: true)
        let voiceCalls = Counter()
        let aheadStarted = Stamp()
        let nonWhisperDecodes = Counter()
        let whisperDecodes = Counter()
        let activeVoice = Self.fullVoice(whisperSteps: Self.activeWhisperSteps())

        let voiceListener: LeadingEarSource.Listener = { _ in
            voiceCalls.increment()
            try? await Task.sleep(for: .milliseconds(10))
            return activeVoice
        }

        let leadingEnglish = LeadingEnglishSource(
            voice: voiceListener,
            hearAhead: { _, person in
                if case .known = person { aheadStarted.markIfUnset() }
            },
            read: { _, _, person in
                if case let .known(v) = person, !v.whisperSteps.isEmpty {
                    whisperDecodes.increment()
                    try? await Task.sleep(for: .milliseconds(30))
                    return "hello whispered world"
                }
                nonWhisperDecodes.increment()
                try? await Task.sleep(for: .milliseconds(200))
                return "doomed non whisper output"
            }
        )

        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "unlocked fallback" }],
            isEnglish: Self.isLatinEnglish
        )
        source.scope = scope
        source.whisperVoice = voiceListener
        source.leadingEnglish = leadingEnglish

        let cleaner = StubCleaner(isKnownNotToClean: false, mixDelay: .milliseconds(240))
        let writing = EnglishWriting(source, samples: samples, early: nil, cleaner: cleaner) {
            await cleaner.mix(samples)
        }

        let t0 = ContinuousClock.now
        writing.hearAhead()
        let firstWords = Self.makeWords("please close the front door", duration: 3.0)
        writing.begin(ASRResult(
            text: "please close the front door", words: firstWords, audioDuration: 3.0,
            processingDuration: 0.008, usedSpeakerConditioning: true
        ))
        // Let the single-flight voice check + whisper hearAhead settle before hearAgain.
        try? await Task.sleep(for: .milliseconds(35))

        let take = SecondHearing(
            text: "please close the front door",
            words: firstWords,
            samples: samples,
            stretches: [TakeStretch(range: samples.indices, text: "please close the front door")],
            early: nil,
            source: source,
            isLocked: true,
            pipeline: TextPipeline(replacements: []),
            scorer: nil,
            displaced: false,
            cleaning: nil,
            halfCleaned: nil,
            writing: writing,
            since: nil
        )

        let outcome = await DictationController.hearAgain(take)

        XCTAssertEqual(outcome.written?.text, "hello whispered world")
        XCTAssertEqual(
            voiceCalls.value, 1,
            "TakeScope.whisperVoice must be shared across hearAhead, begin, and whisperLead"
        )
        XCTAssertEqual(
            nonWhisperDecodes.value, 0,
            "EnglishWriting must not launch doomed non-whisper decodes on locked whispers"
        )
        XCTAssertEqual(whisperDecodes.value, 1)
        let started = try XCTUnwrap(aheadStarted.value, "Whisper hearAhead must start on recorded audio")
        XCTAssertLessThan(
            t0.duration(to: started), .milliseconds(150),
            "Whisper hearAhead must not wait 240 ms for cleaner mix"
        )

        // Also verify a 2-word English whisper (too short to say its language) does NOT cancel whisper hearAhead.
        let shortAheadStarted = ReadyLatch<Bool>()
        let shortAheadCancelled = Counter()
        var shortSource = source
        shortSource.scope = TakeScope(end: ContinuousClock.now + .seconds(3), expectsEnglish: true)
        shortSource.leadingEnglish = LeadingEnglishSource(
            voice: voiceListener,
            hearAhead: { _, person in
                if case .known = person {
                    shortAheadStarted.resolve(true)
                    await withTaskCancellationHandler {
                        try? await Task.sleep(for: .milliseconds(300))
                    } onCancel: {
                        shortAheadCancelled.increment()
                    }
                }
            },
            read: { _, _, _ in "hello world" }
        )
        let shortWriting = EnglishWriting(shortSource, samples: samples, early: nil, cleaner: cleaner) {
            await cleaner.mix(samples)
        }
        shortWriting.hearAhead()
        let shortEntered = await shortAheadStarted.wait(upTo: .milliseconds(150))
        XCTAssertEqual(shortEntered, true, "Short 2-word whisper hearAhead must start without waiting for cleaner mix")
        shortWriting.begin(ASRResult(
            text: "hello world", words: Self.makeWords("hello world", duration: 3.0), audioDuration: 3.0,
            processingDuration: 0.008, usedSpeakerConditioning: true
        ))
        XCTAssertEqual(shortAheadCancelled.value, 0, "Short 2-word English whisper must keep whisper hearAhead warm")
        shortWriting.cancel()
    }

    // MARK: - 2. Russian whisper cancels EnglishWriting ahead BEFORE OreLeadingEar runs

    func testRussianWhisperCancelsEnglishWritingAheadBeforeLeadingRead() async {
        let samples = Self.makeSamples(seconds: 3.0)
        let scope = TakeScope(end: ContinuousClock.now + .seconds(3), expectsEnglish: true)
        let activeVoice = Self.fullVoice(whisperSteps: Self.activeWhisperSteps())
        let voiceListener: LeadingEarSource.Listener = { _ in activeVoice }

        let aheadEntered = ReadyLatch<Bool>()
        let aheadCancelled = Counter()
        let aheadCancelledBeforeRuRead = Counter()

        let leadingEnglish = LeadingEnglishSource(
            voice: voiceListener,
            hearAhead: { _, _ in
                aheadEntered.resolve(true)
                await withTaskCancellationHandler {
                    try? await Task.sleep(for: .milliseconds(500))
                } onCancel: {
                    aheadCancelled.increment()
                }
            },
            read: { _, _, _ in nil }
        )

        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in nil }, .russian: { _, _ in nil }],
            isEnglish: Self.isLatinEnglish
        )
        source.scope = scope
        source.whisperVoice = voiceListener
        source.leadingEnglish = leadingEnglish

        let cleaner = StubCleaner(isKnownNotToClean: false, mixDelay: .milliseconds(240))
        let writing = EnglishWriting(source, samples: samples, early: nil, cleaner: cleaner) {
            await cleaner.mix(samples)
        }
        writing.hearAhead()
        // Give whisper hearAhead time to enter before Russian whisperLead starts.
        let entered = await aheadEntered.wait(upTo: .milliseconds(350))
        XCTAssertEqual(entered, true, "EnglishWriting.hearAhead should enter before whisperLead")

        source.leading = LeadingEarSource(voice: voiceListener) { _, _, _ in
            if aheadCancelled.value > 0 { aheadCancelledBeforeRuRead.increment() }
            return [Self.makeWords("привет тихий мир", duration: 3.0)]
        }

        let firstWords = Self.makeWords("привет мир", duration: 3.0)
        let take = SecondHearing(
            text: "привет мир",
            words: firstWords,
            samples: samples,
            stretches: [TakeStretch(range: samples.indices, text: "привет мир")],
            early: nil,
            source: source,
            isLocked: true,
            pipeline: TextPipeline(replacements: []),
            scorer: nil,
            displaced: false,
            cleaning: nil,
            halfCleaned: nil,
            writing: writing,
            since: nil
        )

        let outcome = await DictationController.hearAgain(take)
        XCTAssertEqual(outcome.written?.text, "привет тихий мир")
        XCTAssertEqual(
            aheadCancelledBeforeRuRead.value, 1,
            "take.writing (and its Scribe hearAhead) must be cancelled before Russian whisper decode starts"
        )
    }

    // MARK: - 3. Non-whisper Russian take skips inactive take.writing, keeps full limit, reuses scope voice

    func testNonWhisperRussianTakeSkipsInactiveWritingKeepsBudgetAndReusesScopeVoice() async {
        let samples = Self.makeSamples(seconds: 3.0)
        let scope = TakeScope(end: ContinuousClock.now + .seconds(3), expectsEnglish: true)
        let voiceCalls = Counter()
        let spokenVoice = Self.fullVoice(whisperSteps: Self.spokenOnlySteps())
        let voiceListener: LeadingEarSource.Listener = { _ in
            voiceCalls.increment()
            return spokenVoice
        }

        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in nil }, .russian: { _, _ in "привет мир" }],
            isEnglish: Self.isLatinEnglish
        )
        source.scope = scope
        source.whisperVoice = voiceListener
        source.leadingEnglish = LeadingEnglishSource(voice: voiceListener, hearAhead: { _, _ in }, read: { _, _, _ in nil })
        source.leading = LeadingEarSource(voice: voiceListener) { _, _, _ in
            // 280 ms > buggy English-clamped half-limit (175 ms), < true Russian half-limit (410 ms for 3s).
            try? await Task.sleep(for: .milliseconds(280))
            return [Self.makeWords("привет громкий мир", duration: 3.0)]
        }

        // The text rules are made at their first use, which can take longer than
        // the 130 ms this test has to spare.
        _ = TextPipeline(replacements: []).process("привет громкий мир")

        let writing = EnglishWriting(source, samples: samples, early: nil)
        let firstWords = Self.makeWords("привет мир", duration: 3.0)
        writing.begin(ASRResult(
            text: "привет мир", words: firstWords, audioDuration: 3.0,
            processingDuration: 0.01, usedSpeakerConditioning: true
        ))

        let take = SecondHearing(
            text: "привет мир",
            words: firstWords,
            samples: samples,
            stretches: [TakeStretch(range: samples.indices, text: "привет мир")],
            early: nil,
            source: source,
            isLocked: true,
            pipeline: TextPipeline(replacements: []),
            scorer: nil,
            displaced: false,
            cleaning: nil,
            halfCleaned: nil,
            writing: writing,
            since: nil
        )

        let resolvedWriting = await DictationController.writing(of: take)
        XCTAssertNil(resolvedWriting, "Inactive EnglishWriting on Russian take must not be returned")
        let outcome = await DictationController.hearAgain(take)
        XCTAssertEqual(voiceCalls.value, 1, "DictationController.lead must reuse settled scope.whisperVoice")
        XCTAssertEqual(
            outcome.written?.text, "привет громкий мир",
            "Russian source.limit must not be clamped to English's 350 ms patience"
        )
    }

    // MARK: - 4. Cleaner `isKnownNotToClean` skips 245 ms mix wait

    func testKnownNotToCleanSkipsMixWaitInEnglishWriting() async {
        let samples = Self.makeSamples(seconds: 2.0)
        let cleaner = StubCleaner(isKnownNotToClean: true, mixDelay: .milliseconds(240))
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: Self.isLatinEnglish)
        source.leadingEnglish = LeadingEnglishSource(hearAhead: { _ in }, read: { _, _ in "hello world" })

        let writing = EnglishWriting(source, samples: samples, early: nil, cleaner: cleaner) {
            await cleaner.mix(samples)
        }
        let t0 = ContinuousClock.now
        let resolved = await writing.sound()
        XCTAssertEqual(resolved.count, samples.count)
        XCTAssertEqual(cleaner.mixCalls.value, 0, "isKnownNotToClean must bypass cleaner.mix() completely")
        XCTAssertLessThan(t0.duration(to: .now), .milliseconds(100))
    }

    // MARK: - 5. `englishFromSilence` and `recoverLostWords` reuse `TakeScope` voice

    func testEnglishFromSilenceAndRecoverLostWordsReuseScopeVoice() async {
        let samples = Self.makeSamples(seconds: 2.0)
        let scope = TakeScope(end: ContinuousClock.now + .seconds(3), expectsEnglish: true)
        let voiceCalls = Counter()
        // Low spoken-long (< theta) with non-whispered mark so BlankTake.mayBeAWhisper runs if untaught,
        // OR voice with others so mixed path runs. Here test untaught whisper silence path (`whisperVoice == nil`)
        // after scope already cached the voice.
        var lock: [Float] = []
        for idx in 0..<25 {
            // [sim_short, sim_long, rel_energy, voiced] — quiet whisper-like owner voice with speech spread > 2.6 dB
            let relEnergy: Float = idx.isMultiple(of: 2) ? -0.5 : 0.5
            lock.append(contentsOf: [0.35, 0.35, relEnergy, 1.0])
        }
        let voice = LeadingEarSource.Voice(
            mark: [Float](repeating: 0.25, count: 256),
            lock: lock,
            whisperSteps: Self.spokenOnlySteps(count: 25),
            spokenWholeSimilarity: 0.42
        )
        let listener: LeadingEarSource.Listener = { _ in
            voiceCalls.increment()
            return voice
        }

        // Pre-populate scope.whisperVoice (as isWhispered / whisperFromSilenceOrOrdinary does).
        let cached = await scope.whisperVoice(samples: samples, ranges: [samples.indices], limit: .seconds(2), by: listener)
        XCTAssertNotNil(cached)
        XCTAssertEqual(voiceCalls.value, 1)

        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "hello silence" }],
            isEnglish: Self.isLatinEnglish
        )
        source.scope = scope
        source.leadingEnglish = LeadingEnglishSource(
            voice: listener,
            hearAhead: { _, _ in },
            read: { _, _, _ in "hello silence" }
        )

        let silence = await DictationController.englishFromSilence(samples, by: source, cleaner: nil)
        XCTAssertEqual(silence?.text, "hello silence")
        XCTAssertEqual(voiceCalls.value, 1, "englishFromSilence must reuse cached TakeScope voice")

        // Also verify recoverLostWords reuses TakeScope voice and skips mixVoice when isKnownNotToClean.
        let cleaner = StubCleaner(isKnownNotToClean: true)
        let context = DictationController.LostWordsContext(
            words: Self.makeWords("hello world", duration: 1.0),
            samples: samples,
            lockJudgement: .lockedOwnerAllowed,
            refused: .none,
            previousLanguage: .english,
            scope: scope,
            deadlineCap: nil,
            helper: source,
            cleaner: cleaner,
            voiceMarks: listener,
            whisperVoice: listener,
            transcribeSamples: nil,
            filling: .everyReader
        )
        _ = await DictationController.recoverLostWords(context)
        XCTAssertEqual(voiceCalls.value, 1, "recoverLostWords must reuse cached TakeScope voice")
        XCTAssertEqual(cleaner.mixVoiceCalls.value, 0, "recoverLostWords must skip cleaner.mixVoice when isKnownNotToClean")
    }

    // MARK: - 6. Safety: non-cancelling shorter waiter + RefusedSound isolation + cancel/endOptionalWaits wakeup

    func testTakeScopeNonCancellingJoinRefusedIsolationAndImmediateWakeup() async {
        let samples = Self.makeSamples(seconds: 2.0)
        let scope = TakeScope(end: ContinuousClock.now + .seconds(3))
        let listenerCalls = Counter()
        let activeVoice = Self.fullVoice(whisperSteps: Self.activeWhisperSteps())

        // Start slow full-take scan (200 ms).
        let sharedTask = Task {
            await scope.whisperVoice(samples: samples, ranges: [samples.indices], limit: .seconds(2)) { _ in
                listenerCalls.increment()
                try? await Task.sleep(for: .milliseconds(200))
                return activeVoice
            }
        }
        try? await Task.sleep(for: .milliseconds(20))

        // Shorter-deadline waiter cancelled directly at 35 ms exits promptly without hanging 200 ms or cancelling sharedTask.
        let t0 = ContinuousClock.now
        let joiner = Task {
            await scope.existingWhisperVoice(ranges: [samples.indices])
        }
        try? await Task.sleep(for: .milliseconds(35))
        joiner.cancel()
        let early = await joiner.value
        XCTAssertNil(early)
        XCTAssertLessThan(t0.duration(to: .now), .milliseconds(120), "Cancelled waiter must exit promptly without hanging on shared scan")
        let sharedValue = await sharedTask.value
        XCTAssertEqual(sharedValue, activeVoice, "Cancelling a shorter waiter must not cancel the shared scan")
        XCTAssertEqual(listenerCalls.value, 1)

        // RefusedSound uses a distinct allowed-ranges key and never reuses full-take voice.
        let refused = RefusedSound([0..<8_000])
        let door = SecondReadingDoor(refused)
        let refusedRanges = door.allowedRanges(in: samples.indices)
        XCTAssertNotEqual(refusedRanges, [samples.indices])
        let refusedCalls = Counter()
        let refusedVoice = await scope.whisperVoice(
            samples: door.allowedAudio(in: samples), ranges: refusedRanges, limit: .seconds(1)
        ) { _ in
            refusedCalls.increment()
            return nil
        }
        XCTAssertNil(refusedVoice)
        XCTAssertEqual(refusedCalls.value, 1, "RefusedSound subrange must not poison or reuse full-take voice cache")

        // cancel() wakes suspended waiters immediately.
        let cancelScope = TakeScope(end: ContinuousClock.now + .seconds(5))
        let cancelWaiter = Task {
            await cancelScope.whisperVoice(samples: samples, ranges: [samples.indices], limit: .seconds(5)) { _ in
                try? await Task.sleep(for: .seconds(5))
                return activeVoice
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        let tc = ContinuousClock.now
        cancelScope.cancel()
        let cancelResult = await cancelWaiter.value
        XCTAssertNil(cancelResult)
        XCTAssertLessThan(tc.duration(to: .now), .milliseconds(120))

        // endOptionalWaits() also wakes suspended waiters immediately while leaving take alive.
        let endScope = TakeScope(end: ContinuousClock.now + .seconds(5))
        let endWaiter = Task {
            await endScope.whisperVoice(samples: samples, ranges: [samples.indices], limit: .seconds(5)) { _ in
                try? await Task.sleep(for: .seconds(5))
                return activeVoice
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        let te = ContinuousClock.now
        endScope.endOptionalWaits()
        let endResult = await endWaiter.value
        XCTAssertNil(endResult)
        XCTAssertLessThan(te.duration(to: .now), .milliseconds(120))
        XCTAssertTrue(endScope.isAlive, "endOptionalWaits must leave take alive so plain words can paste")
    }

    // MARK: - 7. whisperLead skips eager processed(take) when .second wins, and cleaning resumes deferred writing

    func testWhisperLeadSkipsEagerPipelineAndCleaningResumesDeferredWriting() async {
        let samples = Self.makeSamples(seconds: 2.0)
        let activeVoice = Self.fullVoice(whisperSteps: Self.activeWhisperSteps())
        let voiceListener: LeadingEarSource.Listener = { _ in activeVoice }
        let pipeline = CountingPipeline()

        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "hello whispered world" }],
            isEnglish: Self.isLatinEnglish
        )
        source.scope = TakeScope(end: ContinuousClock.now + .seconds(3), expectsEnglish: true)
        source.whisperVoice = voiceListener
        source.leadingEnglish = LeadingEnglishSource(
            voice: voiceListener,
            hearAhead: { _, _ in },
            read: { _, _, _ in "hello whispered world" }
        )

        let words = Self.makeWords("hello world", duration: 2.0)
        let whisperTake = SecondHearing(
            text: "hello world",
            words: words,
            samples: samples,
            stretches: [TakeStretch(range: samples.indices, text: "hello world")],
            early: nil,
            source: source,
            isLocked: true,
            pipeline: pipeline,
            scorer: nil,
            displaced: false,
            cleaning: nil,
            halfCleaned: nil,
            writing: nil,
            since: nil
        )

        let whisperOutcome = await DictationController.hearAgain(whisperTake)
        XCTAssertEqual(whisperOutcome.written?.text, "hello whispered world")
        XCTAssertEqual(
            pipeline.runCalls.value, 1,
            "whisperLead must not eagerly run processed(take) on first text when .second wins"
        )

        // Part B: If cleaning != nil (e.g. lips override), leadEnglish must still resume a deferred EnglishWriting.
        let scope2 = TakeScope(end: ContinuousClock.now + .seconds(3), expectsEnglish: true)
        var source2 = source
        source2.scope = scope2
        source2.leadingEnglish = LeadingEnglishSource(
            voice: voiceListener,
            hearAhead: { _, _ in },
            read: { _, _, _ in "Please close the front door." }
        )
        let cleanWords = Self.makeWords("please close the front door", duration: 2.0)
        let writing = EnglishWriting(source2, samples: samples, early: nil)
        writing.begin(ASRResult(
            text: "please close the front door", words: cleanWords, audioDuration: 2.0,
            processingDuration: 0.01, usedSpeakerConditioning: true
        ))
        // Let initial whisper deferral settle before leadEnglish runs via cleaning != nil.
        try? await Task.sleep(for: .milliseconds(40))
        let prepared = TextPipeline(replacements: []).run("please close the front door")
        let cleanedTake = SecondHearing(
            text: "please close the front door",
            words: cleanWords,
            samples: samples,
            stretches: [TakeStretch(range: samples.indices, text: "please close the front door")],
            early: nil,
            source: source2,
            isLocked: true,
            pipeline: TextPipeline(replacements: []),
            scorer: nil,
            displaced: false,
            cleaning: CleanedHearing(scope: scope2, prepared: prepared, isUsed: false, lips: .init(door: 1.0)),
            halfCleaned: nil,
            writing: writing,
            since: nil
        )
        let cleanedOutcome = await DictationController.hearAgain(cleanedTake)
        XCTAssertEqual(cleanedOutcome.written?.text, "Please close the front door.")
    }
}

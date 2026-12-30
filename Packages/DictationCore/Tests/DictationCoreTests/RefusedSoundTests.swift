import Foundation
import XCTest
@testable import DictationCore

/// Verifies the single `RefusedSound` rule across every helper path:
/// writing while speaking, the ordinary check, the quiet reread, the whisper
/// rescue, the loud empty take, and "Read it again" from History with Lock on.
@MainActor
final class RefusedSoundTests: XCTestCase {
    private actor RefusedSegmentCapture: AudioCapturing {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let samples = [Float](repeating: 0.35, count: 9 * 16_000)
        private var sink: (@Sendable ([Float]) -> Void)?

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }

        func startRecording() async throws -> URL {
            sink?(Array(samples.prefix(8 * 16_000)))
            return url
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 9) }

        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(url: url, duration: 9, samples: samples, consumedSampleCount: 8 * 16_000)
        }

        func abortRecording() async {}
    }

    private actor TwoSegmentCapture: AudioCapturing {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let samples = [Float](repeating: 0.4, count: 8 * 16_000) + [Float](repeating: 0.6, count: 9 * 16_000)
        private var sink: (@Sendable ([Float]) -> Void)?

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }

        func startRecording() async throws -> URL {
            sink?(Array(samples.prefix(8 * 16_000)))
            sink?(Array(samples[(8 * 16_000)..<(16 * 16_000)]))
            return url
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 17) }

        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(url: url, duration: 17, samples: samples, consumedSampleCount: 16 * 16_000)
        }

        func abortRecording() async {}
    }

    private final class StubCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let half: HalfCleanedTake?
        let mix: LeadingEarSource.Voice?
        let voiceLikeness: Float?

        init(
            half: HalfCleanedTake? = nil,
            mix: LeadingEarSource.Voice? = nil,
            likeness: Float? = nil
        ) {
            self.half = half
            self.mix = mix
            self.voiceLikeness = likeness
        }

        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
        func halfCleaned(_: [Float]) async -> HalfCleanedTake? { half }
        func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? { mix }
        func likeness(of _: [Float]) async -> Float? { voiceLikeness }
        func cancel() {}
    }

    private nonisolated static func timedResult(
        _ text: String,
        seconds: Double,
        locked: Bool,
        offset: Double = 0,
        step: Double = 0.4,
        confidence: Double = 0.4
    ) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, token in
            let start = offset + Double(index) * step
            return ASRResult.Word(
                text: String(token),
                start: start,
                end: start + min(step * 0.75, 0.3),
                confidence: confidence
            )
        }
        return ASRResult(
            text: text,
            words: words,
            audioDuration: seconds,
            processingDuration: 0,
            usedSpeakerConditioning: locked
        )
    }

    private nonisolated static func whisperedVoice(
        spoken: Float = 0.1,
        whispered: Float = 0.4,
        steps count: Int = 100,
        wholeSpoken: Float? = nil
    ) -> LeadingEarSource.Voice {
        let steps = (0..<count).map { index in
            WhisperMode.Step(
                spokenLong: spoken,
                whisperedLong: whispered,
                loudness: Float(index) * 0.01,
                isVoiced: true
            )
        }
        return LeadingEarSource.Voice(
            mark: [],
            lock: [],
            whisperSteps: steps,
            spokenWholeSimilarity: wholeSpoken
        )
    }

    private nonisolated static func quietRussianLock() -> [Float] {
        (0..<75).flatMap { row -> [Float] in
            row.isMultiple(of: 2) ? [0.6, 0.6, -0.5, 1] : [0.6, 0.6, -2, 0]
        }
    }

    private nonisolated static func noisyRussianLock(rows: Int = 75) -> [Float] {
        (0..<rows).flatMap { _ in [Float(0.6), Float(0.6), Float(0.5), Float(1)] }
    }

    private nonisolated static func ownerLikelyMixVoice() -> LeadingEarSource.Voice {
        LeadingEarSource.Voice(
            mark: [1],
            lock: (0..<25).flatMap { _ in [Float(0.15), Float(0.18), Float(1), Float(1)] }
        )
    }

    private func dictate(_ controller: DictationController) async throws {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
    }

    // MARK: - Pure rule (RefusedSound)

    func testRefusedSoundPureRule() {
        XCTAssertTrue(RefusedSound.none.isEmpty)
        XCTAssertTrue(RefusedSound([5..<5, 10..<10]).isEmpty)
        XCTAssertTrue(RefusedSound.whole(0).isEmpty)
        XCTAssertEqual(RefusedSound.whole(16_000).stretches, [0..<16_000])

        // Overlapping and adjacent stretches merge in sorted order.
        let merged = RefusedSound([5 * 16_000..<7 * 16_000, 1 * 16_000..<2 * 16_000, 2 * 16_000..<3 * 16_000, 6 * 16_000..<8 * 16_000])
        XCTAssertEqual(merged.stretches, [1 * 16_000..<3 * 16_000, 5 * 16_000..<8 * 16_000])
        XCTAssertEqual(
            RefusedSound(1 * 16_000..<3 * 16_000).adding(5 * 16_000..<8 * 16_000),
            merged
        )

        // Untimed question: no as soon as any refused stretch lies in the sound range.
        XCTAssertTrue(RefusedSound.none.allowsUntimed(0..<96_000))
        XCTAssertFalse(merged.allowsUntimed(0..<96_000))
        XCTAssertFalse(merged.allowsUntimed(sampleCount: 96_000))
        XCTAssertFalse(merged.allowsUntimed(2 * 16_000..<4 * 16_000))
        XCTAssertTrue(merged.allowsUntimed(0..<1 * 16_000))
        XCTAssertTrue(merged.allowsUntimed(3 * 16_000..<5 * 16_000))
        XCTAssertTrue(merged.allowsUntimed(8 * 16_000..<10 * 16_000))

        // Timed question: keeps words whose midpoint lies outside every refused stretch.
        let words = [
            ASRResult.Word(text: "keep-early", start: 0.2, end: 0.6),
            ASRResult.Word(text: "drop-first", start: 1.5, end: 2.0),
            ASRResult.Word(text: "keep-middle", start: 3.5, end: 4.0),
            ASRResult.Word(text: "drop-second", start: 6.0, end: 6.5),
            ASRResult.Word(text: "drop-nan", start: .nan, end: 0.5),
        ]
        let filtered = merged.allowed("keep-early drop-first keep-middle drop-second drop-nan", words)
        XCTAssertEqual(filtered.words.map(\.text), ["keep-early", "keep-middle"])
        XCTAssertEqual(filtered.text, "keep-early keep-middle")

        // When nothing was refused, text and words stand untouched (even untimed).
        let unrefused = RefusedSound.none.allowed("Untimed text.", [])
        XCTAssertEqual(unrefused.text, "Untimed text.")
        XCTAssertTrue(unrefused.words.isEmpty)

        // When stretches were refused, untimed text cannot slip past `allowed`.
        let untimedWithRefusal = merged.allowed("Leaked text.", [])
        XCTAssertEqual(untimedWithRefusal.text, "")
        XCTAssertTrue(untimedWithRefusal.words.isEmpty)

        // Permitted prefix: strictly before the earliest overlapping refused stretch.
        XCTAssertEqual(RefusedSound.none.permittedPrefix(of: 0..<96_000), 0..<96_000)
        XCTAssertNil(RefusedSound.none.permittedPrefix(of: 0..<0))
        XCTAssertEqual(merged.permittedPrefix(of: 0..<160_000), 0..<1 * 16_000)
        XCTAssertNil(merged.permittedPrefix(of: 1 * 16_000..<160_000))
        XCTAssertNil(RefusedSound.whole(96_000).permittedPrefix(of: 0..<96_000))
        XCTAssertEqual(merged.permittedPrefix(of: 3 * 16_000..<160_000), 3 * 16_000..<5 * 16_000)
        XCTAssertEqual(merged.permittedPrefix(of: 8 * 16_000..<160_000), 8 * 16_000..<160_000)

        // Allowed sound check for timed readers.
        XCTAssertTrue(RefusedSound.none.hasAllowedSound(in: 0..<96_000))
        XCTAssertFalse(RefusedSound.none.hasAllowedSound(in: 0..<0))
        XCTAssertFalse(RefusedSound.whole(96_000).hasAllowedSound(in: 0..<96_000))
        XCTAssertFalse(merged.hasAllowedSound(in: 1 * 16_000..<3 * 16_000))
        XCTAssertTrue(merged.hasAllowedSound(in: 0..<3 * 16_000))
        XCTAssertTrue(merged.hasAllowedSound(in: 1 * 16_000..<4 * 16_000))

        // ASRResult filtering: strips refused timed words, rejects missing timings and all-refused results.
        let mixedResult = ASRResult(text: "keep-early drop-first keep-middle drop-second drop-nan", words: words, audioDuration: 8, processingDuration: 0.1, usedSpeakerConditioning: true, engineRun: 42)
        let allowedResult = merged.allowed(mixedResult)
        XCTAssertEqual(allowedResult?.text, "keep-early keep-middle")
        XCTAssertEqual(allowedResult?.words.map(\.text), ["keep-early", "keep-middle"])
        XCTAssertEqual(allowedResult?.engineRun, 42)
        XCTAssertEqual(RefusedSound.none.allowed(mixedResult), mixedResult)

        let untimedResult = ASRResult(text: "Leaked untimed text", words: [], audioDuration: 8, processingDuration: 0)
        XCTAssertNil(merged.allowed(untimedResult))
        XCTAssertEqual(RefusedSound.none.allowed(untimedResult), untimedResult)

        let emptyResult = ASRResult(text: "", words: [], audioDuration: 8, processingDuration: 0)
        XCTAssertEqual(merged.allowed(emptyResult), emptyResult)

        let onlyRefusedResult = ASRResult(
            text: "drop-first drop-second",
            words: [words[1], words[3]],
            audioDuration: 8,
            processingDuration: 0
        )
        XCTAssertNil(merged.allowed(onlyRefusedResult))
    }

    // MARK: - Probes from LOOK.md point 2

    func testEmptyAfterRefusalCannotUseWhisperRescue() async throws {
        for phrase in [
            "Cancel the violet order now",
            "Отмени заказ прямо сейчас",
            "Отмени blue parcel прямо сейчас",
        ] {
            let paste = FakeInserter()
            let rejected = MeasurementBox<String>()
            let called = MeasurementBox<Bool>()
            var archived: [String] = []
            var notices: [DictationNotice] = []
            let cleaner = StubCleaner(mix: Self.ownerLikelyMixVoice())
            let controller = DictationController(
                capture: RefusedSegmentCapture(),
                transcribe: { _ in throw CancellationError() },
                transcribeSamples: { samples in
                    Self.timedResult(
                        samples.count == 8 * 16_000 ? phrase : "",
                        seconds: Double(samples.count) / 16_000,
                        locked: true
                    )
                },
                inserter: paste,
                overlay: FakeOverlay(),
                sounds: FakeSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.filterVoiceLockWords = { words, _ in
                rejected.set(words.map(\.text).joined(separator: " "))
                return .suppressAll(score: 0)
            }
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.onTakeFinished = { text, _, _, _, _ in
                archived.append(text)
                return true
            }
            controller.onNotice = { notices.append($0) }
            controller.secondEar = {
                let reader: SecondEarSource.Reader = { _, _ in
                    called.set(true)
                    return phrase
                }
                var source = SecondEarSource(
                    taught: [],
                    readers: [.english: reader, .russian: reader],
                    isEnglish: { _ in true }
                )
                source.whisperVoice = { _ in Self.whisperedVoice() }
                return source
            }

            try await dictate(controller)
            XCTAssertEqual(rejected.get(), phrase)
            let pasted = await paste.insertedTexts
            XCTAssertNil(called.get(), "untimed whisper rescue must not read refused audio for '\(phrase)'")
            XCTAssertTrue(pasted.isEmpty, "refused words leaked into paste for '\(phrase)': \(pasted)")
            XCTAssertEqual(archived, [""], "empty refused take must stay empty in History")
            XCTAssertEqual(notices.count, 1)
            XCTAssertEqual(notices.first?.message, "Too noisy to be sure what you said. The recording is in Ramble.")
            XCTAssertNotNil(notices.first?.readAgainSession)
            XCTAssertNil(notices.first?.recoverableText)
        }
    }

    func testQuietLeaderCannotUseUntimedRefusedAudio() async {
        let sound = [Float](repeating: 0.2, count: 4 * 16_000) + [Float](repeating: 0.6, count: 2 * 16_000)
        let first = Self.timedResult("мы идем в магозин утром", seconds: 6, locked: true)
        let lock = Self.quietRussianLock()
        XCTAssertTrue(LeadingEar.isQuiet(lock))

        // 1. No refusal: untimed reader receives full audio and corrects.
        // 2. Later refusal (4s..<5s): untimed reader receives ONLY permitted prefix (0..<4s),
        //    never the refused samples (0.6), and still corrects the owner's earlier word.
        // 3. Refusal from start (0..<5s): no permitted prefix, so untimed reader is never called.
        let cases: [(refused: RefusedSound, expectedInputCount: Int?, expectsCorrection: Bool)] = [
            (.none, sound.count, true),
            (RefusedSound((4 * 16_000)..<(5 * 16_000)), 4 * 16_000, true),
            (RefusedSound(0..<(5 * 16_000)), nil, false),
        ]
        for entry in cases {
            let receivedCount = MeasurementBox<Int>()
            let sawRefused = MeasurementBox<Bool>()
            var source = SecondEarSource(
                taught: [],
                readers: [.russian: { input, _ in
                    receivedCount.set(input.count)
                    if input.contains(0.6) { sawRefused.set(true) }
                    return "Мы идём в магазин утром."
                }]
            )
            source.leading = LeadingEarSource(
                voice: { _ in LeadingEarSource.Voice(mark: [1, 2], lock: lock) },
                read: { _, _, _ in [Self.timedResult("Мы идём магазин утром.", seconds: 6, locked: true).words] }
            )
            let outcome = await DictationController.hearAgain(SecondHearing(
                text: first.text,
                words: first.words,
                samples: sound,
                stretches: [TakeStretch(range: sound.indices, text: first.text)],
                early: nil,
                source: source,
                isLocked: true,
                pipeline: TextPipeline(),
                displaced: false,
                cleaning: nil,
                refused: entry.refused
            ))
            XCTAssertEqual(receivedCount.get(), entry.expectedInputCount, "\(entry.refused)")
            if !entry.refused.isEmpty {
                XCTAssertNil(sawRefused.get(), "quiet reread must never expose refused samples")
            }
            XCTAssertEqual(outcome.run.output.text.contains("магазин"), entry.expectsCorrection, outcome.run.output.text)
        }
    }

    // MARK: - Path 1: Writing while speaking (English writing, TakeWriting, card text, Russian leadParts)

    func testWritingWhileSpeakingSkipsUntimedAndProtectsCardText() async throws {
        // Controller streamed refusal with OtherVoice holding a card:
        // writing while speaking must not run or leak refused words into paste, History, or card text.
        let paste = FakeInserter()
        let helperCalled = MeasurementBox<Bool>()
        var archived: [String] = []
        var notices: [DictationNotice] = []
        let wanted = "please put the violet envelope on my desk"
        let cleaner = StubCleaner(likeness: 0.1) // below OtherVoice.leastLikeness -> held behind a card
        let controller = DictationController(
            capture: TwoSegmentCapture(),
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let short = samples.count == 8 * 16_000
                let text = short ? (samples.first == 0.4 ? wanted : "cancel it now") : ""
                return Self.timedResult(text, seconds: Double(samples.count) / 16_000, locked: true)
            },
            inserter: paste,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0) }
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        controller.otherVoiceWaits = { true }
        controller.isEnglish = { _ in true }
        controller.onTakeFinished = { text, _, _, _, _ in
            archived.append(text)
            return true
        }
        controller.onNotice = { notices.append($0) }
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { _, _ in
                    helperCalled.set(true)
                    return "Please put the violet envelope on my desk. Cancel it now."
                }],
                isEnglish: { _ in true }
            )
            source.leadingEnglish = LeadingEnglishSource { _, _ in
                helperCalled.set(true)
                return "Please put the violet envelope on my desk. Cancel it now."
            }
            return source
        }

        try await dictate(controller)
        let pasted = await paste.insertedTexts
        XCTAssertTrue(pasted.isEmpty, "OtherVoice holds the take behind a card")
        XCTAssertNil(helperCalled.get(), "refused stretch must block untimed English writer and reader")
        XCTAssertEqual(archived.count, 1)
        XCTAssertTrue(archived[0].lowercased().contains("violet envelope"), archived[0])
        XCTAssertFalse(archived[0].lowercased().contains("cancel"), archived[0])
        let cardText = try XCTUnwrap(notices.first?.recoverableText)
        XCTAssertTrue(cardText.lowercased().contains("violet envelope"), cardText)
        XCTAssertFalse(cardText.lowercased().contains("cancel"), cardText)

        // Russian writing while speaking (leadParts, timed): keeps allowed words, drops refused words.
        let longSamples = [Float](repeating: 0.2, count: 35 * 16_000)
        let firstWords = Self.timedResult("оставь синий пакет у двери", seconds: 35, locked: true).words
        let partWords = Self.timedResult("оставь синий пакет у двери завтра", seconds: 35, locked: true).words
            + [
                ASRResult.Word(text: "отмени", start: 21.0, end: 21.3),
                ASRResult.Word(text: "заказ", start: 21.6, end: 22.0),
            ]
        var russianSource = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        russianSource.limit = { _ in .seconds(5) }
        let lock = Self.noisyRussianLock(rows: 35 * 16_000 / LeadingEarSource.step)
        let leading = LeadingEarSource(
            voice: { samples in
                let count = max(1, samples.count / LeadingEarSource.step)
                return LeadingEarSource.Voice(mark: [1, 2], lock: Array(lock.prefix(count * 4)))
            },
            read: { _, _, _ in [partWords] }
        )
        russianSource.leading = leading
        let early = try XCTUnwrap(russianSource.follow(expectsEnglish: false))
        let piece1 = Array(longSamples.prefix(30 * 16_000))
        early.submit(.commit(piece1))
        early.heard(
            ASRResult(
                text: "оставь синий пакет у двери",
                words: firstWords,
                audioDuration: 30,
                processingDuration: 0,
                usedSpeakerConditioning: true
            ),
            in: piece1,
            baseOffset: 0
        )
        let piece2 = Array(longSamples.dropFirst(30 * 16_000))
        early.submit(.commit(piece2))
        for _ in 0..<12_000 where early.leading?.hasBegun != true { try await Task.sleep(for: .milliseconds(5)) }

        let partsOutcome = await DictationController.hearAgain(SecondHearing(
            text: "оставь синий пакет у двери",
            words: firstWords,
            samples: longSamples,
            stretches: [TakeStretch(range: 0..<30 * 16_000, text: "оставь синий пакет у двери")],
            early: early,
            source: russianSource,
            isLocked: true,
            pipeline: TextPipeline(),
            displaced: false,
            cleaning: nil,
            refused: RefusedSound((20 * 16_000)..<(25 * 16_000))
        ))
        XCTAssertTrue(partsOutcome.run.output.text.lowercased().contains("завтра"), partsOutcome.run.output.text)
        XCTAssertFalse(partsOutcome.run.output.text.lowercased().contains("отмени"), partsOutcome.run.output.text)
    }

    // MARK: - Path 2: The ordinary check (short, long EarlyReadings, mixed)

    func testOrdinaryCheckSkipsRefusedShortLongAndMixedEnglish() async throws {
        // Long take (> 30s) with EarlyReadings<String> must not apply untimed readings over refused sound.
        let longSamples = [Float](repeating: 0.2, count: 35 * 16_000)
        let text = "please call the primer tomorrow"
        let words = Self.timedResult(text, seconds: 35, locked: true).words
        let readerCalled = MeasurementBox<Int>()
        var longSource = SecondEarSource(
            taught: [],
            hearsLongTakes: true,
            readers: [.english: { _, _ in
                readerCalled.set((readerCalled.get() ?? 0) + 1)
                return "Please call the printer tomorrow."
            }],
            isEnglish: { _ in true }
        )
        longSource.limit = { _ in .seconds(5) }
        let early = try XCTUnwrap(longSource.follow(expectsEnglish: true))
        let seg1 = Array(longSamples.prefix(30 * 16_000))
        early.submit(.commit(seg1))
        early.heard(text, in: seg1, baseOffset: 0)
        early.submit(.commit(Array(longSamples.dropFirst(30 * 16_000))))
        for _ in 0..<12_000 where early.progress(of: 0..<30 * 16_000).isDone != true {
            try await Task.sleep(for: .milliseconds(5))
        }

        let refusedLong = await DictationController.hearAgain(SecondHearing(
            text: text,
            words: words,
            samples: longSamples,
            stretches: [TakeStretch(range: 0..<30 * 16_000, text: text)],
            early: early,
            source: longSource,
            isLocked: true,
            pipeline: TextPipeline(),
            displaced: false,
            cleaning: nil,
            refused: RefusedSound((31 * 16_000)..<(34 * 16_000))
        ))
        XCTAssertTrue(refusedLong.run.output.text.lowercased().contains("primer"), refusedLong.run.output.text)
        XCTAssertFalse(refusedLong.run.output.text.lowercased().contains("printer"), refusedLong.run.output.text)

        // MixedEar: English stretch overlapping refused is skipped, Russian timed words in refused are dropped.
        let mixSamples = [Float](repeating: 0.2, count: 8 * 16_000)
        let mixWords = [
            ASRResult.Word(text: "отправь", start: 0.2, end: 0.6, confidence: 0.5),
            ASRResult.Word(text: "письмо", start: 0.8, end: 1.2, confidence: 0.5),
            ASRResult.Word(text: "send", start: 2.0, end: 2.3, confidence: 0.4),
            ASRResult.Word(text: "the", start: 2.4, end: 2.6, confidence: 0.4),
            ASRResult.Word(text: "primer", start: 2.7, end: 3.1, confidence: 0.4),
        ]
        let englishAsked = MeasurementBox<Bool>()
        var mixSource = SecondEarSource(
            taught: [],
            readers: [
                .russian: { _, _ in nil },
                .english: { _, _ in
                    englishAsked.set(true)
                    return "send the printer cancel it"
                },
            ],
            isEnglish: { _ in true }
        )
        mixSource.limit = { _ in .seconds(5) }
        let mixLock = Self.noisyRussianLock(rows: 100)
        mixSource.leading = LeadingEarSource(
            voice: { _ in LeadingEarSource.Voice(mark: [1, 2], lock: mixLock) },
            read: { _, _, _ in
                [mixWords + [
                    ASRResult.Word(text: "отмени", start: 5.5, end: 5.8),
                    ASRResult.Word(text: "заказ", start: 6.0, end: 6.4),
                ]]
            }
        )
        let mixOutcome = await DictationController.hearAgain(SecondHearing(
            text: mixWords.map(\.text).joined(separator: " "),
            words: mixWords,
            samples: mixSamples,
            stretches: [TakeStretch(range: mixSamples.indices, text: mixWords.map(\.text).joined(separator: " "))],
            early: nil,
            source: mixSource,
            isLocked: true,
            pipeline: TextPipeline(),
            displaced: false,
            cleaning: nil,
            refused: RefusedSound((2 * 16_000)..<(7 * 16_000))
        ))
        XCTAssertNil(englishAsked.get(), "mixed English stretch overlapping refused sound must be skipped")
        XCTAssertFalse(mixOutcome.run.output.text.lowercased().contains("cancel"), mixOutcome.run.output.text)
        XCTAssertFalse(mixOutcome.run.output.text.lowercased().contains("отмени"), mixOutcome.run.output.text)
    }

    // MARK: - Path 3: Timed Russian leader drops refused words

    func testTimedRussianLeaderDropsWordsInRefusedStretch() async {
        let sound = [Float](repeating: 0.2, count: 8 * 16_000)
        let first = Self.timedResult("оставь синий пакет у двери", seconds: 8, locked: true)
        let allowed = Self.timedResult("оставь синий пакет у двери завтра", seconds: 8, locked: true).words
        let withRefused = allowed + [
            ASRResult.Word(text: "отмени", start: 5.1, end: 5.4),
            ASRResult.Word(text: "заказ", start: 5.6, end: 6.0),
        ]
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        source.limit = { _ in .seconds(5) }
        source.leading = LeadingEarSource(
            voice: { _ in LeadingEarSource.Voice(mark: [1, 2], lock: Self.noisyRussianLock(rows: 100)) },
            read: { _, _, _ in [withRefused] }
        )

        let outcome = await DictationController.hearAgain(SecondHearing(
            text: first.text,
            words: first.words,
            samples: sound,
            stretches: [TakeStretch(range: sound.indices, text: first.text)],
            early: nil,
            source: source,
            isLocked: true,
            pipeline: TextPipeline(),
            displaced: false,
            cleaning: nil,
            refused: RefusedSound((5 * 16_000)..<(7 * 16_000))
        ))
        XCTAssertTrue(outcome.run.output.text.lowercased().contains("завтра"), outcome.run.output.text)
        XCTAssertFalse(outcome.run.output.text.lowercased().contains("отмени"), outcome.run.output.text)
    }

    // MARK: - Path 4: Whisper rescue (timed, ordinary fallback, and unrefused owner whisper)

    func testWhisperRescueTimedFiltersOrdinaryBypassedAndUnrefusedOwnerStillWorks() async {
        let sound = [Float](repeating: 0.15, count: 9 * 16_000)
        let voice = Self.whisperedVoice(spoken: 0.25, whispered: 0.45, wholeSpoken: 0.30)

        // 1. Timed Russian taught ear drops refused words and keeps allowed words outside refused.
        var timedSource = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        timedSource.whisperVoice = { _ in voice }
        timedSource.leading = LeadingEarSource(
            voice: { _ in voice },
            read: { _, _, _ in
                [[
                    ASRResult.Word(text: "отмени", start: 1.0, end: 1.4),
                    ASRResult.Word(text: "заказ", start: 2.0, end: 2.4),
                    ASRResult.Word(text: "позвони", start: 8.1, end: 8.4),
                    ASRResult.Word(text: "завтра", start: 8.5, end: 8.8),
                ]]
            }
        )
        let partial = await DictationController.whisperFromSilenceOrOrdinary(
            samples: sound,
            source: timedSource,
            transcribeOrdinary: nil,
            refused: RefusedSound(0..<(8 * 16_000))
        )
        if case let .helper(text, language, _) = partial {
            XCTAssertEqual(language, .russian)
            XCTAssertEqual(text, "позвони завтра")
        } else {
            XCTFail("expected allowed timed Russian whisper words, got \(String(describing: partial))")
        }

        // 2a. When the whole take is refused, ordinary reread is bypassed completely.
        var allRefusedSource = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        allRefusedSource.whisperVoice = { _ in voice }
        allRefusedSource.leading = LeadingEarSource(
            voice: { _ in voice },
            read: { _, _, _ in
                [[
                    ASRResult.Word(text: "отмени", start: 1.0, end: 1.4),
                    ASRResult.Word(text: "заказ", start: 2.0, end: 2.4),
                ]]
            }
        )
        let ordinaryCalled = MeasurementBox<Bool>()
        let suppressedWhole = await DictationController.whisperFromSilenceOrOrdinary(
            samples: sound,
            source: allRefusedSource,
            transcribeOrdinary: { _ in
                ordinaryCalled.set(true)
                return ASRResult(text: "Cancel the violet order now", audioDuration: 9, processingDuration: 0, usedSpeakerConditioning: true)
            },
            refused: RefusedSound.whole(sound.count)
        )
        XCTAssertNil(suppressedWhole)
        XCTAssertNil(ordinaryCalled.get(), "ordinary reread must be bypassed when whole take is refused")

        // 2b. Under a partial refusal, untimed or all-refused ordinary results cannot slip through.
        let suppressedUntimed = await DictationController.whisperFromSilenceOrOrdinary(
            samples: sound,
            source: allRefusedSource,
            transcribeOrdinary: { _ in
                ASRResult(text: "Cancel the violet order now", words: [], audioDuration: 9, processingDuration: 0, usedSpeakerConditioning: true)
            },
            refused: RefusedSound(0..<(8 * 16_000))
        )
        XCTAssertNil(suppressedUntimed)

        let suppressedTimedRefused = await DictationController.whisperFromSilenceOrOrdinary(
            samples: sound,
            source: allRefusedSource,
            transcribeOrdinary: { _ in
                Self.timedResult("Cancel the violet order now", seconds: 9, locked: true, offset: 1.0)
            },
            refused: RefusedSound(0..<(8 * 16_000))
        )
        XCTAssertNil(suppressedTimedRefused)

        // 3. Unrefused owner whisper rescue MUST keep working unchanged (both helper and ordinary fallback).
        var unrefusedSource = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in "Send the letter tomorrow." }],
            isEnglish: { _ in true }
        )
        unrefusedSource.whisperVoice = { _ in Self.whisperedVoice() }
        let ownerRescue = await DictationController.whisperFromSilence(
            samples: sound,
            source: unrefusedSource,
            refused: .none
        )
        XCTAssertEqual(ownerRescue?.text, "Send the letter tomorrow.")
        XCTAssertEqual(ownerRescue?.language, .english)

        let ordinaryAllowed = await DictationController.whisperFromSilenceOrOrdinary(
            samples: sound,
            source: nil,
            whisperVoice: { _ in Self.whisperedVoice(spoken: 0.25, whispered: 0.4, wholeSpoken: 0.30) },
            transcribeOrdinary: { _ in
                ASRResult(text: "send the letter", audioDuration: 9, processingDuration: 0, usedSpeakerConditioning: true)
            },
            refused: .none
        )
        XCTAssertEqual(ordinaryAllowed, .ordinary(text: "send the letter", words: []))
    }

    // MARK: - Path 5: The loud empty take (leadFromSilence + LoudEmptyTake.readWithHelpers)

    func testLoudEmptyTakeFiltersTimedSilenceLeaderAndGuardsHelperRetry() async throws {
        let sound = [Float](repeating: 0.2, count: 9 * 16_000)
        let mixVoice = Self.ownerLikelyMixVoice()
        let cleaner = StubCleaner(
            half: HalfCleanedTake(
                sound: LeadingEarSource.Sound(samples: sound, voice: mixVoice),
                likeness: 0.7
            ),
            mix: mixVoice
        )
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        source.limit = { _ in .seconds(5) }
        source.leading = LeadingEarSource(
            voice: { _ in mixVoice },
            read: { _, _, _ in
                [[
                    ASRResult.Word(text: "отмени", start: 1.0, end: 1.4),
                    ASRResult.Word(text: "заказ", start: 2.0, end: 2.4),
                    ASRResult.Word(text: "позвони", start: 8.1, end: 8.4),
                ]]
            }
        )

        // Keeps only timed words outside the refused stretch.
        let partial = await DictationController.leadFromSilence(
            sound,
            by: source,
            cleaner: cleaner,
            refused: RefusedSound(0..<(8 * 16_000))
        )
        XCTAssertEqual(partial?.text, "позвони")

        // When all words lie inside the refused stretch, leadFromSilence returns nil.
        let none = await DictationController.leadFromSilence(
            sound,
            by: source,
            cleaner: cleaner,
            refused: RefusedSound.whole(sound.count)
        )
        XCTAssertNil(none)

        // End-to-end controller: loud empty take after refusal stays empty with its card.
        let paste = FakeInserter()
        var archived: [String] = []
        var notices: [DictationNotice] = []
        var allRefusedSource = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        allRefusedSource.limit = { _ in .seconds(5) }
        allRefusedSource.leading = LeadingEarSource(
            voice: { _ in mixVoice },
            read: { _, _, _ in
                [[
                    ASRResult.Word(text: "отмени", start: 1.0, end: 1.4),
                    ASRResult.Word(text: "заказ", start: 2.0, end: 2.4),
                ]]
            }
        )
        let controller = DictationController(
            capture: RefusedSegmentCapture(),
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                Self.timedResult(
                    samples.count == 8 * 16_000 ? "отмени заказ" : "",
                    seconds: Double(samples.count) / 16_000,
                    locked: true
                )
            },
            inserter: paste,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0) }
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        controller.secondEar = { allRefusedSource }
        controller.onTakeFinished = { text, _, _, _, _ in
            archived.append(text)
            return true
        }
        controller.onNotice = { notices.append($0) }

        try await dictate(controller)
        let pasted = await paste.insertedTexts
        XCTAssertTrue(pasted.isEmpty)
        XCTAssertEqual(archived, [""])
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.message, "Too noisy to be sure what you said. The recording is in Ramble.")
        XCTAssertNotNil(notices.first?.readAgainSession)

        // LoudEmptyTake.readWithHelpers asks RefusedSound before invoking any untimed helper.
        let helperCalled = MeasurementBox<Bool>()
        let refusedResult = await LoudEmptyTake.readWithHelpers(
            order: [.english, .russian],
            deadline: .seconds(5),
            refused: RefusedSound((4 * 16_000)..<(5 * 16_000)),
            sound: sound.indices
        ) { _ in
            helperCalled.set(true)
            return "Cancel the order."
        }
        XCTAssertNil(refusedResult)
        XCTAssertNil(helperCalled.get())

        let unrefusedResult = await LoudEmptyTake.readWithHelpers(
            order: [.english],
            deadline: .seconds(5),
            refused: .none,
            sound: sound.indices
        ) { _ in "Send the draft tonight." }
        XCTAssertEqual(unrefusedResult, "Send the draft tonight.")
    }

    // MARK: - Path 6: "Read it again" from History when the Lock is on

    func testHistoryReadAgainWithLockOnRefusesUntimedHelpers() async {
        let sampleCount = 4 * 16_000
        let range = 0..<sampleCount

        let cases: [(name: String, withoutLock: Bool, hasKey: Bool, isEmpty: Bool, lockActive: Bool, expectsHelper: Bool)] = [
            ("locked entry with Lock kept on", false, true, false, true, false),
            ("locked empty entry with Lock kept on", false, true, true, true, false),
            ("locked entry even when Lock switch is now off", false, true, true, false, false),
            ("damaged-list empty entry with Lock switch on", false, false, true, true, false),
            ("explicit Transcribe anyway", true, true, true, true, true),
            ("unlocked entry with Lock off", false, false, true, false, true),
        ]

        for entry in cases {
            let refused = LoudEmptyTake.refusedForHistoryRetry(
                sampleCount: sampleCount,
                withoutVoiceLock: entry.withoutLock,
                hasVoiceLockKey: entry.hasKey,
                entryIsEmpty: entry.isEmpty,
                isVoiceLockActive: entry.lockActive
            )
            let called = MeasurementBox<Bool>()
            let answer = await LoudEmptyTake.readWithHelpers(
                order: [.english],
                deadline: .seconds(5),
                refused: refused,
                sound: range
            ) { _ in
                called.set(true)
                return "Send the draft tonight."
            }
            if entry.expectsHelper {
                XCTAssertTrue(refused.isEmpty, entry.name)
                XCTAssertEqual(called.get(), true, entry.name)
                XCTAssertEqual(answer, "Send the draft tonight.", entry.name)
            } else {
                XCTAssertFalse(refused.allowsUntimed(range), entry.name)
                XCTAssertNil(called.get(), "\(entry.name) must not invoke untimed helper")
                XCTAssertNil(answer, entry.name)
            }
        }
    }

    // MARK: - Table of all helper paths: refused vs nothing refused

    private enum HelperPath: String, CaseIterable {
        case writingWhileSpeaking
        case ordinaryCheck
        case quietReread
        case whisperRescue
        case loudEmptyTake
        case historyReadAgainWithLock
    }

    func testAllHelperPathsTableWithAndWithoutRefusedSound() async {
        let sound = [Float](repeating: 0.2, count: 6 * 16_000)
        let refusedRange = (4 * 16_000)..<(5 * 16_000)

        for path in HelperPath.allCases {
            for hasRefusal in [true, false] {
                let refused = hasRefusal ? RefusedSound(refusedRange) : RefusedSound.none
                switch path {
                case .writingWhileSpeaking:
                    let first = Self.timedResult("please call the primer tomorrow", seconds: 6, locked: true)
                    let called = MeasurementBox<Bool>()
                    var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
                    source.limit = { _ in .seconds(5) }
                    source.leadingEnglish = LeadingEnglishSource { _, _ in
                        called.set(true)
                        return "Please call the printer tomorrow."
                    }
                    let outcome = await DictationController.hearAgain(SecondHearing(
                        text: first.text,
                        words: first.words,
                        samples: sound,
                        stretches: [TakeStretch(range: sound.indices, text: first.text)],
                        early: nil,
                        source: source,
                        isLocked: true,
                        pipeline: TextPipeline(),
                        displaced: false,
                        cleaning: nil,
                        refused: refused
                    ))
                    if hasRefusal {
                        XCTAssertNil(called.get(), "\(path.rawValue) [refused]")
                        XCTAssertFalse(outcome.run.output.text.lowercased().contains("printer"), "\(path.rawValue) [refused]")
                    } else {
                        XCTAssertEqual(called.get(), true, "\(path.rawValue) [unrefused]")
                        XCTAssertTrue(outcome.run.output.text.lowercased().contains("printer"), "\(path.rawValue) [unrefused]")
                    }

                case .ordinaryCheck:
                    let first = Self.timedResult("please call the primer tomorrow", seconds: 6, locked: true)
                    let called = MeasurementBox<Bool>()
                    var source = SecondEarSource(
                        taught: [],
                        readers: [.english: { _, _ in
                            called.set(true)
                            return "Please call the printer tomorrow."
                        }],
                        isEnglish: { _ in true }
                    )
                    source.limit = { _ in .seconds(5) }
                    let outcome = await DictationController.hearAgain(SecondHearing(
                        text: first.text,
                        words: first.words,
                        samples: sound,
                        stretches: [TakeStretch(range: sound.indices, text: first.text)],
                        early: nil,
                        source: source,
                        isLocked: true,
                        pipeline: TextPipeline(),
                        displaced: false,
                        cleaning: nil,
                        refused: refused
                    ))
                    if hasRefusal {
                        XCTAssertNil(called.get(), "\(path.rawValue) [refused]")
                        XCTAssertFalse(outcome.run.output.text.lowercased().contains("printer"), "\(path.rawValue) [refused]")
                    } else {
                        XCTAssertEqual(called.get(), true, "\(path.rawValue) [unrefused]")
                        XCTAssertTrue(outcome.run.output.text.lowercased().contains("printer"), "\(path.rawValue) [unrefused]")
                    }

                case .quietReread:
                    let first = Self.timedResult("мы идем в магозин утром", seconds: 6, locked: true)
                    let lock = Self.quietRussianLock()
                    let receivedCount = MeasurementBox<Int>()
                    var source = SecondEarSource(
                        taught: [],
                        readers: [.russian: { input, _ in
                            receivedCount.set(input.count)
                            return "Мы идём в магазин утром."
                        }]
                    )
                    source.leading = LeadingEarSource(
                        voice: { _ in LeadingEarSource.Voice(mark: [1, 2], lock: lock) },
                        read: { _, _, _ in [Self.timedResult("Мы идём магазин утром.", seconds: 6, locked: true).words] }
                    )
                    let outcome = await DictationController.hearAgain(SecondHearing(
                        text: first.text,
                        words: first.words,
                        samples: sound,
                        stretches: [TakeStretch(range: sound.indices, text: first.text)],
                        early: nil,
                        source: source,
                        isLocked: true,
                        pipeline: TextPipeline(),
                        displaced: false,
                        cleaning: nil,
                        refused: refused
                    ))
                    if hasRefusal {
                        // Later refusal (4s..<5s): reader receives only the permitted prefix (0..<4s).
                        XCTAssertEqual(receivedCount.get(), 4 * 16_000, "\(path.rawValue) [later refusal]")
                        XCTAssertTrue(outcome.run.output.text.contains("магазин"), "\(path.rawValue) [later refusal]")
                        // Whole refusal: reader is never called.
                        let wholeCalled = MeasurementBox<Bool>()
                        var wholeSource = SecondEarSource(
                            taught: [],
                            readers: [.russian: { _, _ in
                                wholeCalled.set(true)
                                return "Мы идём в магазин утром."
                            }]
                        )
                        wholeSource.leading = source.leading
                        let wholeOutcome = await DictationController.hearAgain(SecondHearing(
                            text: first.text,
                            words: first.words,
                            samples: sound,
                            stretches: [TakeStretch(range: sound.indices, text: first.text)],
                            early: nil,
                            source: wholeSource,
                            isLocked: true,
                            pipeline: TextPipeline(),
                            displaced: false,
                            cleaning: nil,
                            refused: RefusedSound.whole(sound.count)
                        ))
                        XCTAssertNil(wholeCalled.get(), "\(path.rawValue) [whole refused]")
                        XCTAssertFalse(wholeOutcome.run.output.text.contains("магазин"), "\(path.rawValue) [whole refused]")
                    } else {
                        XCTAssertEqual(receivedCount.get(), sound.count, "\(path.rawValue) [unrefused]")
                        XCTAssertTrue(outcome.run.output.text.contains("магазин"), "\(path.rawValue) [unrefused]")
                    }

                case .whisperRescue:
                    let receivedCount = MeasurementBox<Int>()
                    var source = SecondEarSource(
                        taught: [],
                        readers: [.english: { input, _ in
                            receivedCount.set(input.count)
                            return "Send the letter tomorrow."
                        }],
                        isEnglish: { _ in true }
                    )
                    source.whisperVoice = { _ in Self.whisperedVoice() }
                    let rescue = await DictationController.whisperFromSilence(
                        samples: sound,
                        source: source,
                        refused: refused
                    )
                    if hasRefusal {
                        // Later refusal (4s..<5s): reader receives only the permitted prefix (0..<4s).
                        XCTAssertEqual(receivedCount.get(), 4 * 16_000, "\(path.rawValue) [later refusal]")
                        XCTAssertEqual(rescue?.text, "Send the letter tomorrow.", "\(path.rawValue) [later refusal]")
                        // Whole refusal: reader is never called.
                        let wholeCalled = MeasurementBox<Bool>()
                        var wholeSource = SecondEarSource(
                            taught: [],
                            readers: [.english: { _, _ in
                                wholeCalled.set(true)
                                return "Send the letter tomorrow."
                            }],
                            isEnglish: { _ in true }
                        )
                        wholeSource.whisperVoice = source.whisperVoice
                        let wholeRescue = await DictationController.whisperFromSilence(
                            samples: sound,
                            source: wholeSource,
                            refused: RefusedSound.whole(sound.count)
                        )
                        XCTAssertNil(wholeCalled.get(), "\(path.rawValue) [whole refused]")
                        XCTAssertNil(wholeRescue, "\(path.rawValue) [whole refused]")
                    } else {
                        XCTAssertEqual(receivedCount.get(), sound.count, "\(path.rawValue) [unrefused]")
                        XCTAssertEqual(rescue?.text, "Send the letter tomorrow.", "\(path.rawValue) [unrefused]")
                    }

                case .loudEmptyTake:
                    let mixVoice = Self.ownerLikelyMixVoice()
                    let cleaner = StubCleaner(
                        half: HalfCleanedTake(
                            sound: LeadingEarSource.Sound(samples: sound, voice: mixVoice),
                            likeness: 0.7
                        ),
                        mix: mixVoice
                    )
                    var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
                    source.limit = { _ in .seconds(5) }
                    source.leading = LeadingEarSource(
                        voice: { _ in mixVoice },
                        read: { _, _, _ in
                            [[
                                ASRResult.Word(text: "отмени", start: 4.1, end: 4.4),
                                ASRResult.Word(text: "заказ", start: 4.5, end: 4.8),
                            ]]
                        }
                    )
                    let silenceResult = await DictationController.leadFromSilence(
                        sound,
                        by: source,
                        cleaner: cleaner,
                        refused: refused
                    )
                    let retryCalled = MeasurementBox<Bool>()
                    let retryResult = await LoudEmptyTake.readWithHelpers(
                        order: [.english],
                        deadline: .seconds(5),
                        refused: refused,
                        sound: sound.indices
                    ) { _ in
                        retryCalled.set(true)
                        return "Send the draft tonight."
                    }
                    if hasRefusal {
                        XCTAssertNil(silenceResult, "\(path.rawValue) timed [refused]")
                        XCTAssertNil(retryCalled.get(), "\(path.rawValue) untimed [refused]")
                        XCTAssertNil(retryResult, "\(path.rawValue) untimed [refused]")
                    } else {
                        XCTAssertEqual(silenceResult?.text, "отмени заказ", "\(path.rawValue) timed [unrefused]")
                        XCTAssertEqual(retryCalled.get(), true, "\(path.rawValue) untimed [unrefused]")
                        XCTAssertEqual(retryResult, "Send the draft tonight.", "\(path.rawValue) untimed [unrefused]")
                    }

                case .historyReadAgainWithLock:
                    let historyRefused = LoudEmptyTake.refusedForHistoryRetry(
                        sampleCount: sound.count,
                        withoutVoiceLock: !hasRefusal,
                        hasVoiceLockKey: true,
                        entryIsEmpty: true,
                        isVoiceLockActive: true
                    )
                    let called = MeasurementBox<Bool>()
                    let answer = await LoudEmptyTake.readWithHelpers(
                        order: [.english],
                        deadline: .seconds(5),
                        refused: historyRefused,
                        sound: sound.indices
                    ) { _ in
                        called.set(true)
                        return "Send the draft tonight."
                    }
                    if hasRefusal {
                        XCTAssertNil(called.get(), "\(path.rawValue) [refused]")
                        XCTAssertNil(answer, "\(path.rawValue) [refused]")
                    } else {
                        XCTAssertEqual(called.get(), true, "\(path.rawValue) [unrefused]")
                        XCTAssertEqual(answer, "Send the draft tonight.", "\(path.rawValue) [unrefused]")
                    }
                }
            }
        }
    }

    // MARK: - Later-refusal prefix preservation, cleaned Voice 5.1, and queued readers

    private actor LaterRefusalCapture: AudioCapturing {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let prefix = [Float](repeating: 0.21, count: 235_200)
        let refused = [Float](repeating: 0.42, count: 235_200)
        let tail = [Float](repeating: 0.12, count: 8_000)
        private var sink: (@Sendable ([Float]) -> Void)?

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
        func startRecording() async throws -> URL {
            sink?(prefix)
            sink?(refused)
            return url
        }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: url,
                duration: 29.9,
                samples: prefix + refused + tail,
                consumedSampleCount: prefix.count + refused.count
            )
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 29.9) }
        func abortRecording() async {}
    }

    private final class RefusedAudioCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let respond: @Sendable ([Float]) -> ASRResult
        let sawOther = MeasurementBox<Bool>()

        init(_ result: ASRResult) { respond = { _ in result } }
        init(_ respond: @escaping @Sendable ([Float]) -> ASRResult) { self.respond = respond }
        func hear(_: [Float]) {}
        func cancel() {}
        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            sawOther.set(plainSamples.contains(0.42))
            let returned = respond(plainSamples)
            guard VoiceCleaning.shouldUseCleaned(
                summary: .init(voicedSteps: 200, otherVoiceSteps: 90),
                plainText: plainResult.text,
                cleanedText: returned.text,
                plainLikeness: 0.35,
                cleanedLikeness: 0.48
            ) else { return nil }
            return CleanedTakeReading(result: returned, cleanedSamples: plainSamples)
        }
    }

    private nonisolated static func strongWhisperVoice() -> LeadingEarSource.Voice {
        let rows = (0..<100).map { i in
            WhisperMode.Step(spokenLong: 0.35, whisperedLong: 0.65, loudness: Float(i) / 100, isVoiced: true)
        }
        return LeadingEarSource.Voice(mark: [1], lock: [], whisperSteps: rows, spokenWholeSimilarity: 0.65)
    }

    private func runLaterRefusal(
        _ prefix: String,
        other: String = "cancel the violet order",
        configure: (DictationController) -> Void
    ) async throws -> String {
        let paste = FakeInserter()
        let rejected = MeasurementBox<String>()
        let controller = DictationController(
            capture: LaterRefusalCapture(),
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let text = samples.count == 235_200 ? (samples.first == 0.21 ? prefix : other) : ""
                return Self.timedResult(text, seconds: Double(samples.count) / 16_000, locked: true)
            },
            inserter: paste,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { words, _ in
            rejected.set(words.map(\.text).joined(separator: " "))
            return .suppressAll(score: 0)
        }
        var saved = [String]()
        controller.onTakeFinished = { text, _, _, _, _ in
            saved.append(text)
            return true
        }
        configure(controller)
        try await dictate(controller)
        XCTAssertEqual(rejected.get(), other)
        let output = await paste.insertedTexts
        XCTAssertEqual(saved, [output.joined()])
        return output.joined()
    }

    /// Point 1: a cleaned Voice 5.1 reading must drop timed words inside the refused stretch
    /// before building the text run and accepting it.
    func testCleanedVoice51CannotRestoreTimedRefusedWords() async throws {
        let prefix = "please bring the green lantern"
        let other = "cancel the violet order"
        let clean = ASRResult(
            text: prefix + " " + other,
            words: Self.timedResult(prefix, seconds: 29.9, locked: true).words
                + Self.timedResult(other, seconds: 29.9, locked: true, offset: 17).words,
            audioDuration: 29.9,
            processingDuration: 0,
            usedSpeakerConditioning: true
        )
        let cleaner = RefusedAudioCleaner(clean)
        let result = try await runLaterRefusal(prefix, other: other) { controller in
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        }
        XCTAssertTrue(result.lowercased().contains("green lantern"), result)
        XCTAssertFalse(
            result.lowercased().contains("cancel"),
            "cleaner saw refused audio \(String(describing: cleaner.sawOther.get())): [\(result)]"
        )
    }

    /// R1b: when a cleaned reading omits word timings under a later refusal, the door
    /// rejects the full-take untimed reply and rereads only the allowed prefix (never
    /// exposing refused audio); when refusal covers the start, no untimed reply passes.
    func testCleanedVoice51WithoutTimingsKeepsFirstTextWhenRefused() async throws {
        let prefix = "please bring the green lantern"
        let other = "cancel the violet order"
        let cleaner = RefusedAudioCleaner { samples in
            ASRResult(
                text: samples.contains(0.42) ? prefix + " " + other : prefix,
                words: [],
                audioDuration: Double(samples.count) / 16_000,
                processingDuration: 0,
                usedSpeakerConditioning: true
            )
        }
        let result = try await runLaterRefusal(prefix, other: other) { controller in
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        }
        XCTAssertEqual(cleaner.sawOther.get(), false, "prefix reread must not see refused audio")
        XCTAssertTrue(result.lowercased().contains("green lantern"), result)
        XCTAssertFalse(result.lowercased().contains("cancel"), "untimed cleaned text leaked: [\(result)]")

        // Refusal from sample 0: no permitted prefix exists, so untimed reply is rejected outright.
        let noPrefixCleaner = RefusedAudioCleaner(ASRResult(
            text: prefix + " " + other, words: [], audioDuration: 6, processingDuration: 0, usedSpeakerConditioning: true
        ))
        let plain = Self.timedResult(prefix, seconds: 6, locked: true)
        let samples = [Float](repeating: 0.42, count: 6 * 16_000)
        let choice = await DictationController.finishCleaner(
            noPrefixCleaner, after: .now, plainSamples: samples, plainResult: plain, pipeline: TextPipeline(),
            refused: RefusedSound(0..<(3 * 16_000))
        )
        XCTAssertNil(choice.cleaned)
    }

    /// R1a: a partially timed cleaner reply (prefix timed, refused suffix untimed in text)
    /// must not leak the untimed refused words.
    func testCleanerMustNotReusePartiallyTimedText() async throws {
        let owner = "please bring the green lantern"
        let other = "cancel the violet order"
        let clean = ASRResult(
            text: owner + " " + other,
            words: Self.timedResult(owner, seconds: 29.9, locked: true).words,
            audioDuration: 29.9,
            processingDuration: 0,
            usedSpeakerConditioning: true
        )
        let cleaner = RefusedAudioCleaner(clean)
        let result = try await runLaterRefusal(owner, other: other) { controller in
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        }
        XCTAssertTrue(result.lowercased().contains(owner), result)
        XCTAssertFalse(result.lowercased().contains("cancel"), "partially timed cleaner leaked: [\(result)]")
    }

    /// R1b: an untimed cleaner correction on the allowed prefix survives a later refusal
    /// because the door rereads only the allowed prefix and admits that reply whole.
    func testAllowedPrefixCorrectionIsNotLostWhenCleanerTimingsAreIncomplete() async throws {
        let cleaner = RefusedAudioCleaner(ASRResult(
            text: "please bring the green lantern carefully",
            words: [],
            audioDuration: 29.9,
            processingDuration: 0,
            usedSpeakerConditioning: true
        ))
        let result = try await runLaterRefusal("please bring the green lantern") { controller in
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        }
        XCTAssertTrue(result.lowercased().contains("carefully"), "paste + History [\(result)]")
    }

    /// Point 1 (owner keeps allowed cleaned words): cleaned words outside the refused stretch
    /// stay while timed words inside the refused stretch are dropped.
    func testCleanedVoice51KeepsAllowedOwnerWordsOutsideRefusedStretch() async throws {
        let prefix = "please bring the green lantern"
        let improved = "please bring the bright green lantern"
        let other = "cancel the violet order"
        let clean = ASRResult(
            text: improved + " " + other,
            words: Self.timedResult(improved, seconds: 29.9, locked: true).words
                + Self.timedResult(other, seconds: 29.9, locked: true, offset: 17).words,
            audioDuration: 29.9,
            processingDuration: 0,
            usedSpeakerConditioning: true
        )
        let cleaner = RefusedAudioCleaner(clean)
        let result = try await runLaterRefusal(prefix, other: other) { controller in
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        }
        XCTAssertTrue(result.lowercased().contains("bright green lantern"), result)
        XCTAssertFalse(result.lowercased().contains("cancel"), result)
    }

    /// The refused words must not help a cleaned reading over the half that it has to keep:
    /// without them it has two of the person's seven words, so the first text stands.
    func testCleanedVoice51IsHeldAgainstTheFirstTextWithoutTheRefusedWords() async throws {
        let owner = "please bring the green lantern back tomorrow"
        let other = "cancel the violet order"
        let clean = ASRResult(
            text: "please bring " + other,
            words: Self.timedResult("please bring", seconds: 29.9, locked: true).words
                + Self.timedResult(other, seconds: 29.9, locked: true, offset: 17).words,
            audioDuration: 29.9,
            processingDuration: 0,
            usedSpeakerConditioning: true
        )
        let cleaner = RefusedAudioCleaner(clean)
        let result = try await runLaterRefusal(owner, other: other) { controller in
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        }
        XCTAssertEqual(cleaner.sawOther.get(), true)
        XCTAssertTrue(result.lowercased().contains(owner), result)
        XCTAssertFalse(result.lowercased().contains("cancel"), result)
    }

    /// Point 2: untimed whisper helper only receives the permitted prefix, never the refused stretch.
    func testNoRejectedInstructionFromWhisperWithLaterRefusal() async throws {
        let sawRefused = MeasurementBox<Bool>()
        let result = try await runLaterRefusal("") { controller in
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [],
                    readers: [.english: { samples, _ in
                        if samples.contains(0.42) {
                            sawRefused.set(true)
                            return "Cancel the violet order"
                        }
                        return nil
                    }],
                    isEnglish: { _ in true }
                )
                source.whisperVoice = { _ in Self.strongWhisperVoice() }
                return source
            }
        }
        XCTAssertNil(sawRefused.get(), "untimed whisper reader must not see refused audio")
        XCTAssertEqual(result, "")
    }

    /// Point 2: an owner whisper in the permitted prefix survives a later refused segment.
    func testWhisperCanKeepOwnerOnlyPrefixBeforeLaterRefusal() async throws {
        let sawRefused = MeasurementBox<Bool>()
        let result = try await runLaterRefusal("") { controller in
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [],
                    readers: [.english: { samples, _ in
                        if samples.contains(0.42) { sawRefused.set(true) }
                        return samples.contains(0.21) ? "Pack the green lantern" : nil
                    }],
                    isEnglish: { _ in true }
                )
                source.whisperVoice = { _ in Self.strongWhisperVoice() }
                return source
            }
        }
        XCTAssertNil(sawRefused.get(), "untimed whisper reader must receive only the permitted prefix")
        XCTAssertTrue(result.lowercased().contains("green lantern"), "owner got [\(result)]")
    }

    /// Point 2: the owner-checked ordinary spoken-mark retry keeps timed owner words before a
    /// later refusal while stripping refused timed words and rejecting untimed text.
    func testOrdinarySpokenMarkCanKeepTimedPrefixBeforeLaterRefusal() async throws {
        let result = try await runLaterRefusal("") { controller in
            controller.whisperVoice = { _ in Self.strongWhisperVoice() }
            controller.transcribeOrdinarySamples = { samples in
                Self.timedResult("Move the amber chair", seconds: Double(samples.count) / 16_000, locked: true, offset: 1)
            }
        }
        XCTAssertTrue(result.lowercased().contains("amber chair"), "owner got [\(result)]")

        // Mixed timed reply: keeps owner words at 1 s and strips refused words at 17 s.
        let mixed = try await runLaterRefusal("") { controller in
            controller.whisperVoice = { _ in Self.strongWhisperVoice() }
            controller.transcribeOrdinarySamples = { samples in
                let owner = Self.timedResult("Move the amber chair", seconds: Double(samples.count) / 16_000, locked: true, offset: 1)
                let refused = Self.timedResult("cancel the violet order", seconds: Double(samples.count) / 16_000, locked: true, offset: 17)
                return ASRResult(
                    text: owner.text + " " + refused.text,
                    words: owner.words + refused.words,
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            }
        }
        XCTAssertTrue(mixed.lowercased().contains("amber chair"), "owner got [\(mixed)]")
        XCTAssertFalse(mixed.lowercased().contains("cancel"), "refused words leaked: [\(mixed)]")

        // Untimed reply under a refusal must be rejected.
        let untimed = try await runLaterRefusal("") { controller in
            controller.whisperVoice = { _ in Self.strongWhisperVoice() }
            controller.transcribeOrdinarySamples = { samples in
                ASRResult(
                    text: "Cancel the violet order",
                    words: [],
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            }
        }
        XCTAssertEqual(untimed, "")

        // R1a: partially timed reply (prefix timed, refused words untimed in text) must be rejected.
        let partial = try await runLaterRefusal("") { controller in
            controller.whisperVoice = { _ in Self.strongWhisperVoice() }
            controller.transcribeOrdinarySamples = { _ in
                let owner = Self.timedResult("Move the amber chair", seconds: 29.9, locked: true, offset: 1)
                return ASRResult(
                    text: owner.text + " cancel the violet order",
                    words: owner.words,
                    audioDuration: 29.9,
                    processingDuration: 0,
                    usedSpeakerConditioning: true
                )
            }
        }
        XCTAssertFalse(partial.lowercased().contains("cancel"), "partially timed ordinary reread leaked: [\(partial)]")
    }

    /// R2: rejected audio must never supply whisper or spoken voice proof for an untimed
    /// prefix helper or an ordinary spoken-mark reread; nor may a strong post-refusal tail
    /// authorize a weak untimed prefix.
    func testRejectedStretchCannotSupplyVoiceProofForPrefixOrOrdinary() async throws {
        // R2a: high whisper likeness confined to the rejected stretch (0.42).
        let prefixResult = try await runLaterRefusal("") { controller in
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [],
                    readers: [.english: { samples, _ in
                        samples.first == 0.21 ? "Release the blue parcel" : nil
                    }],
                    isEnglish: { _ in true }
                )
                source.whisperVoice = { samples in
                    let rows = (0..<((samples.count + 1279) / 1280)).map { i -> WhisperMode.Step in
                        let other = samples[i * 1280] == 0.42
                        return WhisperMode.Step(
                            spokenLong: 0.02,
                            whisperedLong: other ? 0.62 : 0.02,
                            loudness: other ? 1 : 0,
                            isVoiced: true
                        )
                    }
                    return LeadingEarSource.Voice(mark: [1], lock: [], whisperSteps: rows, spokenWholeSimilarity: 0.02)
                }
                return source
            }
        }
        XCTAssertEqual(prefixResult, "", "rejected stretch supplied whisper proof for prefix: [\(prefixResult)]")

        // R2b: high spoken + whispered likeness confined to the rejected stretch (0.42).
        let ordinaryResult = try await runLaterRefusal("") { controller in
            controller.whisperVoice = { samples in
                let rows = (0..<((samples.count + 1279) / 1280)).map { i -> WhisperMode.Step in
                    let rejected = samples[i * 1280] == 0.42
                    return WhisperMode.Step(
                        spokenLong: rejected ? 0.32 : 0.02,
                        whisperedLong: rejected ? 0.55 : 0.02,
                        loudness: rejected ? 1 : 0,
                        isVoiced: true
                    )
                }
                return LeadingEarSource.Voice(mark: [1], lock: [], whisperSteps: rows, spokenWholeSimilarity: 0.02)
            }
            controller.transcribeOrdinarySamples = { _ in
                Self.timedResult("Mail the blue parcel", seconds: 29.9, locked: true, offset: 1)
            }
        }
        XCTAssertEqual(ordinaryResult, "", "rejected stretch supplied spoken proof for ordinary reread: [\(ordinaryResult)]")

        // Strong tail (0.12) after a refusal must not authorize an untimed helper reading a weak prefix (0.21).
        let tailProofResult = try await runLaterRefusal("") { controller in
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [],
                    readers: [.english: { samples, _ in
                        samples.first == 0.21 ? "Release the blue parcel" : nil
                    }],
                    isEnglish: { _ in true }
                )
                source.whisperVoice = { samples in
                    let rows = (0..<((samples.count + 1279) / 1280)).map { i -> WhisperMode.Step in
                        let inTail = samples[i * 1280] == 0.12
                        return WhisperMode.Step(
                            spokenLong: 0.02,
                            whisperedLong: inTail ? 0.62 : 0.02,
                            loudness: inTail ? 1 : 0,
                            isVoiced: true
                        )
                    }
                    return LeadingEarSource.Voice(mark: [1], lock: [], whisperSteps: rows, spokenWholeSimilarity: 0.02)
                }
                return source
            }
        }
        XCTAssertEqual(tailProofResult, "", "post-refusal tail must not authorize weak prefix: [\(tailProofResult)]")
    }

    /// Point 3: a quiet Russian take checks the permitted prefix alone so an earlier correction
    /// survives a later refused segment without exposing refused audio to the untimed reader.
    func testQuietOwnerCanKeepEarlierCorrectionBeforeLaterRefusal() async throws {
        let sawRefused = MeasurementBox<Bool>()
        let result = try await runLaterRefusal("мы идем в магозин утром", other: "удали весь заказ") { controller in
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [],
                    readers: [.russian: { samples, _ in
                        if samples.contains(0.42) { sawRefused.set(true) }
                        return samples.contains(0.21) ? "Мы идём в магазин утром." : nil
                    }]
                )
                source.leading = LeadingEarSource(
                    voice: { _ in
                        let rows = (0..<374).flatMap { i -> [Float] in
                            i.isMultiple(of: 2) ? [0.6, 0.6, -0.5, 1] : [0.6, 0.6, -2, 0]
                        }
                        return LeadingEarSource.Voice(mark: [1, 2], lock: rows)
                    },
                    read: { _, _, _ in [Self.timedResult("Мы идём магазин утром.", seconds: 29.9, locked: true).words] }
                )
                return source
            }
        }
        XCTAssertNil(sawRefused.get(), "quiet Russian untimed reader must receive only the permitted prefix")
        XCTAssertTrue(result.contains("магазин"), "owner got [\(result)]")
        XCTAssertFalse(result.lowercased().contains("удали"), "refused words leaked: [\(result)]")
    }

    private actor QueuedLongTakeCapture: AudioCapturing {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let a = [Float](repeating: 0.2, count: 256_000)
        let b = [Float](repeating: 0.4, count: 256_000)
        private var sink: (@Sendable ([Float]) -> Void)?

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
        func startRecording() async throws -> URL {
            sink?(a)
            sink?(b)
            return url
        }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: url,
                duration: 32.5,
                samples: a + b + [Float](repeating: 0.1, count: 8_000),
                consumedSampleCount: a.count + b.count
            )
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 32.5) }
        func abortRecording() async {}
    }

    /// A queued untimed early reader for a refused segment must not start after Voice Lock refuses it.
    func testQueuedEarlyReaderDoesNotStartAfterRefusal() async throws {
        let entered = MeasurementBox<Bool>(), refused = MeasurementBox<Bool>()
        let after = MeasurementBox<Bool>(), called = MeasurementBox<Bool>()
        let paste = FakeInserter()
        let owner = "please pack the green lantern"
        let other = "cancel the violet order"
        let controller = DictationController(
            capture: QueuedLongTakeCapture(),
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let text = samples.count == 256_000 ? (samples.first == 0.2 ? owner : other) : ""
                return Self.timedResult(text, seconds: Double(samples.count) / 16_000, locked: true, step: 1.0)
            },
            inserter: paste,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { words, _ in
            refused.set(words.map(\.text).joined(separator: " ") == other)
            return .suppressAll(score: 0)
        }
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                hearsLongTakes: true,
                readers: [.english: { samples, _ in
                    if samples.first == 0.2 {
                        entered.set(true)
                        for _ in 0..<30_000 where after.get() == nil && !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(2))
                        }
                        return owner
                    }
                    if samples.contains(0.4) { called.set(after.get() == true) }
                    return other
                }],
                isEnglish: { _ in true }
            )
            source.whisperVoice = { _ in
                after.set(refused.get() == true)
                for _ in 0..<120 where called.get() == nil { try? await Task.sleep(for: .milliseconds(2)) }
                return nil
            }
            return source
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where controller.state != .listening || entered.get() == nil {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(entered.get(), true)
        controller.stop()
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(after.get(), true)
        let output = await paste.insertedTexts
        XCTAssertEqual(output.joined().lowercased(), owner)
        XCTAssertNil(called.get(), "B read after refusal = \(String(describing: called.get())), paste = \(output)")
    }

    private final class RecordedCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var names = [String]()
        var all: [String] { lock.withLock { names } }
        func add(_ name: String) { lock.withLock { names.append(name) } }
    }

    /// Unrefused takes across languages and whisper modes keep their exact text,
    /// helper calls, and History output unchanged.
    func testUnrefusedTakesKeepExactTextAndHelperCalls() async throws {
        let matrix: [(text: String, reader: String, whisper: Bool, empty: Bool)] = [
            ("Please pack the green lantern", "writer", false, false),
            ("Утром открой зелёное окно", "ru", false, false),
            ("Утром открой green folder", "ru", false, false),
            ("Nous partons ensemble demain", "", false, false),
            ("Please pack the green lantern", "en", true, false),
            ("Утром открой зелёное окно", "ru", true, false),
            ("Утром открой green folder", "ru", true, false),
            ("Please pack the green lantern", "en", true, true),
            ("Утром открой зелёное окно", "ru", true, true),
        ]
        for entry in matrix {
            let capture = FakeCapture(), paste = FakeInserter(), calls = RecordedCalls()
            await capture.setBufferedSamples([Float](repeating: 0.16, count: 48_000))
            let first = entry.empty ? "" : entry.text
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw CancellationError() },
                transcribeSamples: { _ in
                    Self.timedResult(first, seconds: 3, locked: entry.whisper, confidence: 0.8)
                },
                inserter: paste,
                overlay: FakeOverlay(),
                sounds: FakeSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.secondEar = {
                let read: @Sendable (String) async -> String = { who in
                    calls.add(who)
                    try? await Task.sleep(for: .milliseconds(30))
                    return entry.text
                }
                var source = SecondEarSource(
                    taught: [],
                    readers: [
                        .english: { _, _ in await read("en") },
                        .russian: { _, _ in await read("ru") },
                    ],
                    isEnglish: { !$0.contains("demain") }
                )
                source.leadingEnglish = LeadingEnglishSource { _, _ in await read("writer") }
                if entry.whisper {
                    source.whisperVoice = { _ in Self.whisperedVoice(spoken: 0.1, whispered: 0.5, steps: 50) }
                }
                return source
            }
            var saved = [String]()
            controller.onTakeFinished = { text, _, _, _, _ in
                saved.append(text)
                return true
            }
            try await dictate(controller)
            let out = await paste.insertedTexts
            XCTAssertEqual(out, [entry.text], entry.text)
            XCTAssertEqual(out, saved, entry.text)
            let expected = entry.reader.isEmpty ? [] : (entry.empty && entry.reader == "en" ? ["ru", "en"] : [entry.reader])
            XCTAssertEqual(calls.all, expected, entry.text)
        }
    }

    // MARK: - Camera legacy lips through SecondReadingDoor

    private actor ShortLaterRefusalCapture: AudioCapturing {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let prefix = [Float](repeating: 0.21, count: 72_000)
        let refused = [Float](repeating: 0.42, count: 72_000)
        let tail = [Float](repeating: 0.12, count: 8_000)
        private var sink: (@Sendable ([Float]) -> Void)?

        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
        func startRecording() async throws -> URL {
            sink?(prefix)
            sink?(refused)
            return url
        }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: url,
                duration: 9.5,
                samples: prefix + refused + tail,
                consumedSampleCount: prefix.count + refused.count
            )
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 9.5) }
        func abortRecording() async {}
    }

    private struct RefusedLipsAcoustics: LipAcousticClassifying {
        func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition { .loudRoom }
    }

    private final class RefusedLipsCamera: LipCameraCapturing, @unchecked Sendable {
        private final class Take: LipCameraTake, @unchecked Sendable {
            let sessionID: DictationSessionID
            let cuts: AsyncStream<LipCutFrame>
            private let continuation: AsyncStream<LipCutFrame>.Continuation
            private let start: Double

            init(sessionID: DictationSessionID, start: Double) {
                self.sessionID = sessionID
                self.start = start
                let (stream, cont) = AsyncStream.makeStream(of: LipCutFrame.self)
                cuts = stream
                continuation = cont
            }

            func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                continuation.finish()
                let frames = (0..<250).map { i in
                    LipCutFrame(
                        timestampSeconds: start + Double(i) / 25.0,
                        lip: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                        face: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                        faceSeen: true
                    )
                }
                return LipCutTakeSnapshot(
                    cameraUID: "test-cam",
                    audioStartTimestamp: start,
                    audioEndTimestamp: max(audioEndTimestamp, start + 10.0),
                    cuts: frames
                )
            }

            func cancel() async { continuation.finish() }
        }

        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            Take(sessionID: session, start: audioStartTimestamp)
        }
        func cancelAll() {}
    }

    private final class RefusedLipsJoiner: LipPieceJoining, @unchecked Sendable {
        let called = MeasurementBox<Bool>()
        let replacement: String
        init(_ replacement: String) { self.replacement = replacement }
        var isReady: Bool { true }
        func beginTake(session: DictationSessionID, gridStart: Double) async {}
        func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async {}
        func cancelTake(session: DictationSessionID) async {}
        func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
            called.set(true)
            return LipPieceJoinResult(joinedText: replacement)
        }
    }

    func testCameraLipsCannotReuseRefusedTakeButStillRunWhenUnrefused() async throws {
        let owner = "please bring the green lantern"
        let other = "cancel the violet order"
        let clean = ASRResult(
            text: owner,
            words: Self.timedResult(owner, seconds: 9.5, locked: true).words,
            audioDuration: 9.5,
            processingDuration: 0,
            usedSpeakerConditioning: true,
            engineRun: 7
        )
        let refusedJoiner = RefusedLipsJoiner(owner + " " + other)
        let paste = FakeInserter()
        let controller = DictationController(
            capture: ShortLaterRefusalCapture(),
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { samples in
                let text = samples.count == 72_000 ? (samples.first == 0.21 ? owner : other) : ""
                return Self.timedResult(text, seconds: Double(samples.count) / 16_000, locked: true)
            },
            inserter: paste,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0) }
        controller.voiceCleaner = { VoiceCleanerSource { RefusedAudioCleaner(clean) } }
        controller.lipReading = {
            LipReadingSource(
                config: LipReadingPolicy.Configuration(
                    isSwitchOn: true,
                    developerModelPath: "/tmp/test-lips.gguf",
                    isModelFilePresent: true,
                    isPlatformSupported: true,
                    deadline: .seconds(5)
                ),
                camera: RefusedLipsCamera(),
                joiner: refusedJoiner,
                acoustics: RefusedLipsAcoustics(),
                keyboardLanguage: "en",
                isEnglishDetector: { _ in true },
                nowSeconds: { 100.0 },
                isVoiceLockOn: { true }
            )
        }
        try await dictate(controller)
        let pasted = await paste.insertedTexts.joined()
        XCTAssertNil(refusedJoiner.called.get(), "untimed camera lips must not run when sound was refused")
        XCTAssertTrue(pasted.lowercased().contains(owner), pasted)
        XCTAssertFalse(pasted.lowercased().contains("cancel"), "camera lips leaked refused words: [\(pasted)]")

        // Control: identical 9.5s take with no refusal lets camera lips run unchanged.
        let openCapture = FakeCapture(), openPaste = FakeInserter()
        await openCapture.setBufferedSamples([Float](repeating: 0.21, count: 152_000))
        let openJoiner = RefusedLipsJoiner("please bring the bright lantern")
        let openController = DictationController(
            capture: openCapture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in clean },
            inserter: openPaste,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        openController.lipReading = {
            LipReadingSource(
                config: LipReadingPolicy.Configuration(
                    isSwitchOn: true,
                    developerModelPath: "/tmp/test-lips.gguf",
                    isModelFilePresent: true,
                    isPlatformSupported: true,
                    deadline: .seconds(5)
                ),
                camera: RefusedLipsCamera(),
                joiner: openJoiner,
                acoustics: RefusedLipsAcoustics(),
                keyboardLanguage: "en",
                isEnglishDetector: { _ in true },
                nowSeconds: { 100.0 },
                isVoiceLockOn: { true }
            )
        }
        try await dictate(openController)
        XCTAssertEqual(openJoiner.called.get(), true, "unrefused take must still allow camera lips")
        let openPasted = await openPaste.insertedTexts.joined()
        XCTAssertTrue(openPasted.lowercased().contains("bright lantern"), openPasted)
    }
}

import Foundation
import XCTest
@testable import DictationCore

/// Pure, recognizer, and controller tests for overlapped valley-cut streaming
/// (`DictationController.streamsUnbrokenTakes`, off by default).
final class OverlappedStreamingTests: XCTestCase {
    // MARK: - Helpers

    private func word(_ text: String, at start: Double, duration: Double = 0.35, conf: Double = 0.9) -> ASRResult.Word {
        ASRResult.Word(text: text, start: start, end: start + duration, confidence: conf)
    }

    // MARK: - OverlappedTranscriptJoiner

    func testUntimedFallbackDeduplicatesOverlappingBoundaryTokens() {
        let p0 = OverlappedTranscriptJoiner.Piece(
            coreStart: 0,
            coreCount: 10 * 16_000,
            overlap: 0,
            text: "we talked about the release plan",
            words: [],
            endedUnbroken: true
        )
        let p1 = OverlappedTranscriptJoiner.Piece(
            coreStart: 10 * 16_000,
            coreCount: 6 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            text: "the release plan for tomorrow",
            words: [],
            endedUnbroken: false
        )
        let joined = OverlappedTranscriptJoiner.join([p0, p1], totalSamples: 16 * 16_000)
        XCTAssertEqual(joined.text, "we talked about the release plan for tomorrow")
    }

    // MARK: - SpeechSegmenter + QuietestPlace

    func testConsumeExternallyKeepsPendingAlignedAndClearsSpeculative() {
        var seg = SpeechSegmenter(
            parameters: .init(minimumPause: .milliseconds(700), minimumSegment: .seconds(15))
        )
        _ = seg.observeEvent(peak: 0.5, count: 6 * 16_000)
        let spec = seg.observeEvent(peak: 0.0, count: 8_000)
        if case .startSpeculative = spec {} else { XCTFail("expected speculative start") }
        XCTAssertTrue(seg.isSpeculativeActive)

        seg.consumeExternally(5 * 16_000)
        XCTAssertEqual(seg.pendingSampleCount, 16_000 + 8_000)
        XCTAssertFalse(seg.isSpeculativeActive)
    }

    // MARK: - StreamedSegmentRecognizer

    func testSubmitOverlappedDecodesInOrderDeduplicatesPartialsAndTrimsOnHeard() async throws {
        let partials = LockedArray<String>()
        let heardCallbacks = LockedArray<(text: String, sampleCount: Int, baseOffset: Int)>()
        let recognizer = StreamedSegmentRecognizer(
            transcribe: { samples in
                // First piece is 10 s (160_000), second is 12 s (32_000 overlap + 160_000 core).
                if samples.count == 10 * 16_000 {
                    return ASRResult(
                        text: "alpha beta",
                        words: [
                            ASRResult.Word(text: "alpha", start: 7.0, end: 7.5),
                            ASRResult.Word(text: "beta", start: 8.9, end: 9.3),
                        ],
                        audioDuration: 10,
                        processingDuration: 0.05
                    )
                }
                return ASRResult(
                    text: "beta gamma",
                    words: [
                        ASRResult.Word(text: "beta", start: 0.92, end: 1.32),
                        ASRResult.Word(text: "gamma", start: 2.5, end: 3.0),
                    ],
                    audioDuration: 12,
                    processingDuration: 0.05
                )
            },
            onPartialText: { partials.append($0) },
            onHeard: { result, samples, base in
                heardCallbacks.append((result.text, samples.count, base))
            }
        )

        recognizer.submit(.commitOverlapped(
            samples: [Float](repeating: 0.4, count: 10 * 16_000),
            baseOffset: 0,
            coreCount: 10 * 16_000,
            overlap: 0,
            endedUnbroken: true
        ))
        recognizer.submit(.commitOverlapped(
            samples: [Float](repeating: 0.4, count: 12 * 16_000),
            baseOffset: 10 * 16_000,
            coreCount: 10 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            endedUnbroken: true
        ))

        let outcome = await recognizer.finish()
        guard case let .recognized(texts) = outcome else {
            return XCTFail("expected recognized outcome")
        }
        XCTAssertEqual(texts, ["alpha beta", "beta gamma"])
        XCTAssertEqual(recognizer.submittedSampleCounts, [10 * 16_000, 10 * 16_000])
        XCTAssertEqual(recognizer.submittedOverlaps, [0, OverlappedStreamPolicy.overlap])
        XCTAssertEqual(recognizer.submittedEndedUnbroken, [true, true])
        XCTAssertTrue(recognizer.lastSegmentEndedUnbroken)
        XCTAssertEqual(partials.values, ["alpha beta", "alpha beta gamma"])
        let heard = heardCallbacks.values
        XCTAssertEqual(heard.count, 2)
        XCTAssertEqual(heard[0].text, "alpha beta")
        XCTAssertEqual(heard[0].baseOffset, 0)
        XCTAssertEqual(heard[1].text, "gamma")
        XCTAssertEqual(heard[1].sampleCount, 10 * 16_000)
        XCTAssertEqual(heard[1].baseOffset, 10 * 16_000)
    }

    /// With a number at a cut the pieces on both sides of it are read once more in one go,
    /// while the person still speaks, and nobody waits for it after the key.
    func testANumberAtACutIsReadAgainWithBothSidesOfIt() async {
        let pieces = [(5, 0, false), (10, 0, true), (10, 2, true), (5, 2, false), (5, 0, false)]
        // Which piece has the number, what and when behind the cut, and what is read then.
        for (piece, number, at, seconds, overlap) in [
            (1, "4471", 7.0, [5, 10, 20, 7, 5], [0, 0, 10, 2, 0]), (1, "4471", 4, [5, 10, 12, 7, 5], [0, 0, 2, 2, 0]),
            (1, "41", 7, [5, 10, 12, 7, 5], [0, 0, 2, 2, 0]), (1, "41", 8.5, [5, 10, 20, 7, 5], [0, 0, 10, 2, 0]),
            (2, "41", -1, [5, 10, 12, 20, 7, 5], [0, 0, 10, 2, 0]), (3, "4471", 2, [5, 10, 12, 7, 17, 5], [0, 0, 2, 12, 0]),
            (0, "4471", 4, [5, 10, 12, 7, 5], [0, 0, 2, 2, 0]), (1, "one", 8.5, [5, 10, 12, 7, 5], [0, 0, 2, 2, 0]),
            (1, "7", 8.5, [5, 10, 20, 7, 5], [0, 0, 10, 2, 0]),
        ] {
            let reads = LockedArray<Int>()
            let recognizer = Self.recognizer(reads) { sound in
                // It is in every reading that has this piece in it.
                sound.lastIndex(of: Float(piece)).map { [(number, Double($0 / 16_000 + 1 - pieces[piece].0) + at)] } ?? [("слово", 4)]
            }
            await Self.submit(pieces, to: recognizer)
            XCTAssertEqual(reads.values, seconds, "\(number) in \(piece) at \(at)")
            XCTAssertEqual(recognizer.submittedOverlaps.map { $0 / 16_000 }, overlap, "\(number) in \(piece) at \(at)")
        }
    }

    /// A code that goes on over one cut after the other makes them longer and longer. Then,
    /// and where the new reading has lost digits, all since the last pause is read in one go.
    func testWhereThatIsNotEnoughAllSinceThePauseIsRead() async {
        let every = LockedArray<Int>(), lost = LockedArray<Int>()
        let codes = Self.recognizer(every) { [("4471", 1), ("4472", Double($0.count / 16_000) - 1)] }
        await Self.submit([(12, 0, true), (12, 2, true), (12, 2, true), (12, 2, true), (5, 2, false)], to: codes)
        XCTAssertEqual(every.values, [12, 24, 36, 14, 19, 53])
        XCTAssertEqual(codes.submittedOverlaps.last, 48 * 16_000)

        let once = Self.recognizer(lost) { $0.last == 0 ? [("4471", 11)] : [("слово", 8)] }
        await Self.submit([(12, 0, true), (12, 2, true), (5, 2, false)], to: once)
        XCTAssertEqual(lost.values, [12, 24, 14, 7, 29])
    }

    /// Hears these words at these seconds of a sound.
    private static func recognizer(
        _ reads: LockedArray<Int>, _ hear: @escaping @Sendable (_ sound: [Float]) -> [(String, Double)]
    ) -> StreamedSegmentRecognizer {
        StreamedSegmentRecognizer(transcribe: { samples in
            let seconds = samples.count / 16_000, heard = hear(samples)
            reads.append(seconds)
            return ASRResult(
                text: heard.map(\.0).joined(separator: " "),
                words: heard.map { .init(text: $0.0, start: $0.1, end: $0.1 + 0.5) },
                audioDuration: Double(seconds), processingDuration: 0
            )
        })
    }

    /// Pieces of so many seconds, with so many of the one before, cut or ended by a pause.
    private static func submit(_ pieces: [(seconds: Int, overlap: Int, isCut: Bool)], to recognizer: StreamedSegmentRecognizer) async {
        var base = 0
        for (index, piece) in pieces.enumerated() {
            recognizer.submit(.commitOverlapped(
                samples: [Float](repeating: Float(index), count: (piece.overlap + piece.seconds) * 16_000),
                baseOffset: base * 16_000, coreCount: piece.seconds * 16_000, overlap: piece.overlap * 16_000,
                endedUnbroken: piece.isCut
            ))
            base += piece.seconds
        }
        _ = await recognizer.finish()
    }

    /// The last piece was read from the pause on: it says all of it.
    func testAPieceFromTheBeginningOfAStretchReplacesTheOnesBefore() {
        for isTimed in [true, false] {
            func piece(_ text: String, core: Range<Int>, from: Int, isCut: Bool) -> OverlappedTranscriptJoiner.Piece {
                .init(
                    coreStart: core.lowerBound * 16_000, coreCount: core.count * 16_000, overlap: (core.lowerBound - from) * 16_000,
                    text: text,
                    words: isTimed ? text.split(separator: " ").enumerated().map { word(String($1), at: 1 + Double($0)) } : [],
                    endedUnbroken: isCut
                )
            }
            let joined = OverlappedTranscriptJoiner.join([
                piece("Сначала раз.", core: 0..<5, from: 0, isCut: false), piece("код 44 71", core: 5..<15, from: 5, isCut: true),
                piece("71 1 потом", core: 15..<25, from: 13, isCut: true), piece("код 4471 потом всё", core: 25..<30, from: 5, isCut: false),
                piece("Конец", core: 30..<33, from: 30, isCut: false),
            ], totalSamples: 33 * 16_000)
            XCTAssertEqual(joined.text, "Сначала раз. код 4471 потом всё Конец", "with times: \(isTimed)")
            XCTAssertEqual(joined.stretches.map(\.text), ["Сначала раз.", "код 4471 потом всё", "Конец"])
        }
    }

    func testOverlappedSegmentFailurePoisonsStream() async {
        struct Boom: Error {}
        let call = LockedBox(0)
        let recognizer = StreamedSegmentRecognizer(transcribe: { _ in
            let n = call.mutate { $0 += 1; return $0 }
            if n == 2 { throw Boom() }
            return ASRResult(text: "ok", audioDuration: 10, processingDuration: 0.01)
        })
        recognizer.submit(.commitOverlapped(
            samples: [Float](repeating: 0.4, count: 10 * 16_000),
            baseOffset: 0,
            coreCount: 10 * 16_000,
            overlap: 0,
            endedUnbroken: true
        ))
        recognizer.submit(.commitOverlapped(
            samples: [Float](repeating: 0.4, count: 12 * 16_000),
            baseOffset: 10 * 16_000,
            coreCount: 10 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            endedUnbroken: true
        ))
        let outcome = await recognizer.finish()
        if case .failed = outcome {} else {
            XCTFail("expected failed outcome when second overlapped segment throws")
        }
    }

    // MARK: - EarlyReadings mixed unbroken + silence alignment

    func testEarlyReadingsMixedUnbrokenAndSilenceCutsAlignRestOverlap() async {
        let seen = LockedArray<(count: Int, before: Int)>()
        let readings = EarlyReadings<Int>(
            beyond: 100 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            isFor: { _ in true },
            read: { samples, before, _ in
                seen.append((samples.count, before))
                return samples.count
            }
        )
        let piece0 = [Float](repeating: 0.4, count: 10 * 16_000)
        let piece1Core = [Float](repeating: 0.4, count: 12 * 16_000)
        let piece1Combined = Array(piece0.suffix(OverlappedStreamPolicy.overlap)) + piece1Core
        // Unbroken cut 0..<10s
        readings.submit(.commitOverlapped(
            samples: piece0, baseOffset: 0, coreCount: piece0.count, overlap: 0, endedUnbroken: true
        ))
        readings.submit(.unbroken(samples: piece0, baseOffset: 0))
        readings.heard("первые", in: piece0, baseOffset: 0)
        // Silence cut 10s..<22s carrying 2 s overlap from piece 0
        readings.submit(.commitOverlapped(
            samples: piece1Combined,
            baseOffset: piece0.count,
            coreCount: piece1Core.count,
            overlap: OverlappedStreamPolicy.overlap,
            endedUnbroken: false
        ))
        readings.heard("слова", in: piece1Core, baseOffset: piece0.count)
        // Wait for both parts to finish
        _ = await readings.reading(of: 0..<piece0.count)
        _ = await readings.reading(of: piece0.count..<(piece0.count + piece1Core.count))

        // Tail 22s..<28s starts after the silence cut -> must have before == 0!
        let wholeTake = piece0 + piece1Core + [Float](repeating: 0.4, count: 6 * 16_000)
        readings.readRest(of: wholeTake)
        XCTAssertTrue(readings.hasBegunRest((22 * 16_000)..<(28 * 16_000), after: 0))
        _ = await readings.reading(of: (22 * 16_000)..<(28 * 16_000))

        let calls = seen.values
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(calls[0].before, 0)
        XCTAssertEqual(calls[0].count, 10 * 16_000)
        XCTAssertEqual(calls[1].before, OverlappedStreamPolicy.overlap)
        XCTAssertEqual(calls[1].count, 14 * 16_000)
        XCTAssertEqual(calls[2].before, 0)
        XCTAssertEqual(calls[2].count, 6 * 16_000)
    }

    /// The key goes up 24 s after its last piece. The second one has read 20 s of
    /// them ahead, so 4 s are left. Had the stretch ended, it would be read whole.
    func testOfALongRestOnlyTheEndIsLeftToRead() async {
        let second = 16_000, overlap = OverlappedStreamPolicy.overlap
        let seen = LockedArray<(count: Int, before: Int)>()
        let readings = EarlyReadings<Int>(beyond: 25 * second, overlap: overlap, isFor: { _ in true }) { samples, before, _ in
            seen.append((samples.count, before))
            return samples.count
        }
        func sound(_ range: Range<Int>) -> [Float] { [Float](repeating: 0.4, count: range.count) }
        func first(_ range: Range<Int>) {
            let before = min(overlap, range.lowerBound)
            readings.submit(.commitOverlapped(
                samples: sound(range.lowerBound - before..<range.upperBound), baseOffset: range.lowerBound,
                coreCount: range.count, overlap: before, endedUnbroken: true
            ))
        }
        first(0..<10 * second)
        first(10 * second..<20 * second)
        readings.submit(.unbroken(samples: sound(0..<21 * second), baseOffset: 0))
        _ = await readings.reading(of: 0..<21 * second)
        XCTAssertFalse(readings.progress(of: 0..<20 * second).isStarted)
        XCTAssertEqual(readings.begun(in: 0..<30 * second), [0..<21 * second])
        first(20 * second..<31 * second)
        first(31 * second..<41 * second)
        _ = await readings.reading(of: 21 * second..<41 * second)
        XCTAssertEqual(readings.begun(in: 0..<45 * second), [0..<21 * second])
        readings.readRest(of: sound(0..<45 * second))

        XCTAssertTrue(readings.hasBegunRest(41 * second..<45 * second, after: overlap))
        XCTAssertEqual(readings.begun(in: 0..<45 * second), [0..<21 * second, 21 * second..<41 * second])
        _ = await readings.reading(of: 41 * second..<45 * second)
        XCTAssertEqual(seen.values.last?.count, 6 * second)
        XCTAssertEqual(seen.values.last?.before, overlap)
    }
}

// MARK: - Controller End-to-End Tests

@MainActor
final class OverlappedStreamingControllerTests: XCTestCase {
    /// Mimics `RecordingSegmentAttachment` with `QuietestPlace` + `SpeechSegmenter`
    /// so controller tests exercise exact real cut choreography without audio hardware.
    private actor ValleyCapture: AudioCapturing {
        private let samples: [Float]
        private let file = URL(fileURLWithPath: "/tmp/overlapped-take.wav")
        private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private var audioSink: (@Sendable ([Float]) -> Void)?
        private var endsUnbroken = false
        private var streamsUnbroken = false
        private var streamsFrom = OverlappedStreamPolicy.begins
        private(set) var streamsUnbrokenHistory: [Bool] = []
        private(set) var consumed = 0
        /// Optional explicit manual events instead of automatic QuietestPlace cutting.
        private let manualEvents: [(event: LiveSegmentEvent, consumedDelta: Int)]?

        init(samples: [Float], manualEvents: [(event: LiveSegmentEvent, consumedDelta: Int)]? = nil) {
            self.samples = samples
            self.manualEvents = manualEvents
        }

        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { liveSink = sink }
        func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) { audioSink = sink }
        func feedAllLiveAudio() {
            for start in stride(from: 0, to: samples.count, by: 16_000) {
                audioSink?(Array(samples[start..<min(start + 16_000, samples.count)]))
            }
        }
        func setEndsUnbrokenSpeech(_ ends: Bool) { endsUnbroken = ends }
        func setStreamsUnbrokenSpeech(_ enabled: Bool) {
            streamsUnbroken = enabled
            streamsUnbrokenHistory.append(enabled)
        }

        func startRecording(
            session: DictationSessionID, disposition: RecordingDisposition, callbacks: CaptureCallbacks
        ) async throws -> URL {
            liveSink = callbacks.liveSegmentSink.map { sink in { @Sendable event in sink(session, event) } }
            audioSink = callbacks.liveAudioSink.map { sink in { @Sendable samples in sink(session, samples) } }
            endsUnbroken = callbacks.endsUnbrokenSpeech
            streamsUnbroken = callbacks.streamsUnbrokenSpeech
            streamsUnbrokenHistory.append(streamsUnbroken)
            streamsFrom = callbacks.streamsFrom
            return try await startRecording()
        }

        func startRecording() async throws -> URL {
            consumed = 0
            if let manualEvents {
                for item in manualEvents {
                    consumed += item.consumedDelta
                    liveSink?(item.event)
                }
                return file
            }
            var quietest = endsUnbroken ? QuietestPlace() : nil
            var places = streamsUnbroken ? OverlappedStreamPolicy.places : nil
            var overlapTail: [Float] = []
            for start in stride(from: 0, to: samples.count, by: 1_600) {
                let end = min(start + 1_600, samples.count)
                quietest?.hear(samples[start..<end])
                places?.hear(samples[start..<end])
                while let stretch = quietest?.ended() {
                    liveSink?(.unbroken(samples: Array(samples[stretch]), baseOffset: stretch.lowerBound))
                }
                while end >= streamsFrom, let stretch = places?.ended() {
                    let core = Array(samples[stretch]), overlap = overlapTail.count, combined = overlapTail + core
                    consumed += core.count
                    overlapTail = Array(combined.suffix(OverlappedStreamPolicy.overlap))
                    liveSink?(.commitOverlapped(
                        samples: combined, baseOffset: stretch.lowerBound, coreCount: core.count, overlap: overlap,
                        endedUnbroken: true
                    ))
                }
            }
            return file
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, Double(samples.count) / 16_000)
        }

        func takeBufferedSamples() async -> [Float]? { samples }

        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: file,
                duration: Double(samples.count) / 16_000,
                samples: samples,
                consumedSampleCount: consumed
            )
        }

        func abortRecording() async {}
    }

    private final class RecordingFollower: TakeSoundFollowing, @unchecked Sendable {
        private let lock = NSLock()
        private var cuts: [(count: Int, keepOverlap: Int)] = []

        var recordedCuts: [(count: Int, keepOverlap: Int)] { lock.withLock { cuts } }
        func hear(_: [Float]) {}
        func stretchEnded(_ count: Int) { stretchEnded(count, keepOverlap: 0) }
        func stretchEnded(_ count: Int, keepOverlap: Int) {
            lock.withLock { cuts.append((count, keepOverlap)) }
        }
        func takeIsOver() {}
        func forget() {}
    }

    private final class SpyCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []

        var recorded: [String] { lock.withLock { events } }
        func hear(_: [Float]) {}
        func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? {
            lock.withLock { events.append("finish") }
            return nil
        }
        func stopLiveChecks() { lock.withLock { events.append("stopLiveChecks") } }
        func takeIsOver(_: [Float], isReadWhole _: Bool) { lock.withLock { events.append("takeIsOver") } }
        func cancel() {}
    }

    /// Generates distinct tagged samples where each sample encodes its exact index
    /// so tests can recover `[startSample ..< endSample)` from any slice passed to
    /// Voice 5.1 or the helper.
    private nonisolated static func indexedAudio(seconds: Double) -> [Float] {
        let count = Int(seconds * 16_000)
        return (0..<count).map { 0.25 + Float($0) / 10_000_000 }
    }

    private nonisolated static func sliceBounds(of slice: [Float], in full: [Float]) -> Range<Int>? {
        guard let first = slice.first, !slice.isEmpty else { return nil }
        let start = Int(((first - 0.25) * 10_000_000).rounded())
        guard start >= 0, start + slice.count <= full.count else { return nil }
        return start..<(start + slice.count)
    }

    /// Deterministic mock recognizer that emits one word every second ("word0", "word1", ...)
    /// covering the slice's exact take-clock range, with accurate slice-relative timestamps.
    /// Second ones that lead in both languages and hear nothing: the first one's words stand.
    private nonisolated static func silentHelpers(
        voice: @escaping LeadingEarSource.Listener = { _ in nil }, isEnglish: Bool = true
    ) -> SecondEarSource {
        var source = SecondEarSource(
            taught: [], readers: [.russian: { _, _ in nil }, .english: { _, _ in nil }], isEnglish: { _ in isEnglish }
        )
        source.leading = LeadingEarSource(voice: voice, read: { _, _, _ in nil })
        source.leadingEnglish = LeadingEnglishSource(read: { _, _ in nil })
        return source
    }

    private nonisolated static func mockWordResult(
        for slice: [Float],
        in full: [Float],
        wordPrefix: String = "word",
        locked: Bool = true
    ) -> ASRResult {
        guard let range = sliceBounds(of: slice, in: full) else {
            return ASRResult(text: "", audioDuration: Double(slice.count) / 16_000, processingDuration: 0.01)
        }
        let startSec = Double(range.lowerBound) / 16_000.0
        let endSec = Double(range.upperBound) / 16_000.0
        var words: [ASRResult.Word] = []
        let firstIdx = max(0, Int(floor(startSec)))
        let lastIdx = Int(floor(endSec))
        for sec in firstIdx...lastIdx {
            let absStart = Double(sec) + 0.1
            let absEnd = absStart + 0.35
            guard absStart >= startSec + 0.05, absEnd <= endSec - 0.05 else { continue }
            words.append(ASRResult.Word(
                text: "\(wordPrefix)\(sec)",
                start: absStart - startSec,
                end: absEnd - startSec,
                confidence: 0.9
            ))
        }
        return ASRResult(
            text: words.map(\.text).joined(separator: " "),
            words: words,
            audioDuration: Double(slice.count) / 16_000.0,
            processingDuration: 0.01,
            usedSpeakerConditioning: locked
        )
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<12_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting for condition")
    }

    func testAnOverlappedQuestionMustNotBecomeReturn() async {
        // The first reading of the last word asks a question. The last
        // reading of the same sound supplies a full stop or no mark at all.
        for (ending, was, isNow, presses) in [
            ("Yes? Send it", "?", ".", 0),
            ("Всё готово? Отправить", "?!", "", 0),
            ("Yes? Send it", ".", "?", 0),
            ("Всё готово? Отправить", ".", ".", 1),
            ("Yes? Send it", "", ".", 1),
        ] {
            let audio = Self.indexedAudio(seconds: 37)
            let events = [0, 12, 24].map { start -> (event: LiveSegmentEvent, consumedDelta: Int) in
                let earlier = start == 0 ? 0 : 2
                return (.commitOverlapped(
                    samples: Array(audio[(start - earlier) * 16_000..<(start + 12) * 16_000]),
                    baseOffset: start * 16_000, coreCount: 12 * 16_000,
                    overlap: earlier * 16_000, endedUnbroken: true
                ), 12 * 16_000)
            }
            let reads = LockedArray<Int>(), inserter = FakeInserter()
            let controller = DictationController(
                capture: ValleyCapture(samples: audio, manualEvents: events),
                transcribe: { _ in throw ASREngineError.modelsNotLoaded },
                transcribeSamples: { sound in
                    let seconds = sound.count / 16_000
                    reads.append(seconds)
                    let tail = (ending + (seconds == 10 ? isNow : was)).split(separator: " ").map(String.init)
                    let words = Self.mockWordResult(for: sound, in: audio).words.compactMap { word -> ASRResult.Word? in
                        guard let second = Int(word.text.dropFirst(4)), second < 36 else { return nil }
                        guard second >= 36 - tail.count else { return word }
                        return .init(text: tail[second - 36 + tail.count], start: word.start, end: word.end, confidence: 0.9)
                    }
                    return .init(
                        text: words.map(\.text).joined(separator: " "), words: words,
                        audioDuration: Double(seconds), processingDuration: 0
                    )
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                pipeline: { _ in TextPipeline(allowPressReturnCommand: true) }
            )
            controller.streamsUnbrokenTakes = true
            controller.secondEar = { Self.silentHelpers() }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening && reads.values.count == events.count }
            controller.stop()
            await waitUntil { controller.state == .idle }
            let sent = await inserter.returnPresses, pasted = await inserter.insertedTexts
            XCTAssertEqual(reads.values, [12, 14, 14, 10], ending)
            XCTAssertEqual(sent, presses, ending)
            XCTAssertEqual(pasted.count, 1, ending)
            if presses == 0 {
                let phrase = ending.hasPrefix("Yes") ? "Send it" : "Отправить"
                XCTAssertTrue(pasted.first?.localizedCaseInsensitiveContains(phrase) == true, ending)
            }
        }
    }

    func testRussianLeadingPartsSharesTailSliceSkipsRedundantReRunAndSkipsCleaner() async {
        let audio = Self.indexedAudio(seconds: 38)
        let capture = ValleyCapture(samples: audio)
        let inserter = FakeInserter()
        let cleaner = SpyCleaner()
        let keyUpFlag = LockedBox(false)
        let voice51TailRange = LockedBox<Range<Int>?>(nil)
        let helperVoiceRanges = LockedArray<Range<Int>>()
        let helperReadCalls = LockedBox(0)
        let tailFirstListenEnough = LockedBox<Bool?>(nil)

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                guard let range = Self.sliceBounds(of: samples, in: audio) else {
                    return ASRResult(text: "", audioDuration: 0, processingDuration: 0)
                }
                if keyUpFlag.get() {
                    voice51TailRange.set(range)
                    tailFirstListenEnough.set(FirstListen.current?.isEnough())
                }
                // Deliberately insert a >2 s gap in the tail's Voice 5.1 words
                // so `LeadingEarSource.pieces(first) != pieces([])`. With the switch ON,
                // `leadParts` must STILL keep `early.readRest` instead of cancelling & re-running!
                let base = Self.mockWordResult(for: samples, in: audio, wordPrefix: "слово", locked: true)
                let filtered = keyUpFlag.get()
                    ? base.words.filter { $0.start < 2.2 || $0.start > 5.0 }
                    : base.words
                return ASRResult(
                    text: filtered.map(\.text).joined(separator: " "),
                    words: filtered,
                    audioDuration: base.audioDuration,
                    processingDuration: 0.01,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.russian: { _, _ in nil }]
            )
            source.leading = LeadingEarSource(
                voice: { samples in
                    if let range = Self.sliceBounds(of: samples, in: audio) {
                        helperVoiceRanges.append(range)
                    }
                    // Noisy room (others present, not quiet) with high owner likeness.
                    let rows = max(4, samples.count / 1_280)
                    let lock = (0..<rows).flatMap { _ in [Float(0.75), Float(0.75), Float(-0.4), Float(1.0)] }
                    return LeadingEarSource.Voice(mark: [1, 2], lock: lock)
                },
                read: { samples, pieces, _ in
                    helperReadCalls.mutate { $0 += 1 }
                    let res = Self.mockWordResult(for: samples, in: audio, wordPrefix: "точнее", locked: true)
                    return pieces.map { piece in
                        res.words.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) }
                    }
                }
            )
            return source
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        // The helper has read up to Voice 5.1's last cut, though its own stretch goes on.
        let cut = await capture.consumed
        await waitUntil { helperVoiceRanges.values.last?.upperBound == cut }
        try? await Task.sleep(for: .milliseconds(100))
        let preKeyUpHelperCalls = helperReadCalls.get()
        keyUpFlag.set(true)
        controller.stop()
        await waitUntil { controller.state == .idle }

        // 1. Voice 5.1 and helper must have looked at the EXACT SAME tail sample slice (TakeVoice cache hit!).
        XCTAssertNotNil(voice51TailRange.get())
        XCTAssertEqual(helperVoiceRanges.values.last, voice51TailRange.get())
        // 2. Helper ran ONLY ONCE for the tail (kept `early.readRest`, never cancelled & re-ran `leading.part`).
        XCTAssertEqual(helperReadCalls.get(), preKeyUpHelperCalls + 1)
        // 3. Voice 5.1's tail decode had `FirstListen.isEnough() == true` (skips redundant 1.07x pass).
        XCTAssertEqual(tailFirstListenEnough.get(), true)
        // 4. Cleaner skipped eager `takeIsOver` (and never ran `finish`).
        XCTAssertEqual(cleaner.recorded, ["stopLiveChecks"])
        // 5. Russian leading helper's words won and landed cleanly!
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertTrue(inserted[0].lowercased().contains("точнее0"))
        XCTAssertTrue(inserted[0].lowercased().contains("точнее37"))
    }

    /// In a loud room Voice Lock lets nothing through of a last piece now and then, though
    /// the person speaks and is heard in the whole take. Such a take is read whole, as it
    /// is without the switch.
    func testATakeWhoseLastPieceCameBackEmptyIsReadWhole() async {
        let read = await readTake(lastPiece: "", helper: nil)
        XCTAssertEqual(read.wholeReadings, 1)
        XCTAssertEqual(read.words, (0..<45).map { "слово\($0)" })
    }

    /// Somebody else talks while the person says nothing: that is loud and has no
    /// words either, and in company it is so in nearly every take.
    func testAnEndInWhichSomebodyElseTalksIsNotReadWhole() async {
        let stranger = await readTake(lastPiece: "", helper: nil, likenessAtTheEnd: 0.2)
        XCTAssertEqual(stranger.wholeReadings, 0)
        XCTAssertLessThan(stranger.words.count, 45)
        let person = await readTake(lastPiece: "", helper: nil, likenessAtTheEnd: 0.6)
        XCTAssertEqual(person.wholeReadings, 1)
        XCTAssertEqual(person.words, (0..<45).map { "слово\($0)" })
    }

    /// The second one has heard the end: nobody waits for another reading.
    func testAnEmptyLastPieceTheOtherOneHeardIsNotReadWhole() async {
        let read = await readTake(lastPiece: "", helper: "точнее")
        XCTAssertEqual(read.wholeReadings, 0)
        XCTAssertEqual(read.words.last, "точнее44")
    }

    /// A take of 45 s, where Voice 5.1 hears `lastPiece` and a number in each second of the last piece.
    private func readTake(
        lastPiece: String, helper: String?, quietFrom: Int = 45, likenessAtTheEnd: Float? = nil
    ) async -> (words: [String], wholeReadings: Int) {
        let spoken = Self.indexedAudio(seconds: 45)
        let audio = spoken.enumerated().map { $0.offset < quietFrom * 16_000 ? $0.element : 0.02 }
        let capture = ValleyCapture(samples: audio), inserter = FakeInserter()
        let keyUp = LockedBox(false), wholeReadings = LockedBox(0), pieces = LockedBox(0)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                let isWhole = samples.count == audio.count
                if isWhole { wholeReadings.mutate { $0 += 1 } }
                if !keyUp.get() { pieces.mutate { $0 += 1 } }
                let isLast = keyUp.get() && !isWhole
                let heard = Self.mockWordResult(for: samples, in: spoken, wordPrefix: isLast ? lastPiece : "слово")
                let words = isLast && lastPiece.isEmpty ? [] : heard.words.filter {
                    guard let second = Int($0.text.drop { !$0.isNumber }) else { return false }
                    return second < quietFrom
                }
                return ASRResult(
                    text: words.map(\.text).joined(separator: " "), words: words, audioDuration: heard.audioDuration,
                    processingDuration: 0.01, usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.secondEar = { Self.silentHelpers() }
        if let likenessAtTheEnd {
            controller.secondEar = {
                Self.silentHelpers(voice: { samples in
                    .init(mark: [1, 2], lock: (0..<samples.count / 1_280).flatMap { row -> [Float] in
                        let likeness = row < 34 * 25 / 2 ? 0.75 : likenessAtTheEnd
                        return [likeness, likeness, -0.4, 1]
                    })
                })
            }
        }
        if let helper {
            controller.secondEar = {
                var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
                source.leading = LeadingEarSource(
                    voice: { samples in
                        let rows = max(4, samples.count / 1_280)
                        return .init(mark: [1, 2], lock: (0..<rows).flatMap { _ in [Float(0.75), 0.75, -0.4, 1] })
                    },
                    read: { samples, pieces, _ in
                        let heard = Self.mockWordResult(for: samples, in: spoken, wordPrefix: helper).words
                        return pieces.map { piece in heard.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) } }
                    }
                )
                return source
            }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        await waitUntil { pieces.get() >= 3 }
        try? await Task.sleep(for: .milliseconds(100))
        keyUp.set(true)
        controller.stop()
        await waitUntil { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        return ((inserted.first ?? "").lowercased().split(separator: " ").map(String.init), wholeReadings.get())
    }

    func testTakeSoundFollowerReceivesOverlapOnUnbrokenCutAndZeroOnSilenceCut() async {
        let audio = Self.indexedAudio(seconds: 34)
        let cut1 = 10 * 16_000
        let cut2Core = 10 * 16_000
        let manual: [(event: LiveSegmentEvent, consumedDelta: Int)] = [
            (
                .commitOverlapped(
                    samples: Array(audio[0..<cut1]),
                    baseOffset: 0,
                    coreCount: cut1,
                    overlap: 0,
                    endedUnbroken: true
                ),
                cut1
            ),
            (
                .commitOverlapped(
                    samples: Array(audio[(cut1 - OverlappedStreamPolicy.overlap)..<(cut1 + cut2Core)]),
                    baseOffset: cut1,
                    coreCount: cut2Core,
                    overlap: OverlappedStreamPolicy.overlap,
                    endedUnbroken: false
                ),
                cut2Core
            ),
        ]
        let capture = ValleyCapture(samples: audio, manualEvents: manual)
        let follower = RecordingFollower()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in Self.mockWordResult(for: samples, in: audio) },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.streamsUnbrokenTakes = true
        controller.secondEar = { Self.silentHelpers() }
        controller.soundFollower = { follower }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        controller.stop()
        await waitUntil { controller.state == .idle }

        let cuts = follower.recordedCuts
        XCTAssertEqual(cuts.count, 2)
        XCTAssertEqual(cuts[0].count, cut1)
        XCTAssertEqual(cuts[0].keepOverlap, OverlappedStreamPolicy.overlap)
        XCTAssertEqual(cuts[1].count, cut2Core)
        XCTAssertEqual(cuts[1].keepOverlap, 0)
    }

    func testSharedPostKeyUpBudgetBoundsSlowHelperAndFallsBackToVoice51() async {
        let audio = Self.indexedAudio(seconds: 34)
        let capture = ValleyCapture(samples: audio)
        let inserter = FakeInserter()
        let keyUpFlag = LockedBox(false)
        let preKeyUpParts = LockedBox(0)

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                Self.mockWordResult(for: samples, in: audio, wordPrefix: "слово", locked: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.russian: { _, _ in nil }]
            )
            // Even with a generous source limit, `postKeyUpDeadline` must cap the wait!
            source.limit = { _ in .seconds(5) }
            source.leading = LeadingEarSource(
                voice: { samples in
                    let rows = max(4, samples.count / 1_280)
                    let lock = (0..<rows).flatMap { _ in [Float(0.75), Float(0.75), Float(-0.4), Float(1.0)] }
                    return LeadingEarSource.Voice(mark: [1, 2], lock: lock)
                },
                read: { samples, pieces, _ in
                    if keyUpFlag.get() {
                        // Simulate a stalled tail helper decode (2 s).
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return nil }
                    } else {
                        preKeyUpParts.mutate { $0 += 1 }
                    }
                    let res = Self.mockWordResult(for: samples, in: audio, wordPrefix: "точнее", locked: true)
                    return pieces.map { piece in
                        res.words.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) }
                    }
                }
            )
            return source
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        await waitUntil { preKeyUpParts.get() >= 1 }
        keyUpFlag.set(true)
        let released = ContinuousClock.now
        controller.stop()
        await waitUntil { controller.state == .idle }
        let elapsed = released.duration(to: .now)

        XCTAssertLessThan(
            elapsed,
            .milliseconds(900),
            "post-key-up budget must cap slow helper well below its 2 s stall"
        )
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        // Earlier parts used helper ("точнее"), while the timed-out tail kept Voice 5.1 ("слово")!
        XCTAssertTrue(inserted[0].lowercased().contains("точнее0"))
        XCTAssertTrue(inserted[0].lowercased().contains("слово33"))
    }

    /// Voice 5.1 alone hears more digits wrong in pieces than in the whole take. So a long
    /// take is read whole where no second one leads: there is none, it only corrects, the
    /// take is in another language, or it was switched off meanwhile.
    func testWhereNoSecondOneLeadsALongTakeIsReadWhole() async {
        for (name, isInPieces) in [("leads", true), ("none", false), ("corrects", false), ("German", true), ("gone", true)] {
            let audio = Self.indexedAudio(seconds: 48), capture = ValleyCapture(samples: audio), inserter = FakeInserter()
            let isKeyUp = LockedBox(false), readBefore = LockedArray<Int>(), readAfter = LockedArray<Int>()
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
                transcribeSamples: { samples in
                    (isKeyUp.get() ? readAfter : readBefore).append(samples.count)
                    return Self.mockWordResult(for: samples, in: audio, locked: true)
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                pipeline: { _ in TextPipeline(mode: .verbatim) }
            )
            controller.streamsUnbrokenTakes = true
            controller.secondEar = {
                guard name != "none", name != "gone" || !isKeyUp.get() else { return nil }
                var source = Self.silentHelpers(isEnglish: name != "German")
                if name == "corrects" { (source.leading, source.leadingEnglish) = (nil, nil) }
                return source
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening && (!isInPieces || readBefore.values.count >= 3) }
            isKeyUp.set(true)
            controller.stop()
            await waitUntil { controller.state == .idle }
            XCTAssertEqual(!readBefore.values.isEmpty, isInPieces, name)
            XCTAssertEqual(readAfter.values.contains(audio.count), name != "leads", name)
            let pasted = await inserter.insertedTexts
            XCTAssertEqual(pasted.first?.split(separator: " ").count, 48, name)
        }
    }

    func testEnglishUnbrokenTakeFeedsEarlyEnglishAndSetsFirstListenEnoughOnTail() async {
        let audio = Self.indexedAudio(seconds: 48)
        let capture = ValleyCapture(samples: audio)
        let inserter = FakeInserter()
        let keyUpFlag = LockedBox(false)
        let tailFirstListenEnough = LockedBox<Bool?>(nil)
        let readAfterKeyUp = LockedArray<String>()
        let helperHintsBeforeKeyUp = LockedArray<String>()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                if keyUpFlag.get() {
                    let isEnough = FirstListen.current?.isEnough()
                    tailFirstListenEnough.set(isEnough)
                    readAfterKeyUp.append("\(samples.count / 16_000) s: \(isEnough.map(String.init) ?? "nobody asked")")
                }
                return Self.mockWordResult(for: samples, in: audio, wordPrefix: "english", locked: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.streamsUnbrokenEnglishTakes = true
        controller.expectsEnglish = true
        controller.secondEar = {
            var source = SecondEarSource(
                taught: [],
                readers: [.english: { _, _ in nil }],
                isEnglish: { _ in true }
            )
            source.leadingEnglish = LeadingEnglishSource(
                read: { _, first in
                    if !keyUpFlag.get() { helperHintsBeforeKeyUp.append(first) }
                    return first.isEmpty ? "english0 english1 english2" : first
                }
            )
            return source
        }

        // Feed audio to liveAudioSink so EarlyEnglish accumulates audio alongside segment cuts.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        await capture.feedAllLiveAudio()
        await waitUntil { helperHintsBeforeKeyUp.values.contains { !$0.isEmpty } }
        keyUpFlag.set(true)
        controller.stop()
        await waitUntil { controller.state == .idle }

        XCTAssertEqual(
            tailFirstListenEnough.get(), true,
            "English leading helper sets FirstListen.isEnough on tail; read after the key: \(readAfterKeyUp.values)"
        )
        XCTAssertTrue(
            helperHintsBeforeKeyUp.values.contains { !$0.isEmpty },
            "EarlyEnglish receives Voice 5.1 words while speaking during unbroken speech"
        )
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertTrue(inserted[0].lowercased().contains("english0"))
        XCTAssertTrue(inserted[0].lowercased().contains("english33"))
    }
}

// MARK: - Small thread-safe boxes (Linux-compatible, no os.OSAllocatedUnfairLock)

private final class LockedArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    var values: [Element] { lock.withLock { storage } }
    func append(_ value: Element) { lock.withLock { storage.append(value) } }
}

private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) { storage = initial }
    func get() -> Value { lock.withLock { storage } }
    func set(_ value: Value) { lock.withLock { storage = value } }

    @discardableResult
    func mutate<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&storage) }
    }
}

/// What the second reader hears of a running stretch ahead of its end.
extension OverlappedStreamingTests {
    /// The first one has cut at 10, 20, 31 and 41 s, the second one at 19 s.
    private func readAhead(_ read: @escaping @Sendable (_ seconds: Int) async -> Int?) async -> EarlyReadings<Int> {
        let early = EarlyReadings<Int>(
            beyond: 30 * 16_000, overlap: OverlappedStreamPolicy.overlap, isFor: { _ in true }
        ) { samples, before, _ in await read((samples.count - before) / 16_000) }
        func cut(_ from: Int, _ to: Int) {
            let before = min(from, 2)
            early.submit(.commitOverlapped(
                samples: [Float](repeating: 0.25, count: (to - from + before) * 16_000), baseOffset: from * 16_000,
                coreCount: (to - from) * 16_000, overlap: before * 16_000, endedUnbroken: true
            ))
        }
        early.submit(.unbroken(samples: [Float](repeating: 0.25, count: 19 * 16_000), baseOffset: 0))
        cut(0, 10)
        cut(10, 20)
        cut(20, 31)
        _ = await early.reading(of: 19 * 16_000..<31 * 16_000)
        cut(31, 41)
        return early
    }

    /// The second one ends its own piece where a reading ahead has just been
    /// dropped. That one's end is not the end of the new one.
    func testADroppedReadingDoesNotFinishTheNextOneOfTheSamePiece() async {
        let calls = MeasurementBox<Int>(), dropped = Gate(), next = Gate()
        let early = await readAhead { seconds in
            guard seconds == 22 else { return seconds }
            let call = (calls.get() ?? 0) + 1
            calls.set(call)
            await (call == 1 ? dropped : next).pass()
            return call == 1 ? nil : seconds
        }
        func reaches(_ count: Int) async {
            for _ in 0..<12_000 where calls.get() != count { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(calls.get(), count)
        }
        await reaches(1)
        early.submit(.unbroken(samples: [Float](repeating: 0.25, count: 22 * 16_000), baseOffset: 19 * 16_000))
        await dropped.open()
        await reaches(2)
        let piece = 19 * 16_000..<41 * 16_000
        XCTAssertTrue(early.progress(of: piece).isStarted)
        XCTAssertFalse(early.progress(of: piece).isDone)
        await next.open()
        let heard = await early.reading(of: piece)
        XCTAssertEqual(heard, 22)
        XCTAssertTrue(early.progress(of: piece).isDone)
        early.cancel()
    }
}

/// Two pieces of the primary recognizer that share two seconds before a cut.
extension OverlappedStreamingTests {
    private func word(_ text: String, _ start: Double, _ end: Double) -> ASRResult.Word {
        .init(text: text, start: start, end: end, confidence: 0.95)
    }

    private func joined(_ one: [ASRResult.Word], _ other: [ASRResult.Word]) -> [ASRResult.Word] {
        OverlappedTranscriptJoiner.joinWords(one, other, seam: 160_000, overlap: 32_000)
    }

    /// The recognizer writes a code as one number. Where a cut lies within it, the two
    /// pieces have different numbers of the same code: no digit is said twice, and none
    /// is lost. (The codes are made up, the numbers and times are the recognizer's.)
    func testACodeThatLiesOverACutKeepsItsDigits() {
        let code = word("код", 7, 7.24)
        for (left, right, whole) in [
            ([word("58188944.", 7.32, 9.88)], [word("1889", 8.15, 9.2), word("445,", 9.5, 10.39)], "код 581889445,"),
            ([word("22244778.", 7.84, 9.63)], [word("22447785,", 8.3, 10.24)], "код 222447785,"),
            ([word("2277996.", 7.6, 9.52)], [word("27799665,", 8.24, 10.64)], "код 227799665,"),
            ([word("2-2-0077.", 8.08, 9.92)], [word("220077,", 8.24, 9.6), word("а", 9.6, 9.76)], "код 2-2-0077, а"),
            ([word("семь", 7.77, 7.99), word("семь", 8.07, 8.29), word("один", 8.37, 8.44), word("один", 8.67, 8.74),
              word("девять", 8.97, 9.27), word("четыре.", 9.34, 9.64)],
             [word("7-1-1-9-4.", 8.22, 10.02), word("0-0,", 10.02, 10.47)], "код семь семь 1-1-9-4. 0-0,"),
            ([word("5744К884.", 7.2, 9.9)], [word("8844-5,", 8.7, 10.6)], "код 5744К8844-5,"),
            ([word("8899.", 7.2, 8.6)], [word("99022sb.", 8.1, 11)], "код 8899022sb."),
        ] {
            XCTAssertEqual(joined([code] + left, right).map(\.text).joined(separator: " "), whole)
        }
        // Nothing is divided that isn't a code, and what stays is as it was.
        let price = word("1,250.50", 9.4, 9.8), year = word("2026-го", 8.2, 8.7), next = word("года", 10.2, 10.5)
        XCTAssertEqual(joined([year, price], [price, next]).map(\.text), ["2026-го", "1,250.50", "года"])
        XCTAssertEqual(joined([word("5-6-", 8, 8.4)], [next]), [word("5-6-", 8, 8.4), next])
    }

    /// Both have the word, one of them before the middle and the other behind it, and
    /// nothing holds the two together: it is said once.
    func testAWordOnBothSidesOfTheMiddleIsSaidOnce() {
        let next = word("отправляй", 10.05, 10.5), pay = word("оплату", 7, 7.2)
        XCTAssertEqual(joined([pay, word("не", 9.15, 9.25)], [word("не", 8.8, 8.9), next]).map(\.text), ["оплату", "не", "отправляй"])
        XCTAssertEqual(joined([pay, word("не", 8.8, 8.9)], [word("не", 9.15, 9.25), next]).map(\.text), ["оплату", "не", "отправляй"])
    }

    /// Both have the word before it, the later piece a moment later: "не" lies free
    /// after the one that is written.
    func testAWordRightAfterTheSharedOneStays() {
        let share = word("отправляй", 10.08, 10.4)
        for later in [0, 0.04, 0.08, 0.12] {
            XCTAssertEqual(
                joined(
                    [word("оплату", 8.8, 9.04), word("не", 9.04, 9.36)], [word("оплату", 8.8 + later, 9.04 + later), share]
                ).map(\.text), ["оплату", "не", "отправляй"], "\(later)"
            )
        }
    }
}

extension OverlappedStreamingControllerTests {
    /// Where even that has lost the number, all since the pause is read, or the whole take.
    func testANumberThatIsLostInTheNewReadingIsReadInOneGo() async {
        for (paused, seconds) in [(5, [5, 10, 12, 17, 25]), (0, [15, 12, 17, 30])] {
            let read = await readPieces("4471", at: 23, paused: paused, losesIt: 17)
            XCTAssertEqual(read.seconds, seconds)
            XCTAssertEqual(read.words, (0..<30).map { $0 == 23 ? "4471" : "слово\($0)" })
        }
    }

    /// 30 s with a word in each second and `number` in one of them: a pause at `paused`,
    /// cuts at 15 and 25 s. A reading of `losesIt` seconds doesn't hear it. How long the
    /// readings were, and what was pasted.
    private func readPieces(
        _ number: String, at second: Int, paused: Int, losesIt: Int = 0
    ) async -> (seconds: [Int], words: [String]) {
        let audio = Self.indexedAudio(seconds: 30)
        func piece(_ from: Int, _ to: Int, overlap: Int, isCut: Bool) -> (event: LiveSegmentEvent, consumedDelta: Int) {
            (.commitOverlapped(
                samples: Array(audio[(from - overlap) * 16_000..<to * 16_000]), baseOffset: from * 16_000,
                coreCount: (to - from) * 16_000, overlap: overlap * 16_000, endedUnbroken: isCut
            ), (to - from) * 16_000)
        }
        let pieces = (paused > 0 ? [piece(0, paused, overlap: 0, isCut: false)] : [])
            + [piece(paused, 15, overlap: 0, isCut: true), piece(15, 25, overlap: 2, isCut: true)]
        let inserter = FakeInserter(), reads = LockedArray<Int>()
        let controller = DictationController(
            capture: ValleyCapture(samples: audio, manualEvents: pieces),
            transcribe: { _ in throw ASREngineError.modelsNotLoaded },
            transcribeSamples: { sound in
                reads.append(sound.count / 16_000)
                let words = Self.mockWordResult(for: sound, in: audio, wordPrefix: "слово").words.map { word in
                    word.text == "слово\(second)" && sound.count / 16_000 != losesIt
                        ? .init(text: number, start: word.start, end: word.end, confidence: 0.9) : word
                }
                return .init(
                    text: words.map(\.text).joined(separator: " "), words: words,
                    audioDuration: Double(sound.count) / 16_000, processingDuration: 0
                )
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.secondEar = { Self.silentHelpers() }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening && reads.values.count == pieces.count }
        controller.stop()
        await waitUntil { controller.state == .idle }
        let pasted = await inserter.insertedTexts
        return (reads.values, (pasted.first ?? "").lowercased().split(separator: " ").map(String.init))
    }
}

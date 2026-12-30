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

    func testSilenceOnlyPiecesConcatenateIdentically() {
        let p0 = OverlappedTranscriptJoiner.Piece(
            coreStart: 0,
            coreCount: 8 * 16_000,
            overlap: 0,
            text: "Первая фраза.",
            words: [word("Первая", at: 0.2), word("фраза.", at: 0.8)],
            endedUnbroken: false
        )
        let p1 = OverlappedTranscriptJoiner.Piece(
            coreStart: 8 * 16_000,
            coreCount: 6 * 16_000,
            overlap: 0,
            text: "Вторая фраза.",
            words: [word("Вторая", at: 0.5), word("фраза.", at: 1.1)],
            endedUnbroken: false
        )
        let joined = OverlappedTranscriptJoiner.join([p0, p1], totalSamples: 14 * 16_000)
        XCTAssertEqual(joined.text, "Первая фраза. Вторая фраза.")
        XCTAssertEqual(joined.words.map(\.text), ["Первая", "фраза.", "Вторая", "фраза."])
        XCTAssertEqual(joined.words[2].start, 8.5, accuracy: 0.001)
        XCTAssertEqual(joined.stretches, [
            TakeStretch(range: 0..<(8 * 16_000), text: "Первая фраза."),
            TakeStretch(range: (8 * 16_000)..<(14 * 16_000), text: "Вторая фраза."),
        ])
    }

    func testOverlappedPiecesAnchorMatchJoinsWithoutLossOrDuplication() {
        // Seam at 10.0 s (160_000 samples), 2.0 s overlap -> overlap covers [8.0 s, 10.0 s),
        // midpoint at 9.0 s. Anchor word "система" sits near 9.0 s in both pieces with slight jitter.
        let p0 = OverlappedTranscriptJoiner.Piece(
            coreStart: 0,
            coreCount: 10 * 16_000,
            overlap: 0,
            text: "Наша новая система работает быстро",
            words: [
                word("Наша", at: 7.4),
                word("новая", at: 8.2),
                word("система", at: 8.95),
                word("работает", at: 9.5),
                word("быстр", at: 9.85, duration: 0.15), // clipped right edge!
            ],
            endedUnbroken: true
        )
        let p1 = OverlappedTranscriptJoiner.Piece(
            coreStart: 10 * 16_000,
            coreCount: 6 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            text: "новая система работает быстро всегда",
            words: [
                // Piece 1 clock starts at 8.0 s (10.0 - 2.0).
                word("новая", at: 0.18),      // 8.18 s
                word("система", at: 0.98),    // 8.98 s (matches 8.95 s anchor!)
                word("работает", at: 1.52),   // 9.52 s
                word("быстро", at: 1.92),     // 9.92 s (intact, unclipped!)
                word("всегда", at: 2.50),     // 10.50 s
            ],
            endedUnbroken: false
        )
        let joined = OverlappedTranscriptJoiner.join([p0, p1], totalSamples: 16 * 16_000)
        XCTAssertEqual(joined.text, "Наша новая система работает быстро всегда")
        XCTAssertEqual(joined.words.map(\.text), ["Наша", "новая", "система", "работает", "быстро", "всегда"])
        // Unbroken piece 0 + piece 1 merge into one continuous TakeStretch.
        XCTAssertEqual(joined.stretches, [
            TakeStretch(range: 0..<(16 * 16_000), text: "Наша новая система работает быстро всегда"),
        ])
    }

    func testOverlappedAnchorDropsSpuriousSentencePeriod() {
        let p0 = OverlappedTranscriptJoiner.Piece(
            coreStart: 0,
            coreCount: 10 * 16_000,
            overlap: 0,
            text: "Этот проект.",
            words: [
                word("Этот", at: 8.2),
                word("проект.", at: 8.9),
            ],
            endedUnbroken: true
        )
        let p1 = OverlappedTranscriptJoiner.Piece(
            coreStart: 10 * 16_000,
            coreCount: 5 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            text: "проект продолжается дальше",
            words: [
                word("проект", at: 0.92),
                word("продолжается", at: 1.5),
                word("дальше", at: 2.3),
            ],
            endedUnbroken: false
        )
        let joined = OverlappedTranscriptJoiner.join([p0, p1], totalSamples: 15 * 16_000)
        XCTAssertEqual(joined.text, "Этот проект продолжается дальше")
    }

    func testOverlappedMidpointFallbackAndBoundaryDedup() {
        // No matching word within 0.3 s, so joiner falls back to midpoint (9.0 s)
        // and still deduplicates matching boundary words within 0.6 s.
        let p0 = OverlappedTranscriptJoiner.Piece(
            coreStart: 0,
            coreCount: 10 * 16_000,
            overlap: 0,
            text: "hello world test",
            words: [
                word("hello", at: 8.1, duration: 0.2),
                word("world", at: 8.75, duration: 0.2), // mid = 8.85 (< 9.0)
                word("garbled", at: 9.6, duration: 0.2),
            ],
            endedUnbroken: true
        )
        let p1 = OverlappedTranscriptJoiner.Piece(
            coreStart: 10 * 16_000,
            coreCount: 5 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            text: "world again soon",
            words: [
                word("world", at: 1.15, duration: 0.2), // take-clock mid = 9.25 (> 9.0, 0.4 s from 8.85)
                word("again", at: 1.8, duration: 0.2),
                word("soon", at: 2.4, duration: 0.2),
            ],
            endedUnbroken: false
        )
        let joined = OverlappedTranscriptJoiner.join([p0, p1], totalSamples: 15 * 16_000)
        XCTAssertEqual(joined.text, "hello world again soon")
    }

    func testMixedSilenceAndUnbrokenCutsGroupStretchesCorrectly() {
        // Pieces 0 (unbroken) + 1 (silence cut) -> Stretch 0 [0..22s)
        // Piece 2 (silence cut) -> Stretch 1 [22s..30s)
        let p0 = OverlappedTranscriptJoiner.Piece(
            coreStart: 0,
            coreCount: 10 * 16_000,
            overlap: 0,
            text: "one two",
            words: [word("one", at: 1.0), word("two", at: 8.9)],
            endedUnbroken: true
        )
        let p1 = OverlappedTranscriptJoiner.Piece(
            coreStart: 10 * 16_000,
            coreCount: 12 * 16_000,
            overlap: OverlappedStreamPolicy.overlap,
            text: "two three.",
            words: [word("two", at: 0.9), word("three.", at: 4.0)],
            endedUnbroken: false
        )
        let p2 = OverlappedTranscriptJoiner.Piece(
            coreStart: 22 * 16_000,
            coreCount: 8 * 16_000,
            overlap: 0,
            text: "Four five.",
            words: [word("Four", at: 1.0), word("five.", at: 2.0)],
            endedUnbroken: false
        )
        let joined = OverlappedTranscriptJoiner.join([p0, p1, p2], totalSamples: 30 * 16_000)
        XCTAssertEqual(joined.text, "one two three. Four five.")
        XCTAssertEqual(joined.stretches, [
            TakeStretch(range: 0..<(22 * 16_000), text: "one two three."),
            TakeStretch(range: (22 * 16_000)..<(30 * 16_000), text: "Four five."),
        ])
    }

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

    func testCoreResultTrimsOverlapAndShiftsTimestamps() {
        let result = ASRResult(
            text: "old overlap new words",
            words: [
                word("old", at: 0.4),
                word("overlap", at: 1.5),
                word("new", at: 2.1),
                word("words", at: 2.8),
            ],
            audioDuration: 12.0,
            processingDuration: 0.1
        )
        let core = OverlappedTranscriptJoiner.coreResult(
            result,
            overlap: OverlappedStreamPolicy.overlap,
            coreCount: 10 * 16_000
        )
        XCTAssertEqual(core.text, "new words")
        XCTAssertEqual(core.words.map(\.text), ["new", "words"])
        XCTAssertEqual(core.words[0].start, 0.1, accuracy: 0.001)
        XCTAssertEqual(core.words[1].start, 0.8, accuracy: 0.001)
        XCTAssertEqual(core.audioDuration, 10.0, accuracy: 0.001)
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

    func testQuietestPlaceCustomLengthsBoundTailUnderTwelveSeconds() {
        var quietest = QuietestPlace(
            longest: OverlappedStreamPolicy.unbrokenLongest,
            reach: OverlappedStreamPolicy.unbrokenReach
        )
        let total = 60 * 16_000
        let audio = [Float](repeating: 0.3, count: total)
        var cuts: [Range<Int>] = []
        for start in stride(from: 0, to: total, by: 1_600) {
            let end = min(start + 1_600, total)
            quietest.hear(audio[start..<end])
            while let stretch = quietest.ended() {
                cuts.append(stretch)
            }
        }
        XCTAssertGreaterThanOrEqual(cuts.count, 5)
        for cut in cuts {
            XCTAssertLessThanOrEqual(cut.count, OverlappedStreamPolicy.unbrokenLongest)
        }
        let consumed = cuts.last?.upperBound ?? 0
        XCTAssertLessThan(total - consumed, OverlappedStreamPolicy.unbrokenLongest)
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

    /// The third piece was read once more with the second: it stands for both, and the
    /// first one is joined with it where it was joined with the second.
    func testAPieceReadWithTheOneBeforeStandsForBoth() {
        for isTimed in [true, false] {
            func piece(_ text: String, core: Range<Int>, from: Int) -> OverlappedTranscriptJoiner.Piece {
                .init(
                    coreStart: core.lowerBound * 16_000, coreCount: core.count * 16_000, overlap: (core.lowerBound - from) * 16_000,
                    text: text,
                    words: isTimed ? text.split(separator: " ").enumerated().map { word(String($1), at: 0.2 + Double($0)) } : [],
                    endedUnbroken: true
                )
            }
            let joined = OverlappedTranscriptJoiner.join([
                piece("раз два три четыре пять", core: 0..<5, from: 0), piece("четыре пять шесть код 44 7", core: 5..<9, from: 3),
                piece("четыре пять шесть код 4471 потом всё", core: 9..<12, from: 3), piece("потом всё конец", core: 12..<13, from: 8),
            ], totalSamples: 13 * 16_000)
            XCTAssertEqual(joined.text, "раз два три четыре пять шесть код 4471 потом всё конец", "with times: \(isTimed)")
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

    /// The first one reads pieces of 12 s, the second one its own of up to 25 s: a
    /// stretch comes to it whole, with all the words the first one wrote in it.
    func testTheSecondOneKeepsPiecesOfItsOwn() async {
        let second = 16_000, overlap = OverlappedStreamPolicy.overlap
        let seen = LockedArray<(count: Int, before: Int, words: String)>()
        let readings = EarlyReadings<Int>(beyond: 100 * second, overlap: overlap, isFor: { _ in true }) {
            samples, before, first in
            let words = (first?.words ?? []).map { "\($0.text) \($0.start)" }.joined(separator: ", ")
            seen.append((samples.count, before, words))
            return samples.count
        }
        func sound(_ range: Range<Int>) -> [Float] { range.map { Float($0 / second) } }
        func first(_ range: Range<Int>, before: Int, isLast: Bool) {
            readings.submit(.commitOverlapped(
                samples: sound(range.lowerBound - before..<range.upperBound), baseOffset: range.lowerBound,
                coreCount: range.count, overlap: before, endedUnbroken: !isLast
            ))
        }
        func heard(_ range: Range<Int>, _ text: String) {
            readings.heard(ASRResult(
                text: text, words: [.init(text: text, start: 1, end: 1.5)], audioDuration: 0, processingDuration: 0
            ), in: sound(range), baseOffset: range.lowerBound)
        }
        first(0..<11 * second, before: 0, isLast: false)
        heard(0..<11 * second, "раз")
        first(11 * second..<22 * second, before: overlap, isLast: false)
        readings.submit(.unbroken(samples: sound(0..<20 * second), baseOffset: 0))
        first(22 * second..<30 * second, before: overlap, isLast: true)
        heard(22 * second..<30 * second, "три")
        XCTAssertEqual(readings.parts(of: 0..<30 * second), [0..<20 * second, 20 * second..<30 * second])
        XCTAssertFalse(readings.progress(of: 20 * second..<30 * second).isStarted)
        heard(11 * second..<22 * second, "два")
        _ = await readings.reading(of: 20 * second..<30 * second)

        XCTAssertEqual(seen.values.map(\.count), [20 * second, 12 * second])
        XCTAssertEqual(seen.values.map(\.before), [0, overlap])
        XCTAssertEqual(seen.values.map(\.words), ["", "три 3.0"])

        // Nobody paused since: what is left begins at the second one's own end.
        readings.readRest(of: sound(0..<41 * second))
        XCTAssertTrue(readings.hasBegunRest(30 * second..<41 * second, after: 0))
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

    /// Cut once more where the first one has ended a piece, whole sentences stayed out of
    /// a loud take. Up to twenty seconds the rest is read in one go, as it is where nothing
    /// is read in pieces; what was heard ahead of its end is given up.
    func testARestOfUpToTwentySecondsIsReadInOneGo() async {
        for (length, isWhole) in [(41, true), (42, false)] {
            let second = 16_000, overlap = OverlappedStreamPolicy.overlap
            let readings = EarlyReadings<Int>(beyond: 25 * second, overlap: overlap, isFor: { _ in true }) { samples, _, _ in
                samples.count
            }
            func sound(_ range: Range<Int>) -> [Float] { [Float](repeating: 0.4, count: range.count) }
            for piece in [0..<10, 10..<20, 20..<31] {
                let range = piece.lowerBound * second..<piece.upperBound * second, before = min(overlap, range.lowerBound)
                readings.submit(.commitOverlapped(
                    samples: sound(range.lowerBound - before..<range.upperBound), baseOffset: range.lowerBound,
                    coreCount: range.count, overlap: before, endedUnbroken: true
                ))
                if piece == 10..<20 { readings.submit(.unbroken(samples: sound(0..<21 * second), baseOffset: 0)) }
            }
            _ = await readings.reading(of: 21 * second..<31 * second)
            readings.readRest(of: sound(0..<length * second), inPieces: true)
            XCTAssertEqual(readings.before(rest: 21 * second..<length * second), isWhole ? overlap : nil)
            XCTAssertEqual(readings.before(rest: 31 * second..<length * second), isWhole ? nil : overlap)
            readings.cancel()
        }
    }

    /// A few seconds alone are too little to follow a voice in a loud room.
    func testTheLastPieceBringsTenSecondsAlong() async {
        let second = 16_000
        XCTAssertEqual(OverlappedStreamPolicy.before(last: 3 * second), 7 * second)
        XCTAssertEqual(OverlappedStreamPolicy.before(last: 8 * second), 2 * second)
        XCTAssertEqual(OverlappedStreamPolicy.before(last: 12 * second), 2 * second)
        for inPieces in [true, false] {
            let readings = EarlyReadings<Int>(
                beyond: 15 * second, overlap: OverlappedStreamPolicy.overlap, isFor: { _ in true }
            ) { samples, _, _ in samples.count }
            readings.submit(.unbroken(samples: [Float](repeating: 0.4, count: 21 * second), baseOffset: 0))
            readings.readRest(of: [Float](repeating: 0.4, count: 24 * second), inPieces: inPieces)
            XCTAssertEqual(
                readings.before(rest: 21 * second..<24 * second), inPieces ? 7 * second : 2 * second,
                "only where the take is read in pieces"
            )
            readings.cancel()
        }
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

    func testSwitchOffByDefaultPreservesExactLegacyBehavior() async {
        let audio = Self.indexedAudio(seconds: 60)
        let capture = ValleyCapture(samples: audio)
        let inserter = FakeInserter()
        let decodedLengths = LockedArray<Int>()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                decodedLengths.append(samples.count)
                return ASRResult(
                    text: "legacy whole take",
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.01
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )

        XCTAssertFalse(controller.streamsUnbrokenTakes, "switch must default to OFF")
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        controller.stop()
        await waitUntil { controller.state == .idle }

        let history = await capture.streamsUnbrokenHistory
        XCTAssertEqual(history, [false])
        XCTAssertEqual(decodedLengths.values, [60 * 16_000], "with switch OFF, 60 s unbroken take decodes whole")
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Legacy whole take"])
    }

    func testSwitchOnStreamsSixtySecondUnbrokenTakeAndOnlyDecodesShortTailAfterKeyUp() async {
        let audio = Self.indexedAudio(seconds: 60)
        let capture = ValleyCapture(samples: audio)
        let inserter = FakeInserter()
        let keyUpFlag = LockedBox(false)
        let beforeKeyUpLengths = LockedArray<Int>()
        let afterKeyUpLengths = LockedArray<Int>()
        let seenFirstListenOnTail = LockedBox<Bool?>(nil)

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                if keyUpFlag.get() {
                    afterKeyUpLengths.append(samples.count)
                    seenFirstListenOnTail.set(FirstListen.current != nil)
                } else {
                    beforeKeyUpLengths.append(samples.count)
                }
                return Self.mockWordResult(for: samples, in: audio)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.secondEar = { Self.silentHelpers() }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        // Wait for all 5+ pre-key-up valley pieces to finish decoding while key is held.
        await waitUntil { beforeKeyUpLengths.values.count >= 5 }
        keyUpFlag.set(true)
        controller.stop()
        await waitUntil { controller.state == .idle }

        let tailDecodes = afterKeyUpLengths.values
        XCTAssertEqual(tailDecodes.count, 1, "only the bounded tail should decode after key-up")
        XCTAssertLessThanOrEqual(
            tailDecodes[0],
            OverlappedStreamPolicy.unbrokenLongest + OverlappedStreamPolicy.overlap,
            "post-key-up decode must never exceed 14 s (12 s new + 2 s overlap)"
        )
        // The helper that leads has begun already, so Voice 5.1 doesn't listen again.
        XCTAssertEqual(seenFirstListenOnTail.get(), true)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        let words = inserted[0].split(separator: " ").map(String.init)
        // Every second 0..<60 should appear ONCE in exact order (no duplicates or gaps at seams!).
        XCTAssertEqual(words.count, 60)
        XCTAssertEqual(words.first?.lowercased(), "word0")
        XCTAssertEqual(words.last, "word59")
        XCTAssertEqual(Set(words.map { $0.lowercased() }).count, 60, "no seam duplicates")
    }

    func testShortTailAfterUnbrokenCutDoesNotReDecodePreviousPiece() async {
        // 10.4 s take with an unbroken cut at 10.0 s -> only 0.4 s new audio after cut.
        // The last piece brings the sound before it along up to ten seconds. The one
        // before it stands and is not read once more.
        let audio = Self.indexedAudio(seconds: 10.4)
        let cut = 10 * 16_000
        let manual: [(event: LiveSegmentEvent, consumedDelta: Int)] = [
            (
                .commitOverlapped(
                    samples: Array(audio[0..<cut]),
                    baseOffset: 0,
                    coreCount: cut,
                    overlap: 0,
                    endedUnbroken: true
                ),
                cut
            ),
        ]
        let capture = ValleyCapture(samples: audio, manualEvents: manual)
        let inserter = FakeInserter()
        let decodeLengths = LockedArray<Int>()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                decodeLengths.append(samples.count)
                return Self.mockWordResult(for: samples, in: audio)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.secondEar = { Self.silentHelpers() }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        await waitUntil { decodeLengths.values.count == 1 }
        controller.stop()
        await waitUntil { controller.state == .idle }

        XCTAssertEqual(
            decodeLengths.values,
            [10 * 16_000, OverlappedStreamPolicy.shortestLast],
            "0.4 s after an unbroken cut are read with the 9.6 s before them, and all 10.4 s are not"
        )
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

    func testATakeWithWordsEverywhereOrAQuietEndIsNotReadWhole() async {
        let full = await readTake(lastPiece: "слово", helper: nil)
        XCTAssertEqual(full.wholeReadings, 0)
        XCTAssertEqual(full.words, (0..<45).map { "слово\($0)" })
        let quiet = await readTake(lastPiece: "", helper: nil, quietFrom: 38)
        XCTAssertEqual(quiet.wholeReadings, 0)
        XCTAssertEqual(quiet.words.last, "слово37")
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

    /// Up to thirty seconds the second one reads the cleaned sound of the whole take.
    /// Pieces would take that away, so they begin behind it.
    func testATakeOfUpToThirtySecondsIsReadWholeAsEver() async {
        for seconds in [18, 26, 28, 30] { await readWhole(Double(seconds), true) }
        await readWhole(30.5, false)
    }

    private func readWhole(_ seconds: Double, _ isWhole: Bool) async {
        let audio = Self.indexedAudio(seconds: seconds)
        let capture = ValleyCapture(samples: audio)
        let inserter = FakeInserter()
        let keyUpFlag = LockedBox(false)
        let afterKeyUpVoice51 = LockedArray<Int>()
        let helperParts = LockedBox(0), cleaner = SpyCleaner()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                if keyUpFlag.get() { afterKeyUpVoice51.append(samples.count) }
                return Self.mockWordResult(for: samples, in: audio, wordPrefix: "слово", locked: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
            source.leading = LeadingEarSource(
                voice: { samples in
                    let rows = max(4, samples.count / 1_280)
                    let lock = (0..<rows).flatMap { _ in [Float(0.75), Float(0.75), Float(-0.4), Float(1.0)] }
                    return LeadingEarSource.Voice(mark: [1, 2], lock: lock)
                },
                read: { samples, pieces, _ in
                    helperParts.mutate { $0 += 1 }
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
        keyUpFlag.set(true)
        controller.stop()
        await waitUntil { controller.state == .idle }

        XCTAssertEqual(afterKeyUpVoice51.values.contains(audio.count), isWhole, "\(seconds) s")
        XCTAssertEqual(cleaner.recorded.contains("takeIsOver"), isWhole, "\(seconds) s")
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertTrue(inserted[0].lowercased().contains("точнее0"), "\(seconds) s")
        XCTAssertTrue(inserted[0].lowercased().contains("точнее\(Int(seconds) - 1)"), "\(seconds) s")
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

    /// English is read in pieces only once its own words were counted, and from 45 seconds on.
    func testATakeExpectedInEnglishIsReadAsBeforeUntilEnglishIsOnToo() async {
        for (isOn, seconds) in [(false, 48.0), (true, 44), (true, 48)] {
            let audio = Self.indexedAudio(seconds: seconds), capture = ValleyCapture(samples: audio)
            let isKeyUp = LockedBox(false), readAfterKeyUp = LockedArray<Int>(), readBefore = LockedArray<Int>()
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
                transcribeSamples: { samples in
                    (isKeyUp.get() ? readAfterKeyUp : readBefore).append(samples.count)
                    return Self.mockWordResult(for: samples, in: audio, wordPrefix: "english", locked: true)
                },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
                pipeline: { _ in TextPipeline(mode: .verbatim) }
            )
            controller.streamsUnbrokenTakes = true
            controller.streamsUnbrokenEnglishTakes = isOn
            controller.expectsEnglish = true
            controller.secondEar = { Self.silentHelpers() }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening }
            isKeyUp.set(true)
            controller.stop()
            await waitUntil { controller.state == .idle }
            XCTAssertEqual(readAfterKeyUp.values.contains(audio.count), !isOn || seconds < 45, "\(isOn) \(seconds)")
        }
    }

    /// The helper has its time from the moment the first one's words are there, not from
    /// the key: what is left to read is less, but nothing that was begun is dropped.
    func testTheLastPieceOfAnEnglishTakeHasTheTimeItAlwaysHad() async {
        let audio = Self.indexedAudio(seconds: 48), capture = ValleyCapture(samples: audio), inserter = FakeInserter()
        let isKeyUp = LockedBox(false)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                if isKeyUp.get() { try await Task.sleep(for: .milliseconds(300)) }
                return Self.mockWordResult(for: samples, in: audio, wordPrefix: "english", locked: true)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(mode: .verbatim) }
        )
        controller.streamsUnbrokenTakes = true
        controller.streamsUnbrokenEnglishTakes = true
        controller.expectsEnglish = true
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.leadingEnglish = LeadingEnglishSource(read: { _, first in
                guard isKeyUp.get() else { return first.isEmpty ? "english0 english1 english2" : first }
                try? await Task.sleep(for: .milliseconds(200))
                return first.uppercased()
            })
            source.leadingEnglish?.patience = .seconds(5)
            return source
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        await capture.feedAllLiveAudio()
        isKeyUp.set(true)
        controller.stop()
        await waitUntil { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertTrue(inserted.first?.contains("ENGLISH47") == true, inserted.first?.suffix(40).description ?? "")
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

    /// The longer reading failed. The shorter one before it has words, or has
    /// found nobody, which counts as well.
    func testAFailedReadingAheadLeavesTheOneBeforeIt() async {
        for heard in [12, 0] {
            let early = await readAhead { $0 == 22 ? nil : $0 == 12 ? heard : $0 }
            _ = await early.reading(of: 19 * 16_000..<41 * 16_000)
            early.readRest(of: [Float](repeating: 0.25, count: 44 * 16_000))
            XCTAssertTrue(early.hasBegunRest(31 * 16_000..<44 * 16_000, after: OverlappedStreamPolicy.overlap))
            XCTAssertEqual(early.begun(in: 0..<44 * 16_000), [0..<19 * 16_000, 19 * 16_000..<31 * 16_000])
            early.cancel()
        }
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

    /// Both readings are the same. The digit was said twice, not three times.
    func testARepeatedWordAtACutPairsInOrder() {
        let both = [word("два", 8.72, 8.84), word("два", 8.94, 9.06)]
        let text = joined([word("код", 7, 7.4)] + both, both + [word("ноль", 10.1, 10.4)]).map(\.text)
        XCTAssertEqual(text, ["код", "два", "два", "ноль"])
    }

    func testAJoinNeverRunsBackInTime() {
        let words = joined(
            [word("да", 8.95, 9.05), word("нет", 9.17, 9.27)], [word("да", 8.69, 8.79), word("нет", 8.91, 9.01)]
        )
        XCTAssertEqual(words.map(\.text), ["да", "нет"])
        XCTAssertEqual(words.map(\.start), words.map(\.start).sorted())
    }

    /// The later piece has nothing where the earlier one has heard "не".
    func testAWordOnlyTheEarlierPieceHeardStays() {
        let after = word("отправляй", 10.05, 10.5), not = word("не", 9.5, 9.7)
        XCTAssertEqual(
            joined([word("оплату", 7, 7.2), not], [after]).map(\.text), ["оплату", "не", "отправляй"]
        )
        let shared = word("оплату", 8.85, 9.1)
        XCTAssertEqual(joined([shared, not], [shared, after]).map(\.text), ["оплату", "не", "отправляй"])
        // It has heard something there: that stands.
        XCTAssertEqual(
            joined([word("оплату", 7, 7.2), not], [word("нам", 9.5, 9.7), after]).map(\.text),
            ["оплату", "нам", "отправляй"]
        )
        // The word begins before the cut for one of them: said once.
        XCTAssertEqual(joined([shared, word("отправляй", 9.6, 9.95)], [shared, after]).map(\.text), ["оплату", "отправляй"])
    }

    /// Both have heard the same two digits, the later piece a quarter of a second
    /// later: they are said twice, not three or four times.
    func testWhatBothHaveHeardLaterIsNotAddedOnceMore() {
        let code = word("код", 8.88, 9.12), ready = word("готов", 10.48, 10.88)
        for (one, two) in [("два", "два"), ("семь", "два"), ("два", "ноль")] {
            let left = [word(one, 9.76, 9.84), word(two, 9.84, 9.92)]
            let right = [word(one, 10, 10.08), word(two, 10.08, 10.16), ready]
            XCTAssertEqual(joined([code] + left, [code] + right).map(\.text), ["код", one, two, "готов"])
            // The same where no word is near enough to hold on to.
            XCTAssertEqual(joined([word("код", 7, 7.2)] + left, right.map { shifted($0, by: 0.1) }).map(\.text), ["код", one, two, "готов"])
            // Only the earlier one has heard a word before them.
            XCTAssertEqual(
                joined([code, word("входа", 9.2, 9.6)] + left, [code] + right).map(\.text),
                ["код", "входа", one, two, "готов"]
            )
        }
        // More than a second apart it is another one.
        XCTAssertEqual(
            joined([code, word("семь", 9.28, 9.52)], [code, word("семь", 10.72, 10.96), ready]).map(\.text),
            ["код", "семь", "семь", "готов"]
        )
    }

    /// The later piece's next word begins before the cut, and "не" still lies free
    /// before it.
    func testAWordBeforeTheNextOneKeepsItsPlace() {
        let not = word("не", 9.44, 9.6)
        for start in [10.08, 10, 9.98, 9.84, 9.76, 9.62] {
            let send = word("отправляй", start, start + 0.56)
            for pay in [word("оплату", 8.88, 9.12), word("оплату", 7.6, 7.84)] {
                XCTAssertEqual(
                    joined([pay, not], pay.start > 8 ? [pay, send] : [send]).map(\.text),
                    ["оплату", "не", "отправляй"], "\(start)"
                )
            }
        }
    }

    /// "Unsure" is what the earlier piece hears of others or of half a word, and where
    /// the later one has a whole word more before the cut, it has listened there too.
    func testAnUnsureWordAndOneBeforeAWholeWordAreNotAdded() {
        let pay = word("оплату", 8.88, 9.12), send = word("отправляй", 10.05, 10.5)
        let unsure = ASRResult.Word(text: "не", start: 9.44, end: 9.6, confidence: 0.7)
        XCTAssertEqual(joined([pay, unsure], [pay, send]).map(\.text), ["оплату", "отправляй"])
        XCTAssertEqual(
            joined([pay, word("на", 9.2, 9.3)], [pay, word("нам", 9.4, 9.6), send]).map(\.text), ["оплату", "нам", "отправляй"]
        )
    }

    /// One reading ends with the word, and in the other it lasts into the pause behind
    /// it: their middles are far apart, and it was said once.
    func testAWordThatLastsIntoThePauseIsSaidOnce() {
        XCTAssertEqual(
            joined(
                [word("overpowering", 8.85, 9.41), word("him,", 9.65, 9.97)],
                [word("overpowering", 8.81, 9.53), word("him.", 10, 10.96), word("Even", 10.96, 11.44)]
            ).map(\.text), ["overpowering", "him.", "Even"]
        )
    }

    /// At its own end the earlier piece guesses a word more, where the later one hears
    /// the word before it to its end.
    func testAGuessWithinTheLaterPiecesWordIsNotAdded() {
        XCTAssertEqual(
            joined(
                [word("man", 8.95, 9.11), word("to", 9.11, 9.27), word("marry", 9.27, 9.51), word("me.", 9.63, 9.95)],
                [word("man", 9, 9.16), word("to", 9.16, 9.4), word("marry,", 9.4, 10.04), word("who,", 10.04, 10.36)]
            ).map(\.text), ["man", "to", "marry,", "who,"]
        )
    }

    /// The later piece goes on where the earlier one has put a full stop: its mark
    /// stands, at the time the earlier one has heard the word.
    func testAnAnchorWithoutItsFullStopStaysInItsPlace() {
        let words = joined(
            [word("платёж", 8.82, 8.98), word("не.", 9.04, 9.12)], [word("не", 8.8, 8.88), word("отправляй", 9.36, 9.44)]
        )
        XCTAssertEqual(words.map(\.text), ["платёж", "не", "отправляй"])
        XCTAssertEqual(words.map(\.start), [8.82, 9.04, 9.36])
    }

    /// Said twice in the earlier piece, and nothing of it in the later one: the middle
    /// between the two makes no double of them.
    func testADigitSaidTwiceBeforeTheLaterPieceBeginsStaysTwice() {
        let ready = word("готов", 10.48, 10.88)
        for (one, two) in [("два", "два"), ("семь", "семь"), ("два", "ноль")] {
            for apart in [0.16, 0.24, 0.4] {
                let left = [word("код", 7.4, 7.72), word(one, 8.76, 8.88), word(two, 8.88 + apart, 9 + apart)]
                XCTAssertEqual(joined(left, [ready]).map(\.text), ["код", one, two, "готов"], "\(apart)")
                XCTAssertEqual(
                    joined(left, [word("ноль", 10.08, 10.32), ready]).map(\.text), ["код", one, two, "ноль", "готов"], "\(apart)"
                )
            }
        }
        // The later one has the second of them, a third of a second later.
        let left = [word("код", 7.4, 7.72), word("два", 8.8, 8.88), word("два", 9, 9.08)]
        XCTAssertEqual(joined(left, [word("два", 9.32, 9.4), ready]).map(\.text), ["код", "два", "два", "готов"])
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

    private func shifted(_ word: ASRResult.Word, by seconds: Double) -> ASRResult.Word {
        .init(text: word.text, start: word.start + seconds, end: word.end + seconds, confidence: word.confidence)
    }
}

extension OverlappedStreamingControllerTests {
    /// Joined from its pieces a long number had digits twice or not at all, and the first
    /// one alone is what every other rule leans on. So where a code is near a cut, or any
    /// number beside it, both sides of the cut are read together. Of what was said before
    /// the key only the last piece is read again after it.
    func testANumberAtTheLastCutIsReadWithTheLastPieceOnly() async {
        for (at, number, seconds) in [
            (9, "4471", [5, 10, 12, 10]), (12, "4471", [5, 10, 20, 10]), (12, "41", [5, 10, 12, 10]), (14, "41", [5, 10, 20, 10]),
            (22, "4471", [5, 10, 12, 17]), (24, "41", [5, 10, 12, 17]), (26, "4471", [5, 10, 12, 10, 17]), (28, "4471", [5, 10, 12, 10]),
            (14, "один", [5, 10, 12, 10]), (24, "one", [5, 10, 12, 10]),
        ] {
            let read = await readPieces(number, at: at, paused: 5)
            XCTAssertEqual(read.seconds, seconds, "\(number) at \(at)")
            XCTAssertEqual(read.words, (0..<30).map { $0 == at ? number : "слово\($0)" }, "\(number) at \(at)")
        }
    }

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

import XCTest
@testable import DictationCore

/// A short replacement, a separate ending or the overlapping end of an
/// unbroken stretch. The recognizer, detector and insertions are all fakes.
@MainActor
final class InterruptedReturnTests: XCTestCase {
    private enum Cut: Sendable, Equatable { case whole, short, separate, overlap }

    private actor Capture: AudioCapturing {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let samples: [Float]
        let prefix: Int
        let fileBacked: Bool
        let gap: Duration?
        let cut: Cut
        private var sink: (@Sendable (LiveSegmentEvent) -> Void)?

        init(cut: Cut, fileBacked: Bool, gap: Duration?) {
            self.cut = cut
            self.fileBacked = fileBacked
            self.gap = gap
            let lead = cut == .whole ? 0 : 12 * 16_000
            prefix = lead
            let extra = cut == .short ? 16_000 : 44_160
            samples = [Float](repeating: 0.3, count: lead) + [Float](repeating: 0.1, count: extra)
        }

        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { self.sink = sink }

        func startRecording() async throws -> URL {
            if prefix > 0 {
                let piece = Array(samples.prefix(prefix))
                if cut == .overlap {
                    sink?(.commitOverlapped(samples: piece, baseOffset: 0, coreCount: prefix,
                                            overlap: 0, endedUnbroken: true))
                } else {
                    sink?(.commit(piece))
                }
            }
            return file
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, Double(samples.count) / 16_000)
        }
        func takeBufferedSamples() async -> [Float]? { fileBacked ? nil : samples }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(url: file, duration: Double(samples.count) / 16_000,
                              samples: fileBacked ? nil : samples, lostAudio: gap, consumedSampleCount: prefix)
        }
        func abortRecording() async {}
    }

    private func check(
        _ cut: Cut, first: String, retry: String = "", file: Bool = false, locked: Bool = false,
        gap: Duration? = nil, speech: Bool? = false, wordText: String? = nil,
        sharedOnly: Bool = false, firstWords: [ASRResult.Word]? = nil, retryWords: [ASRResult.Word]? = nil,
        draft: String, presses: Int, line: UInt = #line
    ) async throws {
        let capture = Capture(cut: cut, fileBacked: file, gap: gap)
        let inserter = FakeInserter(), probed = UncheckedBox(false), retried = UncheckedBox(false)
        let extra = cut == .short ? 16_000 : 44_160
        @Sendable func result(_ text: String, count: Int, tokens: String? = nil) -> ASRResult {
            // The overlapping 10 s read starts 4.76 s into the take.
            // A repeat at 6.04 s is the very same phrase heard at 10.8 s.
            let origin = cut != .overlap ? 0.2 : (count == 12 * 16_000 ? 10.8 : (sharedOnly ? 6.04 : 7.4))
            let words = (tokens ?? text).split(separator: " ").enumerated().map { index, token in
                let start = origin + 0.4 * Double(index)
                return ASRResult.Word(text: String(token), start: start, end: start + 0.3)
            }
            return ASRResult(text: text, words: words, audioDuration: Double(count) / 16_000,
                             processingDuration: 0, usedSpeakerConditioning: locked)
        }
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                XCTAssertEqual(cut, .whole)
                return result(first, count: extra, tokens: wordText)
            },
            transcribeSamples: { samples in
                if let firstWords, samples.count == 12 * 16_000 {
                    return ASRResult(text: first, words: firstWords, audioDuration: 12,
                                     processingDuration: 0, usedSpeakerConditioning: locked)
                }
                if cut == .whole || samples.count == 12 * 16_000 {
                    return result(first, count: samples.count, tokens: wordText)
                }
                if samples.count == extra + 32_000 {
                    retried.value = true
                    return ASRResult(text: "Don't send it.", words: [
                        .init(text: "Don't", start: 1.9, end: 2.1),
                        .init(text: "send", start: 2.1, end: 2.4),
                        .init(text: "it.", start: 2.4, end: 2.7),
                    ], audioDuration: Double(samples.count) / 16_000, processingDuration: 0)
                }
                let count = cut == .short ? 13 * 16_000 : (cut == .overlap ? 10 * 16_000 : extra)
                XCTAssertEqual(samples.count, count)
                if let retryWords {
                    return ASRResult(text: retry, words: retryWords, audioDuration: Double(samples.count) / 16_000,
                                     processingDuration: 0, usedSpeakerConditioning: locked)
                }
                return result(retry, count: samples.count)
            },
            readSamples: { _ in capture.samples },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) },
            hasSpeechAfter: { boundary, samples in
                probed.value = true
                XCTAssertEqual(boundary, 32_000)
                XCTAssertEqual(samples.count - boundary, extra)
                XCTAssertEqual(samples.first, 0.3)
                XCTAssertEqual(samples.last, 0.1)
                return speech
            }
        )
        if wordText != nil {
            controller.filterVoiceLockWords = { words, _ in .keepSubset(keptIndices: Array(words.indices)) }
        } else if locked {
            controller.filterVoiceLockWords = { _, read in
                let original = await read()
                XCTAssertEqual(original?.count, 12 * 16_000)
                return .passThrough(.speakerMatched)
            }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .listening, line: line)
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .idle, line: line)
        let text = await inserter.insertedTexts, sent = await inserter.returnPresses
        let expected = TextPipeline(allowPressReturnCommand: false).process(draft).text
        XCTAssertEqual(sent, presses, first, line: line)
        XCTAssertEqual(text, [expected], first, line: line)
        XCTAssertEqual(probed.value, cut != .whole && (retry.isEmpty || sharedOnly), first, line: line)
        XCTAssertEqual(retried.value, cut == .separate && !locked && speech == true, first, line: line)
    }

    func testKnownGapVetoesOnlyReturn() async throws {
        try await check(.whole, first: "Draft. Send it.", gap: .milliseconds(50), draft: "Draft. Send it.", presses: 0)
        try await check(.whole, first: "План. Отправь.", file: true, gap: .milliseconds(50), draft: "План. Отправь.", presses: 0)
        try await check(.short, first: "Draft.", retry: "Draft. Press enter.", gap: .milliseconds(50),
                        draft: "Draft. Press enter.", presses: 0)
        try await check(.whole, first: "Ready? Send it.", gap: .zero, draft: "Ready?", presses: 1)
        // Three microphones that take over leave 13 ms out. No word fits in there.
        try await check(.whole, first: "Ready? Send it.", gap: .milliseconds(13), draft: "Ready?", presses: 1)
        try await check(.whole, first: "План. Отправь.", file: true, gap: .milliseconds(49), draft: "План.", presses: 1)
        try await check(.whole, first: "План. Отправь.", draft: "План.", presses: 1)
    }

    func testWordFilterCannotRewriteTheCommandWithTheSameCount() async throws {
        try await check(.whole, first: "Yes? Send it?", wordText: "Yes? Send it.", draft: "Yes? Send it.", presses: 0)
        try await check(.whole, first: "План. Отправить?", wordText: "План. Отправить.", draft: "План. Отправить.", presses: 0)
        try await check(.whole, first: "Yes? Send it.", wordText: "Yes? Send it.", draft: "Yes?", presses: 1)
    }

    func testReplacementMustKeepThePreviousWordsAndQuestions() async throws {
        try await check(.short, first: "Order ready. Don't send it.", retry: "Order ready. Send it.",
                        draft: "Order ready. Send it.", presses: 0)
        try await check(.short, first: "План. Отправь?", retry: "План. Отправь.", file: true, locked: true,
                        draft: "План. Отправь.", presses: 0)
        try await check(.short, first: "Order ready send it.", retry: "Order ready. Send it.",
                        draft: "Order ready. Send it.", presses: 0)
        try await check(.short, first: "order ready", retry: "Order ready. Send it.", locked: true,
                        draft: "Order ready.", presses: 1)
    }

    func testRestoringAConfirmedPieceDoesNotConfirmTheLastSecond() async throws {
        try await check(.short, first: "Draft. Send it.", speech: true, draft: "Draft. Send it.", presses: 0)
        try await check(.short, first: "План. Отправь.", file: true, locked: true, speech: nil,
                        draft: "План. Отправь.", presses: 0)
        try await check(.short, first: "Ready? Send it.", locked: true, draft: "Ready?", presses: 1)
    }

    func testUnresolvedSpeechCannotAuthorizeAReturnOrReviveALockedEnding() async throws {
        try await check(.separate, first: "Draft.", speech: true, draft: "Draft. send it.", presses: 0)
        try await check(.separate, first: "План. Отправь.", file: true, speech: nil, draft: "План. Отправь.", presses: 0)
        try await check(.separate, first: "Draft. Send it.", locked: true, speech: true, draft: "Draft. Send it.", presses: 0)
        try await check(.separate, first: "Ready? Send it.", locked: true, draft: "Ready?", presses: 1)
    }

    func testOverlapChecksOnlyNewAudioAndNeverRetriesTheSharedPart() async throws {
        try await check(.overlap, first: "План. Отправь.", file: true, speech: true, draft: "План. Отправь.", presses: 0)
        try await check(.overlap, first: "Draft. Send it.", file: true, locked: true, speech: nil,
                        draft: "Draft. Send it.", presses: 0)
        try await check(.overlap, first: "Ready? Send it.", file: true, locked: true, draft: "Ready?", presses: 1)
    }

    /// The cut lies between "send" and "it". The later reading goes back over the
    /// same sound and misses the word that forbids it.
    func testAWordTheLaterReadingMissesInTheSharedSoundStillForbidsReturn() async throws {
        func words(_ said: [(String, Double)]) -> [ASRResult.Word] {
            said.map { .init(text: $0.0, start: $0.1 - 4.76, end: $0.1 + 0.3 - 4.76) }
        }
        try await check(.overlap, first: "Draft. Don't send", retry: "Draft. Send it.", file: true,
                        retryWords: words([("Draft.", 10.8), ("Send", 11.6), ("it.", 12.1)]),
                        draft: "Draft. Send it.", presses: 0)
        try await check(.overlap, first: "План. Не отправь", retry: "План. Отправь.", file: true, locked: true,
                        sharedOnly: true, retryWords: words([("План.", 10.8), ("Отправь.", 11.6)]),
                        draft: "План. Отправь.", presses: 0)
        // Here the word lies free before one that reaches over the cut, so it stays.
        try await check(.overlap, first: "План. Не", retry: "План. Отправь.", file: true, locked: true,
                        retryWords: words([("План.", 10.8), ("Отправь.", 12.1)]),
                        draft: "План. Не Отправь.", presses: 0)
        try await check(.overlap, first: "How do I send", retry: "How do I. Send it.", file: true,
                        retryWords: words([("How", 10.8), ("do", 11.2), ("I.", 11.6), ("Send", 12.0), ("it.", 12.4)]),
                        draft: "How do I. Send it.", presses: 0)
        // Both heard the same words, and one of them another spelling before.
        try await check(.overlap, first: "Drafts. Send", retry: "Draft. Send it.", file: true,
                        retryWords: words([("Draft.", 10.8), ("Send", 11.2), ("it.", 12.1)]),
                        draft: "Drafts.", presses: 1)
        // The first one ended with the draft and could not know that it was a sentence.
        try await check(.overlap, first: "Order ready", retry: "Order ready. Send it.", file: true,
                        retryWords: words([("Order", 10.8), ("ready.", 11.2), ("Send", 11.8), ("it.", 12.1)]),
                        draft: "Order ready.", presses: 1)
    }

    /// And the other way round: the earlier reading missed it.
    func testAWordTheEarlierReadingMissesInTheSharedSoundStillForbidsReturn() async throws {
        func words(_ said: [(String, Double)], from start: Double = 0) -> [ASRResult.Word] {
            said.map { .init(text: $0.0, start: $0.1 - start, end: $0.1 + 0.3 - start) }
        }
        try await check(.overlap, first: "Draft. Send", retry: "Don't send it.", file: true,
                        firstWords: words([("Draft.", 10.8), ("Send", 11.6)]),
                        retryWords: words([("Don't", 11.2), ("send", 11.6), ("it.", 12.1)], from: 4.76),
                        draft: "Draft. Send it.", presses: 0)
        try await check(.overlap, first: "План. Отправь", retry: "Не отправь это.", file: true, locked: true,
                        firstWords: words([("План.", 10.8), ("Отправь", 11.6)]),
                        retryWords: words([("Не", 11.2), ("отправь", 11.6), ("это.", 12.1)], from: 4.76),
                        draft: "План. Отправь это.", presses: 0)
        // It begins with the command, a little later than the earlier one heard it.
        try await check(.overlap, first: "Draft. Send", retry: "Send it.", file: true,
                        firstWords: words([("Draft.", 10.8), ("Send", 11.6)]),
                        retryWords: words([("Send", 11.65), ("it.", 12.1)], from: 4.76),
                        draft: "Draft.", presses: 1)
    }

    func testHearingOnlyTheOldCommandInTheOverlapDoesNotConfirmNewAudio() async throws {
        try await check(.overlap, first: "Draft. Send it.", retry: "Draft. Send it.", file: true, speech: true,
                        sharedOnly: true, draft: "Draft. Send it.", presses: 0)
        try await check(.overlap, first: "План. Отправь.", retry: "План. Отправь.", file: true, locked: true,
                        speech: nil, sharedOnly: true, draft: "План. Отправь.", presses: 0)
        try await check(.overlap, first: "Draft. Send it.", retry: "Draft. Send it.", file: true,
                        sharedOnly: true, draft: "Draft.", presses: 1)
        try await check(.overlap, first: "Ready?", retry: "Send it.", file: true, locked: true,
                        speech: true, draft: "Ready?", presses: 1)
    }
}

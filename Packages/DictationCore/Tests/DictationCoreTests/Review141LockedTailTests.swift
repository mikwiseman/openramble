import XCTest
@testable import DictationCore

@MainActor
final class Review141LockedTailTests: XCTestCase {
    private actor Capture: AudioCapturing {
        private var sink: (@Sendable ([Float]) -> Void)?
        private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        private let fileBacked: Bool
        let samples: [Float]
        private let leadCount: Int
        private var duration: TimeInterval { Double(samples.count) / 16_000 }

        init(fileBacked: Bool, withLead: Bool) {
            self.fileBacked = fileBacked
            leadCount = withLead ? 14 * 16_000 : 0
            samples = [Float](repeating: 0.2, count: leadCount)
                + [Float](repeating: 0.3, count: 15 * 16_000)
                + [Float](repeating: 0.1, count: 16_000)
        }
        func setSegmentSink(_ sink: (@Sendable ([Float]) -> Void)?) { self.sink = sink }
        func startRecording() async throws -> URL {
            if leadCount > 0 { sink?(Array(samples.prefix(leadCount))) }
            sink?(Array(samples.dropFirst(leadCount).prefix(15 * 16_000)))
            return file
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, duration) }
        func takeBufferedSamples() async -> [Float]? { fileBacked ? nil : samples }
        func freezeRecording() async throws -> CapturedRecording {
            .init(url: file, duration: duration, samples: fileBacked ? nil : samples, consumedSampleCount: leadCount + 15 * 16_000)
        }
        func abortRecording() async {}
    }

    private func delivered(
        _ decision: VoiceLockWordFilterResult,
        fileBacked: Bool,
        piece: String = "ship tomorrow",
        lead: String = "",
        retry: String = "",
        conditioned: Bool = true,
        hasSpeechAfter: (@Sendable (Int, [Float]) async throws -> Bool?)? = nil
    ) async throws -> (texts: [String], presses: Int) {
        let capture = Capture(fileBacked: fileBacked, withLead: !lead.isEmpty), inserter = FakeInserter()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { chunk in
                let text: String
                switch chunk.count {
                case 14 * 16_000: text = lead
                case 15 * 16_000: text = piece
                case 16 * 16_000: text = retry
                default: throw ASREngineError.cancelled
                }
                let words = text.split(separator: " ").enumerated().map { index, token in
                    let start = 1 + 0.5 * Double(index)
                    return ASRResult.Word(text: String(token), start: start, end: start + 0.4)
                }
                return ASRResult(
                    text: text, words: words, audioDuration: Double(chunk.count) / 16_000, processingDuration: 0,
                    usedSpeakerConditioning: conditioned
                )
            },
            readSamples: { _ in capture.samples },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) },
            hasSpeechAfter: hasSpeechAfter
        )
        if conditioned {
            controller.filterVoiceLockWords = { words, sound in
                let segment = await sound()
                XCTAssertEqual(segment?.count, 15 * 16_000)
                XCTAssertEqual(segment?.last, 0.3)
                XCTAssertEqual(words.map(\.text).joined(separator: " "), piece)
                return decision
            }
        }
        if !retry.isEmpty {
            controller.onTakeFinished = { _, _, _, leftOutByLock, _ in
                XCTAssertEqual(leftOutByLock, conditioned, "A revision alone isn't a speaker cut")
                return true
            }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .idle)
        let texts = await inserter.insertedTexts
        return (texts, await inserter.returnPresses)
    }

    func testBlankRetryCanKeepTheOwnersVerifiedWords() async throws {
        for fileBacked in [false, true] {
            let all = try await delivered(.passThrough(.speakerMatched), fileBacked: fileBacked)
            XCTAssertEqual(all.texts, ["Ship tomorrow"])
            let part = try await delivered(.keepSubset(keptIndices: [0]), fileBacked: fileBacked)
            XCTAssertEqual(part.texts, ["Ship"])
        }
    }

    func testACutDuringBlankRetryCannotAuthorizeReturn() async throws {
        for file in [false, true] {
            for (piece, kept, draft) in [
                ("Order ready. Don't send it.", [0, 1, 3, 4], "Order ready. send it."),
                ("Заказ готов. Не отправь.", [0, 1, 3], "Заказ готов. отправь."),
                ("Yes? Send it now?", [0, 1, 2], "Yes? Send it"),
                ("План готов? Отправить сейчас?", [0, 1, 2], "План готов? Отправить"),
            ] {
                let result = try await delivered(.keepSubset(keptIndices: kept), fileBacked: file, piece: piece)
                XCTAssertEqual(result.presses, 0, piece)
                XCTAssertEqual(result.texts, [draft], piece)
            }
            let intact = try await delivered(.passThrough(.speakerMatched), fileBacked: file, piece: "Yes? Send it.")
            XCTAssertEqual(intact.presses, 1)
            XCTAssertEqual(intact.texts, ["Yes?"])
        }
    }

    func testRestoredCommandNeedsSilenceInTheUnrecognizedLastSecond() async throws {
        // The last second is too short to decode on its own. A blank
        // combined retry restores all 15 seconds of the earlier piece.
        // Verifying that piece says nothing about a later retraction.
        let cases: [(piece: String, speech: Bool?, draft: String, presses: Int)] = [
            ("Draft. Send it.", true, "Draft. Send it.", 0),
            ("План. Отправь.", true, "План. Отправь.", 0),
            ("Draft. Send it.", nil, "Draft. Send it.", 0),
            ("План. Отправь.", false, "План.", 1),
        ]
        for file in [false, true] {
            for conditioned in [false, true] {
                for (piece, speech, draft, presses) in cases {
                    let result = try await delivered(
                        .passThrough(.speakerMatched), fileBacked: file,
                        piece: piece, conditioned: conditioned,
                        hasSpeechAfter: { cut, window in
                            XCTAssertEqual(cut, 32_000)
                            XCTAssertEqual(window.count - cut, 16_000)
                            XCTAssertEqual(window.first, 0.3)
                            XCTAssertEqual(window.dropFirst(cut).first, 0.1)
                            return speech
                        }
                    )
                    let scene = "\(piece) speech \(String(describing: speech)), file \(file), conditioned \(conditioned)"
                    XCTAssertEqual(result.presses, presses, scene)
                    XCTAssertEqual(result.texts, [draft], scene)
                }
            }
        }
    }

    func testANonemptyRetryCannotTurnChangedWordsIntoReturn() async throws {
        // The retry owns the text either way. Only the keypress needs the
        // earlier words intact. An actual continuation can add a command.
        let cases: [(first: String, retry: String, draft: String, presses: Int)] = [
            ("Order ready. Don't send it.", "Order ready. Send it.", "Order ready. Send it.", 0),
            ("План. Не отправь.", "План. Отправь.", "План. Отправь.", 0),
            ("Ready? Send it now?", "Ready? Send it.", "Ready? Send it.", 0),
            ("План. Отправить?", "План. Отправить.", "План. Отправить.", 0),
            ("Plan", "Planet. Press enter.", "Planet. Press enter.", 0),
            ("Ready? Send it.", "Ready? Send it?", "Ready? Send it?", 0),
            ("Order ready send it.", "Order ready. Send it.", "Order ready. Send it.", 0),
            ("Ready?", "Ready? Send it.", "Ready?", 1),
            ("order is ready", "Order is ready. Send it.", "Order is ready.", 1),
            ("План. Отправь", "План. Отправь!", "План.", 1),
            ("План. Отправь.", "План. Отправь.", "План.", 1),
        ]
        for file in [false, true] {
            for conditioned in [false, true] {
                for (first, retry, draft, presses) in cases {
                    let result = try await delivered(.passThrough(.speakerMatched), fileBacked: file,
                                                     piece: first, retry: retry, conditioned: conditioned)
                    let scene = "\(first) → \(retry), file \(file), conditioned \(conditioned)"
                    XCTAssertEqual(result.presses, presses, scene)
                    XCTAssertEqual(result.texts, [draft], scene)
                }
            }
        }
    }

    func testARejectedFinalPieceCannotSubmitAnEarlierSentence() async throws {
        for file in [false, true] {
            for (lead, piece) in [("Draft. Send it.", "Hold on."), ("План. Отправь.", "Подожди.")] {
                for answer: VoiceLockWordFilterResult in [.suppressAll(score: 0), .unavailable] {
                    let result = try await delivered(answer, fileBacked: file, piece: piece, lead: lead)
                    XCTAssertEqual(result.presses, 0, lead)
                    XCTAssertEqual(result.texts, [lead], lead)
                }
            }
        }
    }

    func testBlankRetryStillRejectsStrangersAndMissingProof() async throws {
        for answer: VoiceLockWordFilterResult in [.suppressAll(score: 0), .unavailable, .passThrough(.tooQuiet)] {
            let words = try await delivered(answer, fileBacked: false)
            XCTAssertTrue(words.texts.isEmpty)
        }
    }
}

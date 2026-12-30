import Foundation
import XCTest
@testable import DictationCore

/// Shrunk regression tests for TakeFuzzer repairs (in/FOUND.md).
@MainActor
final class FuzzRepairTests: XCTestCase {
    // Seed: 2282 | Law: L2_agreedWordAppearsOnce | Cause: MIXED_EAR_WORD_LOSS_OR_CORRUPTION (MixedEar.swift:175-199)
    func testFuzzMixedEarWordLossOrCorruptionSeed2282() async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 72301))
        let firstWords: [ASRResult.Word] = [
            .init(text: "привези", start: 0.00, end: 0.30, confidence: 0.95),
            .init(text: "пару", start: 0.40, end: 0.70, confidence: 0.95),
            .init(text: "коробок", start: 0.80, end: 1.10, confidence: 0.95),
            .init(text: "сегодня", start: 1.20, end: 1.50, confidence: 0.95),
            .init(text: "bring", start: 1.60, end: 1.90, confidence: 0.95),
            .init(text: "narrow", start: 2.00, end: 2.30, confidence: 0.95),
            .init(text: "report", start: 2.40, end: 2.70, confidence: 0.95),
            .init(text: "for", start: 2.80, end: 3.10, confidence: 0.95)
        ]
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "привези пару коробок сегодня bring narrow report for", words: firstWords, audioDuration: 4.52, processingDuration: 0.001, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in "Bring report for." }, .russian: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .milliseconds(5000) }
            let secondWords: [ASRResult.Word] = [
                .init(text: "привези", start: 0.12, end: 0.37, confidence: 0.92),
                .init(text: "пару", start: 0.50, end: 0.81, confidence: 0.92),
                .init(text: "коробок", start: 0.91, end: 1.16, confidence: 0.92),
                .init(text: "сегодня", start: 1.50, end: 1.77, confidence: 0.92),
                .init(text: "bring", start: 2.08, end: 2.40, confidence: 0.92),
                .init(text: "narrow", start: 2.54, end: 2.87, confidence: 0.92),
                .init(text: "for", start: 3.45, end: 3.73, confidence: 0.92)
            ]
            let lockRows: [Float] = ([(1, [0.02, 0.02, -0.5, 0.0]), (4, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (14, [0.7, 0.7, 0.2, 1.0]), (5, [0.02, 0.02, -0.5, 0.0]), (11, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (5, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (4, [0.7, 0.7, 0.2, 1.0]), (10, [0.02, 0.02, -0.5, 0.0])] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
            source.leading = LeadingEarSource(
                voice: { _ in .init(mark: [1], lock: lockRows) },
                read: { _, pieces, _ in pieces.map { piece in secondWords.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) } } }
            )
            return source
        }
        var saved: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        controller.stop()
        for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(saved, pasted)
        let tokens = pasted.joined().lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "-" }.map(String.init)
        XCTAssertTrue(tokens.contains("narrow"), "missing agreed word 'narrow': \(pasted)")
    }

    // Seed: 5708 | Law: L2_agreedWordAppearsOnce | Cause: MIXED_EAR_DUPLICATION (MixedEar.swift:145-210)
    func testFuzzMixedEarDuplicationSeed5708() async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 109951))
        let firstWords: [ASRResult.Word] = [
            .init(text: "оставь", start: 0.18, end: 0.48, confidence: 0.95),
            .init(text: "не", start: 0.56, end: 0.88, confidence: 0.95),
            .init(text: "бланк", start: 0.94, end: 1.20, confidence: 0.95),
            .init(text: "Марен", start: 1.37, end: 1.65, confidence: 0.95),
            .init(text: "сегодня", start: 1.75, end: 2.02, confidence: 0.95),
            .init(text: "call", start: 2.59, end: 2.89, confidence: 0.95),
            .init(text: "early", start: 3.01, end: 3.34, confidence: 0.95),
            .init(text: "printer", start: 3.44, end: 3.74, confidence: 0.95),
            .init(text: "after", start: 3.90, end: 4.17, confidence: 0.95),
            .init(text: "folder", start: 4.31, end: 4.59, confidence: 0.95),
            .init(text: "держи", start: 4.95, end: 5.27, confidence: 0.95),
            .init(text: "синий", start: 5.41, end: 5.69, confidence: 0.95),
            .init(text: "8519", start: 5.79, end: 6.12, confidence: 0.95)
        ]
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "оставь не бланк Марен сегодня call early printer after folder держи синий 8519", words: firstWords, audioDuration: 6.87, processingDuration: 0.001, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .milliseconds(5000) }
            let secondWords: [ASRResult.Word] = [
                .init(text: "оставь", start: 0.18, end: 0.48, confidence: 0.92),
                .init(text: "не", start: 0.56, end: 0.88, confidence: 0.92),
                .init(text: "бланк", start: 1.02, end: 1.29, confidence: 0.92),
                .init(text: "Марен", start: 1.58, end: 1.85, confidence: 0.92),
                .init(text: "сегодня", start: 1.87, end: 2.13, confidence: 0.92),
                .init(text: "early", start: 3.01, end: 3.27, confidence: 0.92),
                .init(text: "printer", start: 3.28, end: 3.59, confidence: 0.92),
                .init(text: "after", start: 3.90, end: 4.17, confidence: 0.92),
                .init(text: "folder", start: 4.87, end: 4.94, confidence: 0.92),
                .init(text: "держи", start: 4.95, end: 5.27, confidence: 0.92),
                .init(text: "8519", start: 5.79, end: 6.12, confidence: 0.92)
            ]
            let lockRows: [Float] = ([(2, [0.02, 0.02, -0.5, 0.0]), (14, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (9, [0.7, 0.7, 0.2, 1.0]), (6, [0.02, 0.02, -0.5, 0.0]), (15, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (10, [0.7, 0.7, 0.2, 1.0]), (3, [0.02, 0.02, -0.5, 0.0]), (5, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (10, [0.7, 0.7, 0.2, 1.0]), (9, [0.02, 0.02, -0.5, 0.0])] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
            source.leading = LeadingEarSource(
                voice: { _ in .init(mark: [1], lock: lockRows) },
                read: { _, pieces, _ in pieces.map { piece in secondWords.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) } } }
            )
            return source
        }
        var saved: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        controller.stop()
        for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(saved, pasted)
        let tokens = pasted.joined().lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "+" && $0 != "-" }.map(String.init)
        XCTAssertLessThanOrEqual(tokens.filter { $0 == "folder" }.count, 1, "duplicated token 'folder': \(pasted)")
    }

    /// Seed 13813. A year can already be present in a helper’s words.
    func testMixedSpokenYearIsKeptOnce() async {
        let result = await TakeRunner.run(TakeGenerator.generate(seed: 13_813))
        XCTAssertEqual(result.pastedText.components(separatedBy: "1998").count - 1, 1)
        XCTAssertEqual(result.pastedText, result.historyText)
    }

    // Seed: 669 | Law: L1_refusedStrangerNeverLeaks | Cause: D1_ENGLISH_GAP_SHORTENED_BY_NUMBERS (LeadingEnglish.swift:152-158, 369-428)
    func testFuzzD1EnglishGapShortenedByNumbersSeed669() async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 71082))
        let firstWords: [ASRResult.Word] = [
            .init(text: "please", start: 0.00, end: 0.30, confidence: 0.95),
            .init(text: "use", start: 0.40, end: 0.70, confidence: 0.95),
            .init(text: "4831", start: 0.80, end: 1.10, confidence: 0.95),
            .init(text: "today", start: 1.20, end: 1.50, confidence: 0.95)
        ]
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "please use 4831 today", words: firstWords, audioDuration: 4.44, processingDuration: 0.001, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .milliseconds(5000) }
            var leadingEnglish = LeadingEnglishSource { _, _ in "Delete 9999 vector please use only 483148314 today." }
            leadingEnglish.patience = .seconds(5)
            source.leadingEnglish = leadingEnglish
            return source
        }
        var saved: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<800 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        controller.stop()
        for _ in 0..<1500 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(saved, pasted)
        XCTAssertFalse(pasted.joined().lowercased().contains("delete"), "refused stranger leaked: \(pasted)")
        XCTAssertFalse(saved.joined().lowercased().contains("delete"), "refused stranger leaked to History: \(saved)")
    }

    // Seed: 619 | Law: L1_refusedStrangerNeverLeaks | Cause: CAMERA_TAUGHT_ENGLISH_STRANGER_LEAK (LeadingEnglishSource.swift:128-156, LeadingEnglish.swift:37)
    func testFuzzCameraTaughtEnglishStrangerLeakSeed619() async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 35200))
        let firstWords: [ASRResult.Word] = [
            .init(text: "call", start: 0.00, end: 0.30, confidence: 0.95),
            .init(text: "small", start: 0.40, end: 0.70, confidence: 0.95),
            .init(text: "ticket.", start: 0.80, end: 1.10, confidence: 0.95),
            .init(text: "front", start: 1.20, end: 1.50, confidence: 0.95)
        ]
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "call small ticket. front", words: firstWords, audioDuration: 2.20, processingDuration: 0.001, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .milliseconds(5000) }
            let lockRows: [Float] = ([(15, [0.7, 0.7, 0.2, 1.0]), (14, [0.02, 0.02, -0.5, 0.0]), (4, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (4, [0.7, 0.7, 0.2, 1.0]), (4, [0.02, 0.02, -0.5, 0.0]), (5, [0.02, 0.02, 0.2, 1.0]), (7, [0.02, 0.02, -0.5, 0.0])] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
            var leadingEnglish = LeadingEnglishSource(voice: { _ in .init(mark: [1], lock: lockRows) }, hearAhead: { _, _ in }) { _, _, person in
                person == nil ? "call small ticket. front tomorrow 9999" : "call small ticket. front tomorrow"
            }
            leadingEnglish.patience = .seconds(5)
            source.leadingEnglish = leadingEnglish
            return source
        }
        var saved: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<800 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        controller.stop()
        for _ in 0..<1500 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(saved, pasted)
        XCTAssertTrue(pasted.joined().lowercased().contains("tomorrow"), "owner word 'tomorrow' lost: \(pasted)")
        XCTAssertFalse(pasted.joined().lowercased().contains("9999"), "refused stranger leaked: \(pasted)")
        XCTAssertFalse(saved.joined().lowercased().contains("9999"), "refused stranger leaked to History: \(saved)")
    }

    // Seed: 739 | Law: L1_refusedStrangerNeverLeaks | Cause: RU_LEADING_HOLE_OR_FILL_STRANGER_LEAK (DictationController+SecondEar.swift:410-414)
    func testFuzzRuLeadingHoleOrFillStrangerLeakSeed739() async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 38104))
        let firstWords: [ASRResult.Word] = [
            .init(text: "сбрось", start: 0.00, end: 0.30, confidence: 0.95),
            .init(text: "переведи", start: 0.40, end: 0.70, confidence: 0.95)
        ]
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "сбрось переведи", words: firstWords, audioDuration: 2.38, processingDuration: 0.001, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .milliseconds(5000) }
            let lockRows: [Float] = ([(2, [0.02, 0.02, -0.5, 0.0]), (4, [0.02, 0.02, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (4, [0.02, 0.02, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (4, [0.02, 0.02, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (5, [0.02, 0.02, 0.2, 1.0]), (8, [0.02, 0.02, -0.5, 0.0])] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
            source.leading = LeadingEarSource(
                voice: { _ in .init(mark: [1], lock: lockRows) },
                read: { _, _, _ in nil }
            )
            return source
        }
        var saved: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        controller.stop()
        for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(saved.joined(), pasted.joined())
        XCTAssertFalse(pasted.joined().lowercased().contains("сбрось"), "refused stranger leaked: \(pasted)")
        XCTAssertFalse(saved.joined().lowercased().contains("сбрось"), "refused stranger leaked to History: \(saved)")
    }

    // Seed: 19692 | Law: L4_noSpuriousDuplication | Cause: D4_TIMED_NUMBER_DUPLICATED_OR_MOVED (LeadingEar.swift:267-315, WholeNumbers.swift:58-97)
    func testFuzzD4TimedNumberDuplicatedOrMovedSeed19692() async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 53175))
        let firstWords: [ASRResult.Word] = [
            .init(text: "передай", start: 0.00, end: 0.30, confidence: 0.95),
            .init(text: "три", start: 0.40, end: 0.70, confidence: 0.95),
            .init(text: "один", start: 0.80, end: 1.10, confidence: 0.95),
            .init(text: "три", start: 1.20, end: 1.50, confidence: 0.95),
            .init(text: "один", start: 1.60, end: 1.90, confidence: 0.95),
            .init(text: "3131", start: 2.00, end: 2.30, confidence: 0.95),
            .init(text: "под", start: 2.40, end: 2.70, confidence: 0.95)
        ]
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "передай три один три один 3131 под", words: firstWords, audioDuration: 3.32, processingDuration: 0.001, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .milliseconds(5000) }
            let secondWords: [ASRResult.Word] = [
                .init(text: "передай", start: 0.00, end: 0.30, confidence: 0.92),
                .init(text: "3131", start: 1.55, end: 1.85, confidence: 0.92),
                .init(text: "не", start: 1.90, end: 2.10, confidence: 0.92),
                .init(text: "3134", start: 2.15, end: 2.40, confidence: 0.92),
                .init(text: "под", start: 2.45, end: 2.70, confidence: 0.92)
            ]
            let lockRows: [Float] = ([(42, [0.7, 0.7, 0.2, 1.0])] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
            source.leading = LeadingEarSource(
                voice: { _ in .init(mark: [1], lock: lockRows) },
                read: { _, pieces, _ in pieces.map { piece in secondWords.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) } } }
            )
            return source
        }
        var saved: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<800 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        controller.stop()
        for _ in 0..<1500 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(saved, pasted)
        XCTAssertFalse(pasted.joined().lowercased().contains("3131 3131"), "spurious consecutive duplicate '3131 3131': \(pasted)")
    }

    /// The helper heard the joining word. The first reader got the digits.
    /// Check the digit on each side, even if both codes are identical.
    func testTwoCodesRemainSeparatedAtTheirOwnPositions() async {
        let cases: [(UInt64, String)] = [
            (8_867, "1234 не 5678"), (12_336, "5678 или 5678"), (19_692, "3131 не 3131")
        ]
        for (seed, expected) in cases {
            let result = await TakeRunner.run(TakeGenerator.generate(seed: seed))
            XCTAssertTrue(result.pastedText.contains(expected), result.pastedText)
            XCTAssertEqual(result.historyText, result.pastedText)
        }
    }

    /// Seed 10414. A missed word lands on the start of the one after it.
    func testARecoveredWordStaysBeforeItsFollowingAnchor() async {
        let result = await TakeRunner.run(TakeGenerator.generate(seed: 10_414))
        XCTAssertTrue(result.pastedText.contains("обеда сегодня"), result.pastedText)
        XCTAssertEqual(result.historyText, result.pastedText)
    }

    // Seed: 958 | Law: L8_wordOrderMatchesTimes | Cause: D4_RUSSIAN_WORD_TIME_INVERSION (LeadingEar.swift:300-315)
    func testFuzzD4RussianWordTimeInversionSeed958() async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 35200))
        let firstWords: [ASRResult.Word] = [
            .init(text: "первый", start: 0.54, end: 0.80, confidence: 0.95),
            .init(text: "пять", start: 0.89, end: 0.95, confidence: 0.95)
        ]
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: "первый пять", words: firstWords, audioDuration: 2.20, processingDuration: 0.001, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .milliseconds(5000) }
            let secondWords: [ASRResult.Word] = [
                .init(text: "первый", start: 0.95, end: 1.20, confidence: 0.92),
                .init(text: "5678", start: 1.22, end: 1.47, confidence: 0.92)
            ]
            let lockRows: [Float] = ([(1, [0.02, 0.02, -0.5, 0.0]), (9, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (19, [0.7, 0.7, 0.2, 1.0]), (1, [0.02, 0.02, -0.5, 0.0]), (5, [0.7, 0.7, 0.2, 1.0]), (9, [0.02, 0.02, -0.5, 0.0])] as [(Int, [Float])]).flatMap { n, r in Array(repeating: r, count: n).flatMap { $0 } }
            source.leading = LeadingEarSource(
                voice: { _ in .init(mark: [1], lock: lockRows) },
                read: { _, pieces, _ in pieces.map { piece in secondWords.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) } } }
            )
            return source
        }
        var saved: [String] = []
        controller.onTakeFinished = { text, _, _, _, _ in saved.append(text); return true }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        controller.stop()
        for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        let pasted = await paste.insertedTexts
        XCTAssertEqual(saved, pasted)
        let outWords = controller.lastTakeWords
        for i in 1..<outWords.count {
            XCTAssertLessThanOrEqual(
                outWords[i - 1].start, outWords[i].start + 0.05,
                "output word times went backwards: \(outWords[i - 1].text)@\(outWords[i - 1].start)s before \(outWords[i].text)@\(outWords[i].start)s"
            )
        }
    }

    /// The original seed contains all four digits, unlike the shorter
    /// timing example. A repeated leading digit makes it a different code.
    func testAnOrdinalDoesNotSplitTheFollowingCode() async {
        let spec = TakeGenerator.generate(seed: 958)
        let result = await TakeRunner.run(spec)
        XCTAssertTrue(result.pastedText.contains("первый 5678"), result.pastedText)
        XCTAssertEqual(result.historyText, result.pastedText)
    }

    /// The helper can finish a phone just beyond our current cut.
    func testKeepACompletePhoneNearTheNextPiece() async {
        let result = await TakeRunner.run(TakeGenerator.generate(seed: 30_580))
        XCTAssertTrue(result.pastedText.contains("294-0044"), result.pastedText)
        XCTAssertEqual(result.historyText, result.pastedText)
    }

    /// Two separate codes do not make a third number where they meet.
    func testDoNotBorrowTheJoinOfTwoCodesForAnotherVoice() async {
        let result = await TakeRunner.run(TakeGenerator.generate(seed: 90_862))
        XCTAssertTrue(result.pastedText.contains("8519 not 9274"), result.pastedText)
        XCTAssertFalse(result.pastedText.contains("99"), result.pastedText)
        XCTAssertEqual(result.historyText, result.pastedText)
    }

    func testAnInternationalPhoneHeardBeforeItsPieceAppearsJustOnce() async {
        for seed: UInt64 in [14910, 23563, 63148, 96420] {
            let take = TakeGenerator.generate(seed: seed)
            let result = await TakeRunner.run(take)
            let expected = take.truth.ownerWords.filter { $0.kind == .phone }
                .map { $0.text.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?")) }
            XCTAssertEqual(expected.count, 1)
            for number in expected {
                XCTAssertEqual(result.pastedText.components(separatedBy: number).count, 2, "seed \(seed) \(result.pastedText)")
            }
            XCTAssertEqual(result.historyText, result.pastedText)
        }
    }
}

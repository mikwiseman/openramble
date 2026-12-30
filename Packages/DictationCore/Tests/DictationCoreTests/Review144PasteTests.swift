import Foundation
import XCTest
@testable import DictationCore

/// End-to-end comparison with generated constant arrays, scripted recognition
/// and the regular controller, text pipeline, fake inserter and History callback.
@MainActor
final class Review144PasteTests: XCTestCase {
    private typealias Word = ASRResult.Word

    private func w(_ token: String, _ start: Double, _ end: Double) -> Word {
        .init(text: token, start: start, end: end, confidence: 0.95)
    }

    private func say(_ text: String) -> [Word] {
        text.split(separator: " ").enumerated().map { i, token in
            let t = Double(i) * 0.4
            return w(String(token), t, t + 0.3)
        }
    }

    private func check(
        _ first: [Word], second: [Word] = [], english: String? = nil,
        ownerRows: Int = 100, expected: String, forbidden: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: 96_000))
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: first.map(\.text).joined(separator: " "), words: first, audioDuration: 6,
                          processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        let heard = MeasurementBox<Bool>()
        controller.secondEar = {
            let lang: SecondEar.Language = english == nil ? .russian : .english
            var source = SecondEarSource(taught: [], readers: [lang: { _, _ in nil }], isEnglish: { _ in true })
            if let english {
                source.leadingEnglish = LeadingEnglishSource { _, _ in
                    heard.set(true)
                    return english
                }
            } else {
                source.leading = LeadingEarSource(
                    voice: { _ in
                        let lock = (0..<75).flatMap { index -> [Float] in
                            let score: Float = index < ownerRows ? 0.7 : 0.01
                            return [score, score, -0.5, 1]
                        }
                        return .init(mark: [1], lock: lock)
                    },
                    read: { _, pieces, _ in
                        heard.set(true)
                        return pieces.map { piece in
                            second.filter { piece.contains(Int(($0.start + $0.end) * 8_000)) }
                        }
                    }
                )
            }
            return source
        }
        var saved = [String]()
        controller.onTakeFinished = { text, _, _, _, _ in
            saved.append(text)
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .listening)
        controller.stop()
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
        let out = await paste.insertedTexts
        XCTAssertEqual(heard.get(), true, "reader not called", file: file, line: line)
        XCTAssertEqual(saved, out, file: file, line: line)
        let text = out.joined().lowercased()
        XCTAssertTrue(text.contains(expected), "paste + History \(out)", file: file, line: line)
        if let forbidden {
            XCTAssertFalse(text.contains(forbidden), "paste + History \(out)", file: file, line: line)
        }
    }

    func testNoCommonWords() async throws {
        try await check([w("пароль", 1.3, 1.55), w("9274", 1.6, 2.3)], second: [w("готово", 0.1, 0.5)],
                        ownerRows: 13, expected: "готово", forbidden: "9274")
    }

    func testNoLiteralFiguresOrCodesAtAll() async throws {
        try await check(say("сделай один в один пожалуйста"), second: say("сделай точь в точь пожалуйста"),
                        expected: "точь", forbidden: "один")
    }

    func testNoUnnecessaryChangeOfEnglishYear() async throws {
        try await check(say("we opened the store in 2024 last winter"),
                        english: "We opened the store in twenty twenty four last winter.",
                        expected: "2024")
    }

    func testSimpleRereadRetainsQuantityWords() async throws {
        try await check(say("we need 2 or 3 people today"),
                        english: "We need two or three people today.", expected: "two or three")
    }

    func testFirstHasFourSecondRepeatsPastDouble() async throws {
        try await check(say("please type the code 3131 in the box"),
                        english: "Please type the code 313131313 in the box.", expected: "3131 in")
    }
}

import Foundation
import XCTest
@testable import DictationCore

/// Natural English 30 s writer boundary. No forced cut or special sentence flag.
/// All numbers, words and waveforms are invented.
@MainActor
final class Review144CutTests: XCTestCase {
    private let beginning = ["sheets", "cards", "rolls", "boxes", "strips", "stacks", "cubes"].flatMap { noun in
        ["blue", "red", "thick", "thin", "plain"].map { "\($0) \(noun)" }
    }.joined(separator: " ")

    private func write(
        _ left: String, _ right: String, as a: String, then b: String?,
        check wanted: String, avoid unwanted: String = "unwanted",
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let first = beginning + " " + left + " " + right
        let border = 70 + left.split(separator: " ").count
        let words = first.split(separator: " ").enumerated().map { index, w in
            let t = Double(index) * 0.4 + (index >= border ? 0.5 : 0)
            return ASRResult.Word(text: String(w), start: t, end: t + 0.3, confidence: 0.95)
        }
        let seconds = try XCTUnwrap(words.last).end + 0.3
        XCTAssertGreaterThan(seconds, 30)
        let top = beginning + " " + a
        var writer = LeadingEnglish(first: words, length: seconds)
        XCTAssertEqual(writer.piece()?.words, 0..<border)
        writer.take(top, isLocked: true)
        let tail = try XCTUnwrap(writer.piece())
        writer.take(b, isLocked: true)
        let text = try XCTUnwrap(writer.outcome()).text.lowercased()
        XCTAssertTrue(text.contains(wanted) && !text.contains(unwanted), "writer ...\(text.suffix(100))", file: file, line: line)
        let capture = FakeCapture(), paste = FakeInserter()
        await capture.setBufferedSamples([Float](repeating: 0.25, count: Int((seconds * 16_000).rounded())))
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in
                ASRResult(text: first, words: words, audioDuration: seconds,
                          processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: paste, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        let asked = MeasurementBox<Bool>()
        let end = words[tail.words].map(\.text).joined(separator: " ")
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            source.limit = { _ in .seconds(3) }
            source.leadingEnglish = LeadingEnglishSource { _, original in
                if original == end {
                    asked.set(true)
                    return b
                }
                return top
            }
            source.leadingEnglish?.patience = .seconds(3)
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
        XCTAssertEqual(saved, out, file: file, line: line)
        XCTAssertEqual(asked.get(), true, "second piece was not read", file: file, line: line)
        let written = out.joined().lowercased()
        XCTAssertTrue(written.contains(wanted) && !written.contains(unwanted),
                      "paste + History ...\(written.suffix(100))", file: file, line: line)
    }

    func testNilPiecePreservesOwnerWordsBesideExtension() async throws {
        try await write("and then", "call extension 1234", as: "and then", then: nil, check: "call extension 1234")
    }

    func testIndependentSpokenQuantitiesAtBoundary() async throws {
        try await write("pick one.", "2 or 3 people may enter the store today", as: "pick one.",
                        then: "Two or three people may enter the store today.", check: "two or three people")
    }

    func testHyphensDoNotMakeACodeEcho() async throws {
        try await write("use 294-0044", "never share it with anyone else in the office", as: "use two nine four zero zero.",
                        then: "Four four never share it with anyone else in the office.", check: "294-0044 never", avoid: "four four")
    }

    func testControlCodeWithoutHyphens() async throws {
        try await write("use 2940044", "never share it with anyone else in the office", as: "use two nine four zero zero.",
                        then: "Four four never share it with anyone else in the office.", check: "2940044 never", avoid: "four four")
    }
}

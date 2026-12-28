import XCTest
@testable import DictationCore

@MainActor
final class Review141RecoveryTests: XCTestCase {
    func testOrdinaryFallbackIsNotDisplacedByOnlyTheFirstThirtySecondsOfAWhisper() async {
        let sound = [Float](repeating: 0.01, count: 45 * 16_000)
        let voice = LeadingEarSource.Voice(
            mark: [], lock: [],
            whisperSteps: Array(repeating: WhisperMode.Step(
                spokenLong: 0.23, whisperedLong: 0.46, loudness: 0.9, isVoiced: true
            ), count: 8)
        )
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in voice }
        source.leading = LeadingEarSource(voice: { _ in voice }) { samples, pieces, _ in
            XCTAssertEqual(pieces.first?.lowerBound, 0)
            XCTAssertEqual(pieces.last?.upperBound, samples.count)
            XCTAssertTrue(pieces.allSatisfy { $0.count <= SecondEarSource.longestTake })
            for (left, right) in zip(pieces, pieces.dropFirst()) {
                XCTAssertEqual(left.upperBound, right.lowerBound)
                XCTAssertTrue(right.lowerBound.isMultiple(of: LeadingEarSource.step))
            }
            return pieces.map { part in
                let time = part.lowerBound == 0 ? 2.0 : 40.0
                return [.init(text: time == 2 ? "сначала" : "потом", start: time, end: time + 0.5, confidence: 1)]
            }
        }
        let recovered = await DictationController.whisperFromSilenceOrOrdinary(
            samples: sound, source: source,
            transcribeOrdinary: { _ in
                .init(text: "сначала потом", audioDuration: 45, processingDuration: 0, usedSpeakerConditioning: true)
            }
        )
        guard case let .helper(text, .russian, _) = recovered else { return XCTFail("Expected the taught reader") }
        XCTAssertEqual(text, "сначала потом")
    }
}

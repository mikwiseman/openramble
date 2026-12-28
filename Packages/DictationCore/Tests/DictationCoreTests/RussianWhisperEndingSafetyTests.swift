import Foundation
import XCTest
@testable import DictationCore

/// Fabricated rows, language and times. No ASR or enrollment.
final class RussianWhisperEndingSafetyTests: XCTestCase {
    private enum Case: Sendable, CaseIterable {
        case owner, bystanderAtStart, bystanderAtEnd, ownerOnlyWhileUnvoiced, silence
        case doubleBooked, missingWords, displaced, partialLock, zeroMark, mixed, returnKey
    }

    private func runTake(_ scene: Case) async -> SecondHearing.Outcome {
        let n = 45 * 16_000, rows = ((n - 400) / 160 + 8) / 8
        let prefix = "отправь проект сегодня утром"
        let ending = switch scene {
        case .returnKey: "на проверку отправить"
        case .mixed: "только after проверки"
        default: "только после проверки"
        }
        func words(_ text: String, at start: Double) -> [ASRResult.Word] {
            text.split(separator: " ").enumerated().map { i, word in
                let t = start + Double(i)
                return ASRResult.Word(text: String(word), start: t, end: t + 0.4, confidence: 0.98)
            }
        }
        let head = words(prefix, at: 1)
        let extra = scene == .bystanderAtStart ? words("чужое", at: 0.1) : []
        var tail = scene == .silence ? [] : words(ending, at: 39)
        if scene == .doubleBooked { tail.swapAt(0, 1) }
        let timed = extra + head + tail
        let text = timed.map(\.text).joined(separator: " ")
        let steps = (0..<rows).map { i -> WhisperMode.Step in
            let atEnd = i * 1_280 >= 29 * 16_000
            let split = atEnd && scene == .ownerOnlyWhileUnvoiced
            let voiced = split ? i.isMultiple(of: 2) : !(atEnd && scene == .silence)
            let stranger = (atEnd && scene == .bystanderAtEnd) || (split && voiced)
                || (scene == .bystanderAtStart && i < 10)
            return WhisperMode.Step(spokenLong: 0.08, whisperedLong: stranger ? 0.07 : 0.62,
                                    loudness: 0.5, isVoiced: voiced)
        }
        let lock: [Float] = steps.flatMap { [$0.whisperedLong, $0.whisperedLong, $0.loudness, $0.isVoiced ? 1 : 0] }
        let voice = LeadingEarSource.Voice(
            mark: [Float](repeating: scene == .zeroMark ? 0 : 0.0625, count: 256),
            lock: scene == .partialLock ? Array(lock.dropLast(4)) : lock, whisperSteps: steps
        )
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in
            XCTFail("Do not ask the room.")
            return nil
        }])
        source.whisperVoice = { _ in voice }
        source.leading = LeadingEarSource(voice: { _ in voice }, read: { _, pieces, _ in
            XCTAssertEqual(pieces.count, 2)
            return [head, []]
        })
        return await DictationController.hearAgain(SecondHearing(
            text: text, words: scene == .missingWords ? Array(timed.dropLast()) : timed,
            samples: [Float](repeating: 0, count: n), stretches: [TakeStretch(range: 0..<n, text: text)],
            early: nil, source: source, isLocked: true, pipeline: TextPipeline(allowPressReturnCommand: true),
            scorer: nil, displaced: scene == .displaced, cleaning: nil
        ))
    }

    func testVerifiedOwnerEndingStaysWithOriginalTimingsAndAnAnsweredReport() async {
        let outcome = await runTake(.owner)
        XCTAssertTrue(outcome.run.output.text.lowercased().contains("только после проверки"))
        XCTAssertNil(outcome.written)
        XCTAssertEqual(outcome.report?.whisper, .first)
        XCTAssertEqual(outcome.report?.answered, true)
        XCTAssertEqual(outcome.report?.changes, 0)
    }

    func testDoNotResurrectAnUnconfirmedFirstTranscript() async {
        for scene in Case.allCases where scene != .owner {
            let outcome = await runTake(scene)
            XCTAssertEqual(outcome.report?.whisper, .second, "\(scene)")
            XCTAssertEqual(outcome.written?.text, "отправь проект сегодня утром", "\(scene)")
            XCTAssertNil(outcome.run.output.command, "\(scene)")
        }
    }
}

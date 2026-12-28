import Foundation
import XCTest
@testable import DictationCore

/// Delivery controls for a conditioned reader that actually enforces the 35-second cap.
final class EnglishWhisperDeliverySafetyTests: XCTestCase {
    static let cap = 35 * 16_000
    enum Hazard: CaseIterable, Sendable {
        case date, bystander, mixed, interiorCommand, blank, missing, timeout, revoked, badRows, malformed
    }
    struct Probe: Sendable {
        let source: SecondEarSource
        let samples: [Float]
        let calls: MeasurementBox<[Int]>
        let current: MeasurementBox<Bool>
    }

    static func probe(_ count: Int, _ hazard: Hazard) -> Probe {
        let step = 1_280
        // Non-zero throughout. Both ends and each row carry independent markers.
        var samples = [Float](repeating: 0.001, count: count)
        samples[0] = 1
        samples[count - 1] = -1
        let mark = [Float](repeating: 0.0625, count: 256)
        let rows = ((count - 400) / 160 + 8) / 8
        let steps = (0..<rows).map { i -> WhisperMode.Step in
            // Only ONE wrong voiced row. A per-piece top quarter cannot detect it.
            let stranger = hazard == .bystander && i == 375
            let level: Float = hazard == .malformed && i == 375 ? .nan : (stranger ? 0.02 : 0.64)
            return .init(spokenLong: 0.1, whisperedLong: level, loudness: Float(i) / 2_048, isVoiced: true)
        }
        let lock = (0..<rows).flatMap { i -> [Float] in [0.1, 0.64, Float(i) / 2_048, 1] }
        let voice = LeadingEarSource.Voice(
            mark: mark, lock: hazard == .badRows ? Array(lock.dropLast(4)) : lock, whisperSteps: steps
        )
        let calls = MeasurementBox<[Int]>()
        let current = MeasurementBox<Bool>()
        current.set(true)
        let scope = TakeScope(end: .now + .seconds(20))
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in
            XCTFail("Never use an unconditioned reader.")
            return nil
        }], isEnglish: { _ in true })
        source.scope = scope
        source.whisperVoice = { _ in voice }
        source.leadingEnglish = LeadingEnglishSource(voice: { _ in
            XCTFail("Never look up a second profile.")
            return nil
        }, hearAhead: { _, _ in }, read: { slice, _, person in
            let previous = calls.get() ?? []
            let start = previous.reduce(0, +), end = start + slice.count
            calls.set(previous + [slice.count])
            guard slice.count <= cap else { return nil }
            guard case let .known(owner) = person else {
                XCTFail("Missing owner")
                return nil
            }
            XCTAssertEqual(owner.mark, mark)
            XCTAssertEqual(start % step, 0)
            XCTAssertEqual(slice.first, start == 0 ? Float(1) : Float(0.001))
            XCTAssertEqual(slice.last, end == count ? Float(-1) : Float(0.001))
            let lo = start / step, hi = min(rows, (end + step - 1) / step)
            guard lo < hi, 4 * hi <= voice.lock.count else { return nil }
            XCTAssertEqual(owner.lock, Array(voice.lock[4 * lo..<4 * hi]))
            XCTAssertEqual(owner.whisperSteps, Array(steps[lo..<hi]))
            if hazard == .timeout { scope.cap(at: .now) }
            if hazard == .revoked { current.set(false) }
            if start == 0 && end == count { return "Send the note only after Monday." }
            if start == 0 { return hazard == .interiorCommand ? "Send the note. Press enter." : "Send the note" }
            if end != count { return "to everyone" }
            switch hazard {
            case .blank: return ""
            case .missing: return nil
            case .mixed: return "только after Friday."
            case .bystander: return "please transfer it now."
            default: return "only after Friday."
            }
        })
        return Probe(source: source, samples: samples, calls: calls, current: current)
    }

    func testAChangedDayOrAddedAudienceCannotBecomeTheDelivery() async {
        let primary = "send the note only after Monday"
        let words = primary.split(separator: " ").enumerated().map { i, word in
            ASRResult.Word(text: String(word), start: Double(i), end: Double(i) + 0.4)
        }
        for hazard in [Hazard.date, .bystander, .interiorCommand] {
            let probe = Self.probe(60 * 16_000, hazard)
            let outcome = await DictationController.hearAgain(SecondHearing(
                text: primary, words: words, samples: probe.samples,
                stretches: [TakeStretch(range: probe.samples.indices, text: primary)],
                early: nil, source: probe.source, isLocked: true, pipeline: TextPipeline(allowPressReturnCommand: true),
                scorer: nil, displaced: false, cleaning: nil
            ))
            XCTAssertNil(outcome.written)
            XCTAssertNil(outcome.run.output.command)
            XCTAssertEqual(outcome.run.output.text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                           primary.lowercased())
        }
    }

    func testAChangedInstructionCannotFillABlankOrOverwriteHistory() async {
        for history in [false, true] {
            let probe = Self.probe(45 * 16_000, .date)
            if history {
                let text = await DictationController.taughtWhisper(in: probe.samples, by: probe.source, patience: .seconds(20))
                XCTAssertNil(text)
            } else {
                let live = await DictationController.whisperFromSilence(samples: probe.samples, source: probe.source)
                XCTAssertNil(live)
            }
        }
    }
}

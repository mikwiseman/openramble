import XCTest
@testable import DictationCore

final class VoiceCleaningTests: XCTestCase {
    private func makeMarks(_ steps: [(likeness: Float, voiced: Float)]) -> [Float] {
        var flat: [Float] = []
        flat.reserveCapacity(steps.count * VoiceCleaning.markStride)
        for step in steps {
            flat.append(step.likeness)
            flat.append(step.likeness)
            flat.append(0)
            flat.append(step.voiced)
        }
        return flat
    }

    private func makeVoicedMarks(total: Int, other: Int, unvoiced: Int = 0) -> [Float] {
        var steps: [(Float, Float)] = []
        for _ in 0..<unvoiced { steps.append((0.0, 0.0)) }
        for _ in 0..<other { steps.append((0.20, 1.0)) }
        for _ in 0..<(total - other) { steps.append((0.60, 1.0)) }
        return makeMarks(steps)
    }

    func testEmptyAndMalformedMarksDoNotStart() {
        XCTAssertEqual(VoiceCleaning.summarize(marks: []), .init(voicedSteps: 0, otherVoiceSteps: 0))
        XCTAssertNil(VoiceCleaning.summarize(marks: []).otherVoiceShare)
        XCTAssertFalse(VoiceCleaning.shouldStart(marks: []))
        XCTAssertFalse(VoiceCleaning.shouldStart(marks: [0.1, 0.1, 0.0]))
        XCTAssertFalse(VoiceCleaning.shouldStart(marks: [0.1, 0.1, 0.0, 1.0, 0.1]))
    }

    /// Another voice in the room is seldom more than half of what was heard.
    /// Whoever loses more than that has lost their own sentence.
    func testACleanedTextThatLostMoreThanHalfOfTheWordsIsNotUsed() {
        func isUsed(_ plain: Int, _ cleaned: Int, others: Int = 25) -> Bool {
            VoiceCleaning.shouldUseCleaned(
                plainMarks: makeVoicedMarks(total: 50, other: others),
                plainText: Array(repeating: "word", count: plain).joined(separator: " "),
                cleanedText: Array(repeating: "word", count: cleaned).joined(separator: "\n "),
                plainLikeness: 0.4,
                cleanedLikeness: 0.9
            )
        }
        XCTAssertFalse(isUsed(16, 1))
        XCTAssertFalse(isUsed(34, 11))
        XCTAssertFalse(isUsed(11, 5))
        XCTAssertFalse(isUsed(3, 1))
        XCTAssertTrue(isUsed(12, 6))
        XCTAssertTrue(isUsed(2, 1))
        XCTAssertTrue(isUsed(1, 1))
        XCTAssertTrue(isUsed(6, 9))
        // However strange the take sounds: the person may be in it.
        XCTAssertFalse(isUsed(16, 1, others: 26))
        XCTAssertFalse(isUsed(16, 1, others: 50))
        // A dash or a full stop that stands alone is no word.
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: makeVoicedMarks(total: 50, other: 25),
            plainText: "one two three four five", cleanedText: "one — . two", plainLikeness: 0.4, cleanedLikeness: 0.9
        ))
    }

    func testShouldUseCleanedRequiresEveryCondition() {
        let qualifying = makeVoicedMarks(total: 15, other: 3)

        // All conditions met, higher likeness.
        XCTAssertTrue(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying,
            plainText: "hello world",
            cleanedText: "hello",
            plainLikeness: 0.40,
            cleanedLikeness: 0.55
        ))

        // Equal likeness ("no lower") is accepted.
        XCTAssertTrue(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying,
            plainText: "hello world",
            cleanedText: "hello",
            plainLikeness: 0.40,
            cleanedLikeness: 0.40
        ))

        // Lower likeness is rejected.
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying,
            plainText: "hello world",
            cleanedText: "hello",
            plainLikeness: 0.40,
            cleanedLikeness: 0.3999
        ))

        // Missing or non-finite likeness is rejected.
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "hello", cleanedText: "hello",
            plainLikeness: nil, cleanedLikeness: 0.5
        ))
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "hello", cleanedText: "hello",
            plainLikeness: 0.4, cleanedLikeness: nil
        ))
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "hello", cleanedText: "hello",
            plainLikeness: .nan, cleanedLikeness: 0.5
        ))
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "hello", cleanedText: "hello",
            plainLikeness: 0.4, cleanedLikeness: .infinity
        ))

        // Empty or whitespace-only plain text is rejected.
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "", cleanedText: "hello",
            plainLikeness: 0.4, cleanedLikeness: 0.6
        ))
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "  \n\t ", cleanedText: "hello",
            plainLikeness: 0.4, cleanedLikeness: 0.6
        ))

        // Empty or whitespace-only cleaned text is rejected.
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "hello", cleanedText: "",
            plainLikeness: 0.4, cleanedLikeness: 0.6
        ))
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: qualifying, plainText: "hello", cleanedText: "   ",
            plainLikeness: 0.4, cleanedLikeness: 0.6
        ))

        // Whole-take share dropped below 0.20 (e.g. early stranger followed by long owner speech).
        let diluted = makeVoicedMarks(total: 32, other: 3)
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: diluted, plainText: "hello", cleanedText: "hello",
            plainLikeness: 0.4, cleanedLikeness: 0.6
        ))

        // Under 12 voiced steps over the whole take is rejected.
        let tooShort = makeVoicedMarks(total: 10, other: 4)
        XCTAssertFalse(VoiceCleaning.shouldUseCleaned(
            plainMarks: tooShort, plainText: "hello", cleanedText: "hello",
            plainLikeness: 0.4, cleanedLikeness: 0.6
        ))
    }
}

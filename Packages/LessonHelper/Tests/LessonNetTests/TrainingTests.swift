import MLX
import Testing
import VoiceLessons

@testable import LessonNet

struct TrainingTests {
    @Test func everyLessonOnceAPassAndNoStepLongerThanAMinute() {
        var dice = SplitMix(seed: 1)
        let lessons = (0..<80).map { _ in (seconds: Double.random(in: 2...30, using: &dice), pieces: Int.random(in: 1...160, using: &dice)) }
        let first = Pupil.batches(lessons, &dice), second = Pupil.batches(lessons, &dice)
        #expect(first.flatMap { $0 }.sorted() == Array(0..<80))
        #expect(first != second)
        for batch in first where batch.count > 1 {
            #expect(Double(batch.count) * batch.map { lessons[$0].seconds }.max()! <= 60)
        }
    }

    @Test func aDeckGivesEveryClipBeforeAnyComesAgain() {
        var dice = SplitMix(seed: 1), deck = Deck(frames: [Int](repeating: 200, count: 10)), seen: [Int] = []
        for _ in 0..<3 {
            let hand = deck.next(&dice)
            #expect(hand.count <= 4)
            seen += hand
        }
        #expect(seen.sorted() == Array(0..<10))
        #expect(deck.next(&dice).count == 4)
        var nobody = Deck(frames: [])
        #expect(nobody.next(&dice).isEmpty)
    }

    @Test func theFirstStepIsATenthOfTheRate() {
        let zero = MLXArray.zeros([1, 2, 4])
        var steps = Steps(Recipe(), like: zero)
        let out = steps(zero, MLXArray([3, -2, 1, 0.5, 9, -9, 0.1, 0.01] as [Float], [1, 2, 4])).asArray(Float.self)
        for (x, sign) in zip(out, [-1, 1, -1, -1, -1, 1, -1, -1] as [Float]) { #expect(abs(x - sign * 1e-4) < 1e-6) }
    }
}

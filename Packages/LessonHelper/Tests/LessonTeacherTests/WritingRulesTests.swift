import Foundation
import Testing

@testable import LessonTeacher

struct WritingRulesTests {
    private let marks = Marks(languages: 100)
    private var time: Int { marks.times }

    /// What may come next, when `scores` are the likelier tokens and all else is unlikely.
    private func allowed(after written: [Int], _ scores: [Int: Float] = [1000: 20]) -> Set<Int> {
        var all = [Float](repeating: 0, count: 51866)
        for (token, score) in scores { all[token] = score }
        WritingRules(marks: marks).apply(to: &all, written: written)
        return Set(all.indices.filter { all[$0] > -.infinity })
    }

    @Test func beginsWithATimeInTheFirstSecond() {
        #expect(allowed(after: []) == Set(time...(time + 50)))
    }

    @Test func timesComeInPairs() {
        let afterStart = allowed(after: [time])
        #expect(afterStart.contains(1000) && afterStart.contains(marks.end) && !afterStart.contains(time + 5))
        let afterEnd = allowed(after: [time, 1000, time + 5])
        #expect(!afterEnd.contains(1000) && afterEnd.contains(marks.end) && afterEnd.contains(time + 5))
        // mlx-whisper lets it go back in time.
        #expect(afterEnd.contains(time + 1))
        let afterPair = allowed(after: [time, 1000, time + 5, time + 5])
        #expect(afterPair.contains(1000) && !afterPair.contains(time + 6))
    }

    @Test func soundsAndMarksAreNeverWritten() {
        let next = allowed(after: [time, 1000])
        #expect(next.isDisjoint(with: WritingRules.notSpeech))
        #expect(next.isDisjoint(with: Set(marks.translate...marks.noTimes).union([marks.start])))
        #expect(next.contains(WritingRules.space))
    }

    @Test func aLikelyTimeWins() {
        // Together the times are likelier than the best word, each alone is not.
        let next = allowed(after: [time, 1000], [1000: 5])
        #expect(next == Set(time..<51866))
    }

    /// As mlx-whisper: right after a time no other may come, and no word either. It writes "!".
    @Test func noiseCanLeaveNothing() {
        #expect(allowed(after: [time], [:]).isEmpty)
        var dice = Dice()
        let nothing = [Float](repeating: -.infinity, count: 10)
        #expect(dice.pick(from: nothing, temperature: 0) == 0)
        #expect(dice.pick(from: nothing, temperature: 1) == 0)
    }

    @Test func chance() {
        let scores: [Float] = [-.infinity, 1, 2, -.infinity]
        var one = Dice(), other = Dice(), counts = [0, 0, 0, 0]
        #expect(one.pick(from: scores, temperature: 0) == 2)
        for _ in 0..<2000 {
            let pick = one.pick(from: scores, temperature: 1)
            #expect(pick == other.pick(from: scores, temperature: 1))
            counts[pick] += 1
        }
        // e^2 / (e + e^2) = 73 %.
        #expect(counts[0] == 0 && counts[3] == 0)
        #expect((1380...1545).contains(counts[2]))
    }

    @Test func sumOfLogarithms() {
        #expect(abs(logSumExp([0, 0, -.infinity]) - log(2)) < 1e-12)
        #expect(logSumExp([-.infinity]) == -.infinity)
    }

    @Test func whatLooksWrong() {
        var attempt = Attempt(tokens: [1], averageLogProbability: -0.3, noSpeechProbability: 0.1, compressionRatio: 1.5)
        #expect(!attempt.looksWrong && !attempt.isSilence)
        attempt.averageLogProbability = -1.2
        #expect(attempt.looksWrong && !attempt.isSilence)
        attempt.noSpeechProbability = 0.7
        #expect(!attempt.looksWrong && attempt.isSilence)
        attempt.averageLogProbability = -0.9
        #expect(!attempt.isSilence)
        attempt = Attempt(tokens: [0], averageLogProbability: .nan, noSpeechProbability: 0.1, compressionRatio: 2.5)
        #expect(attempt.looksWrong)
        attempt.compressionRatio = 1
        #expect(!attempt.looksWrong)
        let heard = Heard(text: "!", language: "en", doubts: [attempt])
        #expect(heard.averageLogProbability == -.infinity)
    }
}

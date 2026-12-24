import Foundation
import Testing
@testable import VoiceLessons

@Suite("What stays") struct LessonVerdictTests {
    let calm = LessonVerdict.Lock(strangers: 20, silenced: 2, clips: 200)

    func pieces(_ after: (Int) -> Int, before: Int = 3) -> [LessonVerdict.Piece] {
        (0..<40).map { .init(words: 25, plain: 3, before: before, after: after($0)) }
    }

    func against(_ pieces: [LessonVerdict.Piece], runsAway: Bool = false, after: LessonVerdict.Lock? = nil) -> LessonVerdict.Against? {
        LessonVerdict.against(pieces, runsAway: runsAway, plain: calm, after: after ?? calm)
    }

    @Test("Clearly fewer mistakes")
    func better() {
        #expect(against(pieces { $0 % 3 == 0 ? 2 : 3 }) == nil)
    }

    @Test("Not what is only a little luck, nor the same, nor worse")
    func notBetter() {
        #expect(against(pieces { $0 == 0 ? 2 : 3 }) == .chance)
        #expect(against(pieces { $0 % 2 == 0 ? 2 : $0 == 1 ? 3 : 4 }) == .chance)
        #expect(against(pieces { _ in 3 }) == .noFewer)
        #expect(against(pieces { _ in 4 }) == .noFewer)
    }

    @Test("Not if last night's version was better")
    func lastNight() {
        #expect(against(pieces({ $0 % 3 == 0 ? 2 : 3 }, before: 2)) == .noFewer)
    }

    @Test("Not on a few sentences")
    func few() {
        #expect(against(Array(pieces { _ in 0 }.prefix(10))) == .fewWords)
    }

    @Test("Never at the price of Voice Lock, or with a text that runs away")
    func lock() {
        let good = pieces { $0 % 3 == 0 ? 2 : 3 }
        #expect(against(good, runsAway: true) == .runsAway)
        #expect(against(good, after: .init(strangers: 40, silenced: 2, clips: 200)) == .voiceLock)
        #expect(against(good, after: .init(strangers: 20, silenced: 8, clips: 200)) == .voiceLock)
        #expect(against(good, after: .init(strangers: 24, silenced: 4, clips: 200)) == nil)
        #expect(LessonVerdict.runsAway(String(repeating: "da ", count: 90), beside: "da da"))
        #expect(!LessonVerdict.runsAway(String(repeating: "da ", count: 50), beside: "da da"))
    }
}

@Test("What an earlier version of the app wrote down is still read")
func resultWithoutAReason() throws {
    let old = Data(#"{"taught":20,"tested":4,"words":1000,"plain":70,"before":70,"after":71}"#.utf8)
    let result = try JSONDecoder().decode(LessonResult.self, from: old)
    #expect(result.after == 71 && result.against == nil)
}

@Suite("Whether the person is alone") struct LessonVoiceTests {
    func look(alike: Double = 0.7, _ steps: [Double], loud: Double = 0) -> LessonVoice.Look {
        .init(alike: alike, steps: steps.map { ($0, loud) })
    }

    @Test func alone() {
        #expect(LessonVoice.isAlone(look(.init(repeating: 0.6, count: 100))))
        #expect(!LessonVoice.isAlone(look(alike: 0.5, .init(repeating: 0.6, count: 100))))
        #expect(!LessonVoice.isAlone(look(.init(repeating: 0.6, count: 15))))
        #expect(!LessonVoice.isAlone(look(alike: .nan, .init(repeating: 0.6, count: 100))))
    }

    @Test("Somebody else for more than a second, or often")
    func others() {
        #expect(!LessonVoice.isAlone(look(.init(repeating: 0.6, count: 400) + .init(repeating: 0.1, count: 15))))
        #expect(!LessonVoice.isAlone(look((0..<100).map { $0 % 10 == 0 ? 0.1 : 0.6 })))
        let quiet = (0..<100).map { (alike: $0 % 15 == 0 ? 0.1 : 0.6, loud: $0 % 15 == 0 ? -0.9 : 0.0) }
        #expect(LessonVoice.isAlone(.init(alike: 0.7, steps: quiet)))
    }

    @Test("The voice that most dictations share")
    func common() throws {
        let me: [Float] = [1, 0.1, 0], other: [Float] = [0, 0, 1]
        let mine = [(seconds: 30.0, voice: me), (30, [1, 0, 0.1]), (30, [2, 0, 0])]
        let voice = try #require(LessonVoice.common(mine + [(30, other)]))
        #expect(voice[0] > 0.99 && voice[2] < 0.1)
        #expect(LessonVoice.common(mine + [(30, other), (30, other), (30, other)]) == nil)
        #expect(LessonVoice.common([(5, me), (5, me), (5, me)]) == nil)
        #expect(LessonVoice.common([]) == nil)
    }
}

import Foundation
import Testing
@testable import VoiceLessons

@Suite("What stays") struct LessonVerdictTests {
    var calm: LessonVerdict.Lock {
        var lock = LessonVerdict.Lock()
        lock.count(.strangersOnly, plain: "", before: "", after: "")
        lock.count(.ownerControl, plain: "hello", before: "hello", after: "hello")
        return lock
    }

    func pieces(_ after: (Int) -> Int, before: Int = 3) -> [LessonVerdict.Piece] {
        (0..<40).map { .init(words: 25, plain: 3, before: before, after: after($0)) }
    }

    func against(_ pieces: [LessonVerdict.Piece], runsAway: Bool = false, lock: LessonVerdict.Lock? = nil) -> LessonVerdict.Against? {
        LessonVerdict.against(pieces, runsAway: runsAway, lock: lock ?? calm)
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

    @Test("A runaway text is never promoted")
    func runaway() {
        let good = pieces { $0 % 3 == 0 ? 2 : 3 }
        #expect(against(good, runsAway: true) == .runsAway)
        #expect(LessonVerdict.runsAway(String(repeating: "da ", count: 90), beside: "da da"))
        #expect(!LessonVerdict.runsAway(String(repeating: "da ", count: 50), beside: "da da"))
    }

    @Test("Both public controls are required, including an owner the references can hear")
    func missingComparison() {
        let good = pieces { _ in 1 }
        var lock = LessonVerdict.Lock()
        #expect(against(good, lock: lock) == .voiceLock)
        lock.count(.dictation, plain: "Привет", before: "Привет", after: "Привет")
        lock.count(.strangersOnly, plain: "", before: "", after: "")
        #expect(against(good, lock: lock) == .voiceLock)
        lock.count(.ownerControl, plain: "", before: "", after: "hello")
        #expect(against(good, lock: lock) == .voiceLock)
        var ownerOnly = LessonVerdict.Lock()
        ownerOnly.count(.ownerControl, plain: "hello", before: "", after: "hello")
        #expect(against(good, lock: ownerOnly) == .voiceLock)
    }

    @Test("One stranger word on one clip vetoes a net gain against either reader")
    func bystander() {
        let good = pieces { _ in 1 }
        for (plain, before) in [("", ""), ("", "two words"), ("two words", "")] {
            var lock = calm
            lock.count(.strangersOnly, plain: plain, before: before, after: "да")
            lock.count(.strangersOnly, plain: "three saved words", before: "three saved words", after: "")
            #expect(against(good, lock: lock) == .voiceLock)
        }
    }

    @Test("An extra owner silence on one control or one dictation cannot be offset")
    func lostVoice() {
        let good = pieces { _ in 1 }
        for kind in [LessonVerdict.Lock.Kind.ownerControl, .dictation] {
            for (plain, before) in [("да", "да"), ("", "да"), ("да", "")] {
                var lock = calm
                lock.count(kind, plain: "", before: "", after: "yes")
                lock.count(kind, plain: plain, before: before, after: "…")
                #expect(against(good, lock: lock) == .voiceLock)
            }
        }
    }

    @Test("Improving words and protection is allowed")
    func betterLock() {
        var lock = LessonVerdict.Lock()
        lock.count(.strangersOnly, plain: "two words", before: "one", after: "")
        lock.count(.ownerControl, plain: "", before: "one", after: "one")
        lock.count(.dictation, plain: "one", before: "", after: "one")
        #expect(against(pieces { _ in 1 }, lock: lock) == nil)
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

import Foundation
import Testing
@testable import VoiceLessons

@Suite("Which dictations teach") struct LessonChooserTests {
    let takes = (0..<2000).map {
        LessonTake(id: "\($0)", path: "/\($0)", date: Date(timeIntervalSince1970: 1.8e9 + Double($0) * 1700), seconds: 10)
    }

    @Test("About one in five only tests, and what was said together stays together")
    func share() {
        let tests = takes.filter { LessonChooser.onlyTests($0.date) }.count
        #expect((280...520).contains(tests))
        let start = (1.8e9 / 10800).rounded(.up) * 10800
        for stretch in 0..<50 {
            let sides = Set([0, 60, 5000, 10799].map { LessonChooser.onlyTests(Date(timeIntervalSince1970: start + Double(stretch) * 10800 + $0)) })
            #expect(sides.count == 1)
        }
    }

    @Test("Never both, the newest first, and no more than asked for")
    func choice() {
        let (lessons, tests) = LessonChooser.choose(takes, lessonMinutes: 20, testMinutes: 5)
        #expect(Set(lessons.map(\.id)).isDisjoint(with: tests.map(\.id)))
        #expect(LessonChooser.minutes(lessons) == 20 && LessonChooser.minutes(tests) == 5)
        #expect(lessons.map(\.date) == lessons.map(\.date).sorted(by: >))
        #expect(lessons.first!.date > takes[1900].date)
    }

    @Test("Deleting others moves no dictation to the other side")
    func stable() {
        let half = takes.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
        let all = LessonChooser.choose(takes, lessonMinutes: .infinity, testMinutes: .infinity)
        let less = LessonChooser.choose(half, lessonMinutes: .infinity, testMinutes: .infinity)
        #expect(Set(less.tests.map(\.id)).isSubset(of: all.tests.map(\.id)))
        #expect(Set(less.lessons.map(\.id)).isSubset(of: all.lessons.map(\.id)))
    }

    @Test("A sigh of half a second teaches nothing")
    func short() {
        let sigh = LessonTake(id: "a", path: "/a", date: .now, seconds: 0.5)
        let (lessons, tests) = LessonChooser.choose([sigh], lessonMinutes: 20, testMinutes: 5)
        #expect(lessons.isEmpty && tests.isEmpty)
    }
}

@Suite("Where a long dictation is cut") struct LessonCutterTests {
    @Test("Short ones stay whole, and nothing gets lost")
    func whole() {
        #expect(LessonCutter.pieces(speech: [], frameSeconds: 0.08, quiet: 0.5).isEmpty)
        #expect(LessonCutter.pieces(speech: .init(repeating: 1, count: 300), frameSeconds: 0.08, quiet: 0.5) == [0..<300])
        let speech = (0..<5000).map { Float(($0 * 7919) % 101) / 100 }
        let pieces = LessonCutter.pieces(speech: speech, frameSeconds: 0.08, quiet: 0.5)
        #expect(pieces.first!.lowerBound == 0 && pieces.last!.upperBound == 5000)
        #expect(zip(pieces, pieces.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(pieces.allSatisfy { Double($0.count) * 0.08 <= 28 && !$0.isEmpty })
    }

    @Test("In the middle of the longest pause within reach")
    func pause() {
        var speech = [Float](repeating: 0.9, count: 600)
        for i in 200..<205 { speech[i] = 0.1 }
        for i in 260..<290 { speech[i] = 0.1 }
        #expect(LessonCutter.pieces(speech: speech, frameSeconds: 0.08, quiet: 0.5).first == 0..<275)
    }

    @Test("Without a pause at the quietest moment")
    func noPause() {
        var speech = [Float](repeating: 0.9, count: 600)
        speech[222] = 0.6
        #expect(LessonCutter.pieces(speech: speech, frameSeconds: 0.08, quiet: 0.5).first == 0..<222)
    }
}

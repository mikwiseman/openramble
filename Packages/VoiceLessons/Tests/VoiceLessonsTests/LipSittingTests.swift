import Foundation
import Testing
@testable import VoiceLessons

@Suite("Lines that are shown for a lesson of the lips") struct LipSittingTests {
    /// The eyes' numbers of a line as somebody reads it at so many words a second.
    private func eyes(_ line: String, speed: Double, margin: Int = 8) throws -> EyeNumbers {
        let said = Int(Double(line.split(separator: " ").count) / speed * 25)
        return try EyeNumbers(
            reader: 1, width: 1, shown: line, said: margin..<(margin + said),
            numbers: [Float](repeating: 0, count: said + 2 * margin))
    }

    private func typed(_ line: String) -> String { line.replacingOccurrences(of: ",", with: "").lowercased() }

    @Test("Sixteen lines that were heard are enough, and four of them only test")
    func sixteen() {
        var sitting = LipSitting(turn: 0), answers: [LipSitting.Answer] = [], seen: [String] = []
        while let line = sitting.line {
            seen.append(line)
            answers.append(sitting.read(typed(line), isSeen: true))
        }
        #expect(sitting.isEnough && sitting.done == 16 && seen == Array(LipSitting(turn: 0).script.prefix(16)))
        #expect(answers.indices.filter { answers[$0] == .counts(onlyTests: true) } == [3, 7, 11, 15])
        #expect(answers.count { $0 == .counts(onlyTests: false) } == 12)
        #expect(sitting.read("anything", isSeen: true) == .passedOver && sitting.done == 16)
    }

    @Test("A line that wasn't heard or seen comes once more, and then another one takes its place")
    func again() throws {
        var sitting = LipSitting(turn: 1)
        let first = try #require(sitting.line)
        #expect(sitting.read("what is on the screen here", isSeen: true) == .again && sitting.line == first)
        #expect(sitting.read(first, isSeen: true) == .counts(onlyTests: false))
        let second = try #require(sitting.line)
        #expect(sitting.read(second, isSeen: false) == .again && sitting.read("", isSeen: true) == .passedOver)
        #expect(sitting.line == sitting.script[2] && sitting.done == 1)
    }

    @Test("Whoever isn't understood comes to an end, too, and there is no lesson")
    func ends() {
        var sitting = LipSitting(turn: 0), read = 0
        while sitting.line != nil, read < 100 {
            _ = sitting.read(read.isMultiple(of: 5) ? sitting.line! : "no", isSeen: true)
            read += 1
        }
        #expect(sitting.line == nil && !sitting.isEnough && read < 41)
    }

    @Test("Marks and capitals are nothing, two wrong words of sixteen are allowed and three aren't")
    func isSaid() {
        let line = "Could you send me the notes from this morning when you have a minute for it?"
        #expect(LipSitting.isSaid(line, heard: "could you send me the notes from this morning, when you have a minute for it"))
        #expect(LipSitting.isSaid(line, heard: "Could you send me the notes from this morning when you've a minute for it."))
        #expect(!LipSitting.isSaid(line, heard: "Could you send the note from this morning when you have the minute."))
        #expect(!LipSitting.isSaid(line, heard: "Could you send me the notes") && !LipSitting.isSaid(line, heard: ""))
        // Somebody beside them spoke, too.
        #expect(!LipSitting.isSaid(line, heard: line + " and then we should go"))
        #expect(!LipSitting.isSaid("", heard: ""))
    }

    @Test("No line stands in both sittings, and no two lines of a sitting share four words in a row")
    func twoScripts() {
        #expect(LipSitting.scripts.map(\.count) == [20, 20] && Set(LipSitting.scripts.joined()).count == 40)
        #expect(LipSitting(turn: 0) == LipSitting(turn: 2) && LipSitting(turn: 1) == LipSitting(turn: -1))
        for script in LipSitting.scripts {
            var known = Set<[String]>()
            for line in script {
                let words = line.split(separator: " ").compactMap(LipLessonChooser.written)
                for start in 0...(words.count - 4) { #expect(known.insert(Array(words[start..<(start + 4)])).inserted) }
            }
        }
    }

    @Test("Every line teaches in one piece, however slowly or fast people read")
    func teaches() throws {
        for line in LipSitting.scripts.joined() {
            let count = line.split(separator: " ").count
            #expect((14...18).contains(count))
            for speed in [1.6, 2.5, 4.5] {
                let eyes = try eyes(line, speed: speed)
                let pieces = LipLessonChooser.pieces(take: 0, said: line, times: eyes.words, pictures: eyes.pictures)
                #expect(pieces.count == 1 && pieces[0].words.count == count)
                #expect(pieces.first?.pictures == 2..<(eyes.pictures - 2))
            }
        }
    }

    @Test("A sitting is enough for a lesson, and the page's exam is the exam")
    func enough() throws {
        let lines = Array(LipSitting(turn: 1).script.prefix(LipSitting.enough))
        let films = try lines.map { try eyes($0, speed: 4.5) }
        func chosen(shown: Bool) -> (lessons: [LipLessonChooser.Piece], tests: [LipLessonChooser.Piece])? {
            let takes = lines.enumerated().map { index, line in
                LipLessonTake(id: "\(index)", date: Date(timeIntervalSince1970: Double(index)), eyes: "", said: line,
                              onlyTests: shown ? index % 4 == 3 : nil)
            }
            return LipLessonChooser.choose(takes) {
                LipLessonChooser.pieces(take: $0, said: takes[$0].said, times: films[$0].words, pictures: films[$0].pictures)
            }.chosen
        }
        let found = try #require(chosen(shown: true))
        #expect(Set(found.tests.map(\.take)) == [3, 7, 11, 15] && found.lessons.count == 12)
        // The same as dictations wouldn't do yet.
        #expect(chosen(shown: false) == nil)
    }

    @Test("The words share the time of the line and touch one another")
    func evenly() throws {
        let eyes = try EyeNumbers(reader: 7, width: 2, shown: "one two  three", said: 3..<13, numbers: [Float](repeating: 1, count: 32))
        #expect(eyes.words == [3..<6, 6..<9, 9..<13] && eyes.pictures == 16)
        #expect(throws: LessonError.self) { try EyeNumbers(reader: 7, width: 2, shown: "one", said: 3..<17, numbers: [Float](repeating: 1, count: 32)) }
    }

    @Test("A job of an older app has no sides, and one of this app keeps them")
    func job() throws {
        let old = #"{"id":"a","date":5,"eyes":"/a","said":"so it is"}"#
        #expect(try JSONDecoder().decode(LipLessonTake.self, from: Data(old.utf8)).onlyTests == nil)
        let take = LipLessonTake(id: "a", date: Date(timeIntervalSince1970: 5), eyes: "/a", said: "so it is", onlyTests: true)
        #expect(try JSONDecoder().decode(LipLessonTake.self, from: JSONEncoder().encode(take)) == take)
    }
}

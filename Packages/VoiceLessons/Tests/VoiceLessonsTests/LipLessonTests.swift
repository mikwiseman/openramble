import Foundation
import Testing
@testable import VoiceLessons

@Suite("What the lip reader learns from") struct LipLessonTests {
    /// Words of 8 pictures, one after another, with a pause of `pause` after every `each`th.
    private func times(_ count: Int, each: Int = .max, pause: Int = 12, from: Int = 10) -> [Range<Int>] {
        var out: [Range<Int>] = [], at = from
        for index in 0..<count {
            out.append(at..<(at + 8))
            at += 8 + ((index + 1) % each == 0 ? pause : 2)
        }
        return out
    }

    @Test("The eyes' numbers come back as they were written, and a broken file isn't one")
    func file() throws {
        let numbers = (0..<(5 * 32)).map { Float($0) / 16 - 4 }
        let eyes = try EyeNumbers(reader: 0xFEDC_BA98_7654_3210, width: 32, words: [0..<2, 2..<5], numbers: numbers)
        let data = eyes.data
        #expect(data.count == 28 + 16 + 5 * 32 * 2)
        #expect(try EyeNumbers(data) == eyes)
        #expect(eyes.pictures == 5 && eyes.numbers(0..<5) == numbers && eyes.numbers(1..<3) == Array(numbers[32..<96]))
        for cut in 0..<data.count { #expect(throws: LessonError.self) { try EyeNumbers(data.prefix(cut)) } }
        #expect(throws: LessonError.self) { try EyeNumbers(data + [0]) }
        var other = data
        other[0] ^= 1
        #expect(throws: LessonError.self) { try EyeNumbers(other) }
        #expect(throws: LessonError.self) { try EyeNumbers(reader: 1, width: 32, words: [0..<6], numbers: numbers) }
        #expect(throws: LessonError.self) { try EyeNumbers(reader: 1, width: 32, words: [3..<4, 1..<2], numbers: numbers) }
        #expect(throws: LessonError.self) { try EyeNumbers(reader: 1, width: 32, words: [], numbers: [.nan] + numbers.dropFirst()) }
        #expect(throws: LessonError.self) { try EyeNumbers(reader: 1, width: 32, words: [], numbers: [7e9] + numbers.dropFirst()) }
        #expect(throws: LessonError.self) { try EyeNumbers(reader: 1, width: 33, words: [], numbers: numbers) }
    }

    @Test("Words are written the way the reader writes them, and what it can't write isn't guessed")
    func words() {
        #expect(["Well,", "don\u{2019}t", "\u{201C}Stop!\u{201D}", "...", "'cause"].map(LipLessonChooser.written) == ["well", "don't", "stop", "", "cause"])
        #expect(["5", "3rd", "café", "a/b", "привет", "$2", "e-mail"].allSatisfy { LipLessonChooser.written($0) == nil })
    }

    @Test("A dictation is cut at its pauses, and every word stays with its pictures")
    func cut() {
        let said = (0..<30).map { ["so", "this", "is", "what", "I", "mean."][$0 % 6] }.joined(separator: " "), times = times(30, each: 6)
        let pieces = LipLessonChooser.pieces(take: 7, said: said, times: times, pictures: 400)
        #expect(pieces.count == 5 && pieces.allSatisfy { $0.take == 7 && $0.words == ["so", "this", "is", "what", "i", "mean"] })
        for (index, piece) in pieces.enumerated() {
            #expect(piece.pictures.lowerBound <= times[6 * index].lowerBound && piece.pictures.upperBound >= times[6 * index + 5].upperBound)
            #expect(index == 0 || piece.pictures.lowerBound >= pieces[index - 1].pictures.upperBound)
        }
        // However long the pause is, no picture belongs to two sentences: one of them could teach and the other test.
        for pause in 8...13 {
            let pieces = LipLessonChooser.pieces(take: 0, said: said, times: self.times(30, each: 6, pause: pause), pictures: 400)
            #expect(pieces.count == 5 && zip(pieces, pieces.dropFirst()).allSatisfy { $0.pictures.upperBound <= $1.pictures.lowerBound }, "\(pause)")
        }
        // One word more or less than there are times: the text was changed.
        #expect(LipLessonChooser.pieces(take: 0, said: said + " no", times: times, pictures: 400).isEmpty)
        #expect(LipLessonChooser.pieces(take: 0, said: "", times: [], pictures: 400).isEmpty)
        // A number spoils only its own piece.
        let changed = said.replacing("so this", with: "12 this", maxReplacements: 1)
        #expect(LipLessonChooser.pieces(take: 0, said: changed, times: times, pictures: 400).count == 4)
    }

    @Test("Without a pause it is cut all the same, and nothing is longer than 12 seconds or shorter than 2")
    func withoutPause() {
        for count in 1..<120 {
            let pieces = LipLessonChooser.pieces(
                take: 0, said: [String](repeating: "word", count: count).joined(separator: " "), times: times(count), pictures: 10 + 10 * count + 30)
            for piece in pieces { #expect((50...(300 + 12)).contains(piece.pictures.count)) }
            #expect(count < 5 || pieces.reduce(0) { $0 + $1.words.count } >= count - 5)
            for (one, next) in zip(pieces, pieces.dropFirst()) { #expect(one.pictures.upperBound <= next.pictures.lowerBound) }
        }
        // One long word, or words nobody can say so fast.
        #expect(LipLessonChooser.pieces(take: 0, said: "a b c", times: [0..<400, 400..<800, 800..<1200], pictures: 1200).isEmpty)
        #expect(LipLessonChooser.pieces(take: 0, said: [String](repeating: "no", count: 20).joined(separator: " "),
                                        times: (0..<20).map { 3 * $0..<3 * $0 + 3 }, pictures: 60).isEmpty)
    }

    @Test("The newest dictations teach, a fifth only tests, and no sentence ever changes sides")
    func choose() {
        let takes = (0..<400).map { LipLessonTake(id: "take \($0)", date: Date(timeIntervalSince1970: 1.8e9 + Double($0) * 700), eyes: "/\($0)", said: "") }
        let pieces = { (take: Int) in (0..<3).map { LipLessonChooser.Piece(take: take, pictures: (200 * $0)..<(200 * $0 + 100), words: ["a", "b", "c"]) } }
        let all = LipLessonChooser.choose(takes, pieces: pieces)
        #expect(abs(all.minutes - 15) < 0.1)
        let (lessons, tests) = all.chosen!
        #expect(lessons.count + tests.count == 225 && (25...65).contains(tests.count))
        #expect((lessons + tests).allSatisfy { $0.take >= 325 })
        // The same without the newest: whoever tested tests, whoever taught teaches.
        let older = LipLessonChooser.choose(Array(takes.dropLast(40)), pieces: pieces).chosen!
        let sides = { (some: [LipLessonChooser.Piece]) in Set(some.map { "\($0.take) \($0.pictures.lowerBound)" }) }
        #expect(sides(older.lessons).isDisjoint(with: sides(tests)) && sides(older.tests).isDisjoint(with: sides(lessons)))
        let few = LipLessonChooser.choose(Array(takes.prefix(8)), pieces: pieces)
        #expect(few.chosen == nil && abs(few.minutes - 1.6) < 0.01)
    }

    @Test("A part stays only if it is better than nothing and than the one before")
    func stays() {
        func result(_ plain: Double, _ before: Double, _ after: Double) -> Bool {
            LipLessonResult(taught: 4, tested: 1, plain: plain, before: before, after: after, otherPlain: 3.4, otherAfter: 3.4).stays
        }
        #expect(result(0.8, 0.8, 0.7) && result(0.8, 0.7, 0.7) && !result(0.8, 0.8, 0.8) && !result(0.8, 0.6, 0.7) && !result(0.8, 0.9, 0.85))
        #expect(!result(0.8, 0.8, .nan) && !result(.infinity, .infinity, 0.7))
    }

    @Test("What was learned from the words alone doesn't stay")
    func lipsAndNotWords() {
        func stays(_ plain: Double, _ after: Double, others otherPlain: Double, _ otherAfter: Double) -> Bool {
            LipLessonResult(taught: 4, tested: 1, plain: plain, before: plain, after: after, otherPlain: otherPlain, otherAfter: otherAfter).stays
        }
        // Measured: one real person, 2.5 minutes.
        #expect(stays(0.435, 0.397, others: 3.399, 3.379))
        // A photo in front of the camera: every lip says the same, so the words get likelier with any.
        #expect(!stays(3.408, 3.323, others: 3.41, 3.325) && !stays(3.408, 2.8, others: 3.41, 2.81))
        // Lips that can be read, but the lesson brought more to the wrong ones.
        #expect(!stays(0.8, 0.78, others: 2, 1.6) && stays(0.8, 0.7, others: 2, 1.9))
        #expect(!stays(0.8, 0.7, others: .nan, 1.9) && !stays(0.8, 0.7, others: 2, .nan))
    }

    @Test("Job and answers go through JSON as they are")
    func messages() throws {
        let job = LipLessonJob(takes: [.init(id: "a", date: Date(timeIntervalSince1970: 5), eyes: "/a", said: "so it is")], reader: "/r", current: nil, personal: "/p")
        #expect(try JSONDecoder().decode(LipLessonJob.self, from: JSONEncoder().encode(job)) == job)
        for message in [LipLessonMessage.working(share: 0.5), .done(.tooLittle(minutes: 1, needed: 2)), .done(.failed(reason: "job"))] {
            #expect(try JSONDecoder().decode(LipLessonMessage.self, from: JSONEncoder().encode(message)) == message)
        }
    }

    @Test("A small file of tables is read as it was written")
    func numbers() throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: place) }
        try NumbersFile.data(kind: "some-kind", settings: [
            ("who", .text("me")), ("many", .number(7)), ("texts", .texts(["", "ab"])), ("floats", .floats([0.5, -2])), ("numbers", .numbers([3])),
        ], tables: [
            .init("a", [3], [1, 2, 3]), .init("b", [20, 2], (0..<40).map(Float.init)),
        ]).write(to: place)
        let file = try SpeechModelFile(place)
        #expect(file.settings["general.architecture"] == .text("some-kind") && file.settings["who"] == .text("me") && file.settings["many"] == .number(7))
        #expect(file.settings["texts"] == .list([.text(""), .text("ab")]) && file.settings["floats"] == .list([.number(0.5), .number(-2)]))
        #expect(file.settings["numbers"] == .list([.number(3)]))
        #expect(try file.values("a") == [1, 2, 3] && file.values("b") == (0..<40).map(Float.init))
        #expect(file.tables["b"]!.sizes == [20, 2] && file.tables.values.allSatisfy { $0.place % 64 == 0 })
    }
}

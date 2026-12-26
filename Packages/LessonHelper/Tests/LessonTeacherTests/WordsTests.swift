import Foundation
import Testing

@testable import LessonTeacher

struct WordsTests {
    /// The 256 bytes as in a real vocabulary, then "Ġhi", then names nobody uses.
    private func vocabulary() throws -> Vocabulary {
        var names: [String] = [], others: [String] = [], next: UInt32 = 256
        for byte in UInt8.min...UInt8.max {
            if (0x21...0x7E).contains(byte) || (0xA1...0xAC).contains(byte) || byte >= 0xAE {
                names.append(String(Unicode.Scalar(byte)))
            } else {
                others.append(String(Unicode.Scalar(next)!))
                next += 1
            }
        }
        names += others + ["Ġhi"]
        names += (names.count..<Vocabulary.count).map { "x\($0)" }
        return try Vocabulary(Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) }))
    }

    /// The numbers of printable bytes in that vocabulary.
    private func number(_ byte: UInt8) -> Int {
        byte <= 0x7E ? Int(byte) - 0x21 : byte <= 0xAC ? Int(byte) - 0xA1 + 94 : Int(byte) - 0xAE + 106
    }

    @Test func lettersSplitBetweenPieces() throws {
        // "д" is D0 B4: half of it in one piece, half in the next.
        #expect(try vocabulary().text([256, number(0x21), number(0xD0), number(0xB4)]) == " hi!д")
        #expect(try vocabulary().text([number(0xD0), number(0x21)]) == "\u{FFFD}!")
    }

    @Test func marksAreNotWords() throws {
        #expect(try vocabulary().text([50365, 256, 50259, 256, 50400]) == " hi hi")
    }

    @Test func aHoleInTheVocabularyIsRefused() {
        #expect(throws: TeacherError.brokenModel("vocab.json")) { try Vocabulary(["a": 0, "b": 2]) }
    }

    @Test func trimming() {
        #expect(Vocabulary.trimmed(" \n Привет, мир. ") == "Привет, мир.")
        #expect(Vocabulary.trimmed(" \t ") == "")
    }

    @Test func numbersOfTheMarks() {
        let marks = Marks(languages: 100)
        #expect(Marks.languages.count == 100)
        for (code, number) in ["en": 50259, "ru": 50263, "he": 50279, "el": 50281, "yue": 50358] {
            #expect(marks.languages.lowerBound + Marks.languages.firstIndex(of: code)! == number)
        }
        #expect(marks.end == 50257 && marks.start == 50258 && marks.transcribe == 50360)
        #expect(marks.startOfPrompt == 50362 && marks.noSpeech == 50363 && marks.times == 50365)
    }

    @Test func opening() {
        let marks = Marks(languages: 100)
        #expect(marks.opening(language: 4, after: [], context: 448) == [50258, 50263, 50360])
        let long = marks.opening(language: 0, after: Array(0..<500)[...], context: 448)
        #expect(long.count == 1 + 223 + 3)
        #expect(long.prefix(2) == [50362, 277] && long.suffix(4) == [499, 50258, 50259, 50360])
    }

    /// Against the sizes that Python's zlib gives.
    @Test func compression() {
        #expect(compressionRatio("The man no longer produced on her the effect of being old or poor.") == 66.0 / 66)
        #expect(compressionRatio(String(repeating: "да ", count: 40)) == 200.0 / 17)
        #expect(compressionRatio("ha ha ha ha ha ha ha ha ha ha ha ha ha ha ha ha") == 47.0 / 14)
        #expect(compressionRatio("Αυτό δεν μου βγάζει νόημα.") == 47.0 / 56)
        #expect(compressionRatio("") == 0)
        // Long enough for a code of its own.
        let long = """
            According to slave morality, therefore, the evil man arouses fear; according to master morality it is \
            precisely the good man who arouses fear and seeks to arouse it, while the bad man is regarded as the \
            despicable being. Главная цель науки — это выяснить, каким образом устроен мир, применив научный \
            метод. Этот метод фактически лежит в основе большинства научных исследований.\u{20}
            """
        #expect(compressionRatio(long) == 510.0 / 326)
        #expect(compressionRatio(long + long + long) == 1530.0 / 338)
    }

    // MARK: Windows

    private let time = 50365

    private func passage(_ tokens: [Int]) throws -> Passage {
        Passage(tokens, frames: 2000, marks: Marks(languages: 100), vocabulary: try vocabulary())
    }

    @Test func oneSentenceTakesTheWholeWindow() throws {
        let tokens = [time, 256, time + 200]
        #expect(try passage(tokens).kept == tokens)
        #expect(try passage(tokens).step == 2000)
        #expect(try passage([time, 256]).step == 2000)
    }

    @Test func oneTimeAtTheEndMeansNothingFollows() throws {
        let tokens = [time, 256, time + 100, time + 100, 256, 256, time + 300]
        #expect(try passage(tokens).kept == tokens)
        #expect(try passage(tokens).step == 2000)
    }

    @Test func aSentenceCutOffIsHeardAgain() throws {
        let passage = try passage([time, 256, time + 100, time + 120, 256, 256])
        #expect(passage.kept == [time, 256, time + 100])
        #expect(passage.step == 200)
    }

    @Test func emptySentencesAreDropped() throws {
        // One that takes no time, a good one, one of a single space, and the start of a fourth.
        let passage = try passage([
            time, 256, time, time + 10, 0, time + 100, time + 100, 220, time + 200, time + 200, time + 200,
        ])
        #expect(passage.kept == [time + 10, 0, time + 100])
        #expect(passage.step == 400)
    }

    /// mlx-whisper would listen to the same window again and again.
    @Test func aWindowIsNeverHeardForEver() throws {
        #expect(try passage([time, 256, time, time, 256]).step == 2000)
    }
}

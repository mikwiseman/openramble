import Foundation
import ORE
import Testing
import VoiceLessons

@testable import LessonNet
@testable import ramble_lessons

/// A whole lesson of the lips on a tiny reader, from the files that wait for it to a part in its place, or to nothing.
struct WholeLipLessonTests {
    private let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var reader: URL { place.appendingPathComponent("lips.gguf") }
    private var personal: URL { place.appendingPathComponent("PersonalLips") }

    /// Runs `body` with some dictations of a person who only knows four words and has a mouth of their own for each.
    private func withTakes(_ count: Int, _ body: (inout LipLessonJob, UInt64) throws -> Void) throws {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        try TinyReader.file.write(to: reader)
        let mark = try LipEar(reader).mark
        var dice = SplitMix(seed: 11)
        let mouths = TinyReader.words.map { _ in (0..<TinyReader.width).map { _ in Float.random(in: -1...1, using: &dice) } }
        let takes = try (0..<count).map { index -> LipLessonTake in
            // Five sentences of four words, 12 pictures each, with a pause of 12 behind them.
            var numbers: [Float] = [], times: [Range<Int>] = [], said: [String] = []
            for _ in 0..<5 {
                for _ in 0..<4 {
                    let word = Int.random(in: 0..<4, using: &dice), from = numbers.count / TinyReader.width
                    for _ in 0..<12 { numbers += mouths[word].map { $0 + Float.random(in: -0.2...0.2, using: &dice) } }
                    times.append(from..<(from + 12))
                    said.append(TinyReader.words[word])
                }
                numbers += [Float](repeating: 0, count: 12 * TinyReader.width)
            }
            let file = place.appendingPathComponent("\(index).eyes")
            try EyeNumbers(reader: mark, width: TinyReader.width, words: times, numbers: numbers).data.write(to: file)
            return LipLessonTake(id: "take \(index)", date: Date(timeIntervalSince1970: Double(index)), eyes: file.path, said: said.joined(separator: " "))
        }
        var job = LipLessonJob(takes: takes, reader: reader.path, current: nil, personal: personal.path)
        try body(&job, mark)
    }

    private func names(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    /// A lesson of one step at this rate.
    private func quick(_ job: LipLessonJob, rate: Double) throws -> LipLessonOutcome {
        var lesson = LipLesson(job: job) { _ in }
        (lesson.recipe.passes, lesson.recipe.fewest, lesson.recipe.pictures, lesson.recipe.rate, lesson.recipe.unlikely) = (0, 1, 60, rate, 99)
        return try lesson.run()
    }

    @Test func aLessonThatPassesItsExamStaysAndAWorseOneChangesNothing() throws {
        try withTakes(12) { job, mark in
            var shares: [Double] = [], lesson = LipLesson(job: job) { if case let .working(share) = $0 { shares.append(share) } }
            (lesson.recipe.passes, lesson.recipe.fewest, lesson.recipe.pictures, lesson.recipe.rate, lesson.recipe.unlikely) = (1, 20, 240, 2e-2, 99)
            guard case let .better(result) = try lesson.run() else { return #expect(Bool(false), "it learned nothing") }
            #expect(shares == shares.sorted() && shares.first == 0 && shares.last == 1)
            #expect(result.before == result.plain && result.after < 0.9 * result.plain, "\(result)")
            #expect(result.taught > 1.5 && result.tested > 0.1 && result.taught + result.tested < 2.9)

            #expect(LipPart.name(of: 0xAB) == "00000000000000ab")
            // One whole version, for its owner alone.
            let note = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: personal.appendingPathComponent("lips.json"))) as? [String: Any])
            let version = String(try #require(note["sha256"] as? String).prefix(12)), part = personal.appendingPathComponent(version + "/lips.gguf")
            #expect(try names(personal) == [version, "lips.json"].sorted() && note["base"] as? String == LipPart.name(of: mark))
            #expect(try FileManager.default.attributesOfItem(atPath: part.path)[.posixPermissions] as? Int == 0o600)
            #expect(try FileManager.default.attributesOfItem(atPath: personal.path)[.posixPermissions] as? Int == 0o700)
            // No word that was said is in it.
            let bytes = try Data(contentsOf: part)
            for take in job.takes { #expect(bytes.range(of: Data(take.said.utf8.prefix(12))) == nil) }

            // Better than nothing learned isn't enough beside a part that knows more.
            job.current = part.path
            let poorer = try quick(job, rate: 1e-4)
            guard case let .notBetter(after) = poorer else { return #expect(Bool(false), "a poorer part took the place: \(poorer)") }
            #expect(after.before == result.after && after.plain == result.plain && after.after > after.before)
            guard case .notBetter = try quick(job, rate: 30) else { return #expect(Bool(false), "a broken part took the place") }
            #expect(try names(personal) == [version, "lips.json"].sorted() && Data(contentsOf: part) == bytes)

            // A part in use that can't be read is no reason to take a poorer one.
            try Data("GGUF".utf8).write(to: place.appendingPathComponent("broken"))
            job.current = place.appendingPathComponent("broken").path
            #expect(throws: LessonError.broken("lips-part")) { try quick(job, rate: 1e-4) }
            #expect(try names(personal) == [version, "lips.json"].sorted())
        }
    }

    @Test func onlyWhatThisReaderSawAndWhatWasSaidThenTeaches() throws {
        try withTakes(12) { job, mark in
            let eyes = try EyeNumbers(Data(contentsOf: URL(fileURLWithPath: job.takes[0].eyes)))
            func minutes() throws -> Double {
                guard case let .tooLittle(minutes, needed) = try quick(job, rate: 1e-4) else { return .infinity }
                #expect(needed >= LipLessonChooser.least && needed > minutes)
                return minutes
            }
            job.takes.removeLast(2)
            let whole = try minutes()
            #expect(whole > 1.7 && whole < 2)
            // The same film under another name is no second film: it would test what it taught.
            let copy = place.appendingPathComponent("copy.eyes"), first = job.takes[0]
            try eyes.data.write(to: copy)
            job.takes.append(LipLessonTake(id: "copy", date: first.date.addingTimeInterval(1e6), eyes: copy.path, said: first.said))
            #expect(abs(try minutes() - whole) < 1e-6)
            job.takes.removeLast()
            // Deleted meanwhile, corrected afterwards, another reader's, and cut off while it was written.
            try FileManager.default.removeItem(atPath: job.takes[0].eyes)
            job.takes[1] = LipLessonTake(id: job.takes[1].id, date: job.takes[1].date, eyes: job.takes[1].eyes, said: "so it is me")
            try EyeNumbers(reader: mark ^ 1, width: eyes.width, words: eyes.words, numbers: eyes.numbers(0..<eyes.pictures)).data
                .write(to: URL(fileURLWithPath: job.takes[2].eyes))
            try eyes.data.dropLast(2).write(to: URL(fileURLWithPath: job.takes[3].eyes))
            #expect(abs(try minutes() - 0.6 * whole) < 1e-6)
            #expect(!FileManager.default.fileExists(atPath: personal.path))
        }
    }
}

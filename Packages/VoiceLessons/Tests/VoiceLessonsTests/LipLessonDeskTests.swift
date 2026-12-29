import Foundation
import Testing
@testable import VoiceLessons

@Suite("What a lesson of the lips holds on the disk while its lines are read") struct LipLessonDeskTests {
    private func place() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lip-desk-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("PersonalLips", isDirectory: true)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test("A whole sitting becomes a job that the helper can teach and test from")
    func sitting() throws {
        let personal = place()
        defer { try? FileManager.default.removeItem(at: personal.deletingLastPathComponent()) }
        let desk = try LipLessonDesk(in: personal)
        var sitting = LipSitting(turn: 0)
        while let line = sitting.line {
            guard case let .counts(onlyTests) = sitting.read(line, isSeen: true) else { continue }
            let eyes = try EyeNumbers(
                reader: 7, width: 2, shown: line, said: 5..<160, numbers: (0..<340).map { Float($0 % 9) + Float(sitting.done) })
            try desk.lay(eyes, said: line, onlyTests: onlyTests, at: Date(timeIntervalSince1970: 1000))
        }
        let job = desk.job(reader: "/reader", current: "/part")
        #expect(try JSONDecoder().decode(LipLessonJob.self, from: JSONEncoder().encode(job)) == job)
        #expect(job.takes.count == 16 && job.takes.count { $0.onlyTests == true } == 4)
        #expect(job.personal == personal.path && job.reader == "/reader" && job.current == "/part")
        for (number, take) in job.takes.enumerated() {
            let eyes = try EyeNumbers(Data(contentsOf: URL(fileURLWithPath: take.eyes)))
            #expect(eyes.pictures == 170 && eyes.words.count == take.said.split(separator: " ").count)
            #expect(eyes.numbers(0..<1) == [Float(number + 1), Float(number + 2)])
        }
    }

    @Test("Only the person whose face it is can read it")
    func privacy() throws {
        let personal = place()
        defer { try? FileManager.default.removeItem(at: personal.deletingLastPathComponent()) }
        let desk = try LipLessonDesk(in: personal)
        try desk.lay(EyeNumbers(reader: 1, width: 1, words: [], numbers: [1]), said: "a line", onlyTests: false, at: Date())
        func mode(_ path: String) throws -> Int {
            try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber).intValue
        }
        #expect(try mode(personal.path) == 0o700 && mode(desk.takes[0].eyes) == 0o600)
        #expect(try mode(URL(fileURLWithPath: desk.takes[0].eyes).deletingLastPathComponent().path) == 0o700)
    }

    @Test("The lines go with the lesson, and what was learned stays")
    func clear() throws {
        let personal = place()
        defer { try? FileManager.default.removeItem(at: personal.deletingLastPathComponent()) }
        let desk = try LipLessonDesk(in: personal), learned = personal.appendingPathComponent("lips.json")
        try Data("{}".utf8).write(to: learned)
        let eyes = try EyeNumbers(reader: 1, width: 1, words: [], numbers: [1])
        try desk.lay(eyes, said: "a line", onlyTests: false, at: Date())
        let file = URL(fileURLWithPath: desk.takes[0].eyes)
        #expect(exists(file))
        // A crash leaves it, and the next lesson begins with nothing.
        #expect(try LipLessonDesk(in: personal).takes.isEmpty && !exists(file))
        try desk.lay(eyes, said: "a line", onlyTests: false, at: Date())
        desk.clear()
        #expect(desk.takes.isEmpty && !exists(personal.appendingPathComponent(LipLessonDesk.name)) && exists(learned))
    }
}

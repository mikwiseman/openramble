import Foundation
import LessonNet
import Testing
import VoiceLessons

@testable import ramble_lessons

private let environment = ProcessInfo.processInfo.environment

/// A lesson from the dictations to the verdict, with every model there is, only shorter.
///
/// MODEL is Ramble's model file, TEACHER the teacher's folder, COMPANY one with company.safetensors, SPEAKER weight.bin of the model that
/// tells voices apart, and OWN a folder with WAV files of one person. Without a graphics processor it takes a quarter of an hour.
@Suite(.enabled(if: ["MODEL", "TEACHER", "COMPANY", "SPEAKER", "OWN"].allSatisfy { environment[$0] != nil }))
struct WholeLessonTests {
    /// The folder for the version that learned does not exist yet.
    private func job() throws -> LessonJob {
        let files = FileManager.default, own = URL(fileURLWithPath: environment["OWN"]!)
        let names = try files.contentsOfDirectory(atPath: own.path).filter { $0.hasSuffix(".wav") }.sorted()
        let takes = names.enumerated().map { index, name in
            let path = own.appendingPathComponent(name).path
            // A day apart, so that some of them only test.
            return LessonTake(
                id: String(index), path: path, date: Date(timeIntervalSince1970: 1_790_000_000 + 86400 * Double(index)),
                seconds: Double(sound(at: path)!.count) / 16000)
        }
        let job = LessonJob(
            takes: takes + [LessonTake(id: "gone", path: "/nowhere.wav", date: Date(), seconds: 9)],
            model: environment["MODEL"]!, modelSum: "sum", current: environment["MODEL"], teacher: environment["TEACHER"]!,
            company: environment["COMPANY"]!, voices: environment["SPEAKER"]!, voice: nil,
            personal: files.temporaryDirectory.appendingPathComponent(UUID().uuidString).path)
        // Through JSON and back, as from the app.
        return try JSONDecoder().decode(LessonJob.self, from: JSONEncoder().encode(job))
    }

    @Test func fromDictationsToAVerdict() throws {
        let job = try job()
        defer { try? FileManager.default.removeItem(atPath: job.personal) }
        var steps: [LessonMessage.Step] = [], shares: [Double] = []
        var lesson = Lesson(job: job) { message in
            guard case let .working(step, share) = message else { return }
            if steps.last != step { (steps, shares) = (steps + [step], []) }
            #expect(share >= shares.last ?? 0 && share <= 1.0001)
            shares.append(share)
        }
        lesson.amounts = .init(taught: 0.7, least: 0.3, tested: 0.4, leastTested: 0.1)
        (lesson.recipe.passes, lesson.recipe.seeds) = (1, [1])
        let outcome = try lesson.run()
        print(outcome)
        #expect(steps == LessonMessage.Step.allCases)
        // So few words prove nothing, and a version that proves nothing must be gone.
        guard case let .notBetter(result) = outcome else { return #expect(Bool(false), "\(outcome)") }
        #expect(result.against == .fewWords)
        #expect(result.words > 20 && result.before == result.plain && result.plain < result.words / 2 && result.after < result.words / 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: job.personal).isEmpty)
    }

    @Test func withTooLittleNoTeacherHasToListen() throws {
        var heard: [LessonMessage.Step] = []
        let outcome = try Lesson(job: job()) { if case let .working(step, _) = $0 { heard.append(step) } }.run()
        guard case let .tooLittle(minutes, needed) = outcome else { return #expect(Bool(false), "\(outcome)") }
        #expect(minutes > 1 && minutes < needed && Set(heard) == [.voices])
    }
}

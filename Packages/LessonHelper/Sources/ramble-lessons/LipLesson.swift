import Foundation
import LessonNet
import MLX
import VoiceLessons

/// A whole lesson of the lips, from what the eyes gave for the dictations to a part that is used from then on, or to nothing.
///
/// What was said stays in this process. Out go counts, and the numbers of the part.
struct LipLesson {
    let job: LipLessonJob
    var recipe = LipRecipe()
    /// Whether a part stays after its exam. Tests with a made-up reader, which reads no lips, ask for less.
    var stays: (LipLessonResult) -> Bool = \.stays
    let tell: (LipLessonMessage) -> Void

    /// How the time is divided between learning and the exam, about.
    private static let learning = 0.9
    /// One sentence can't decide an exam alone: it counts at most this much.
    private static let worst = 6.0

    func run() throws -> LipLessonOutcome {
        let reader = URL(fileURLWithPath: job.reader), personal = PersonalFolder.lips(job.personal)
        tell(.working(share: 0))
        let ear = try LipEar(reader)
        var films: [Int: EyeNumbers] = [:], seen: Set<Data> = []
        let (minutes, chosen) = LipLessonChooser.choose(job.takes) { index in
            // The person may delete a dictation at any moment, and what another reader's eyes gave says nothing to this one.
            guard let data = FileManager.default.contents(atPath: job.takes[index].eyes), let eyes = try? EyeNumbers(data),
                  eyes.reader == ear.mark, eyes.width == ear.width,
                  // The same film under another name could test what it taught.
                  seen.insert(data).inserted else { return [] }
            let pieces = LipLessonChooser.pieces(take: index, said: job.takes[index].said, times: eyes.words, pictures: eyes.pictures)
            if !pieces.isEmpty { films[index] = eyes }
            return pieces
        }
        guard let chosen else { return .tooLittle(minutes: minutes, needed: LipLessonChooser.needed(minutes)) }

        // Before it learns, and never again after: if the person forgets their lips meanwhile, this folder is gone and stays gone.
        try personal.open()
        defer { personal.discard() }
        let film = { (piece: LipLessonChooser.Piece) in films[piece.take]!.numbers(piece.pictures) }
        let (part, tests, taught) = try learn(chosen.lessons, chosen.tests, film)
        guard tests.count >= LipLessonChooser.leastTests else { return .tooLittle(minutes: minutes, needed: LipLessonChooser.needed(minutes)) }

        let used = Set((chosen.lessons + chosen.tests).map { job.takes[$0.take].eyes })
        try check(used)
        do { try part.file(for: ear.mark).write(to: personal.candidate) } catch { throw LessonError.broken("personal-folder") }
        let sums = try exam(tests, film, ear, new: LipEar.Part(personal.candidate, for: ear))
        let result = LipLessonResult(
            taught: taught, tested: tests.reduce(0) { $0 + $1.piece.seconds } / 60, plain: sums[0], before: sums[1], after: sums[2],
            otherPlain: sums[3], otherAfter: sums[4])
        guard stays(result) else { return .notBetter(result) }
        try check(used)
        try personal.keep(base: LipPart.name(of: ear.mark))
        personal.deleteOthers()
        return .better(result)
    }

    /// A dictation that the person deleted while it taught may leave nothing behind. The next lesson goes without it.
    private func check(_ used: Set<String>) throws {
        guard used.allSatisfy(FileManager.default.fileExists(atPath:)) else { throw LessonError.broken("dictation-gone") }
    }

    /// A price that is no number stays none, and `LipLessonResult.stays` says no to it.
    static func counted(_ price: Double) -> Double { price.isNaN ? price : min(worst, price) }

    private typealias Test = (piece: LipLessonChooser.Piece, pieces: [Int])

    private func learn(
        _ lessons: [LipLessonChooser.Piece], _ tests: [LipLessonChooser.Piece], _ film: (LipLessonChooser.Piece) -> [Float]
    ) throws -> (part: LipPart, tests: [Test], minutes: Double) {
        defer { Memory.clearCache() }
        return try withError {
            let pupil = try LipPupil(reader: URL(fileURLWithPath: job.reader))
            var seconds = 0.0
            for lesson in lessons where pupil.learn(from: film(lesson), words: lesson.words) { seconds += lesson.seconds }
            let part = try pupil.train(recipe) { tell(.working(share: Self.learning * $0)) }
            return (part, tests.compactMap { test in pupil.pieces(of: test.words).map { (test, $0) } }, seconds / 60)
        }
    }

    /// The pictures of the sentences behind the one at `index`, just as many as it has: a mouth that says something else.
    static func others(_ index: Int, of films: [[Float]]) -> [Float] {
        let count = films[index].count
        var others: [Float] = []
        while others.count < count { for step in 1..<films.count { others += films[(index + step) % films.count].prefix(count - others.count) } }
        return others
    }

    /// By the app's own engine, so that what is judged is what the person would get. Gives the means in the order of
    /// `LipLessonResult`: the reader of everybody, the part in use, the new one, and with other lips everybody's and the new one.
    private func exam(
        _ tests: [Test], _ film: (LipLessonChooser.Piece) -> [Float], _ ear: LipEar, new: LipEar.Part
    ) throws -> [Double] {
        // Only the first lesson has no part before it. One that can't be read stays where it is: nothing is judged against less.
        let current = try job.current.map { try LipEar.Part(URL(fileURLWithPath: $0), for: ear) }
        let films = tests.map { film($0.piece) }
        var sums = [Double](repeating: 0, count: 5)
        for (index, test) in tests.enumerated() {
            let others = Self.others(index, of: films)
            let price = { Self.counted(try ear.price($0, test.pieces, with: $1)) }
            let shipped = try price(films[index], nil)
            let prices = try [
                shipped, current.map { try price(films[index], $0) } ?? shipped, price(films[index], new), price(others, nil), price(others, new),
            ]
            for part in prices.indices { sums[part] += prices[part] }
            tell(.working(share: Self.learning + (1 - Self.learning) * Double(index + 1) / Double(tests.count)))
        }
        return sums.map { $0 / Double(tests.count) }
    }
}

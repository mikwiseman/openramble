import Foundation
import LessonNet
import LessonTeacher
import MLX
import VoiceLessons

/// A whole lesson, from the dictations to a version that is used from then on, or to nothing.
///
/// What was said stays in this process. Out go counts, and numbers in a copy of the model.
struct Lesson {
    /// Minutes of speech.
    struct Amounts {
        /// Twenty that teach were as good as forty, and ten half as good; see research/voice-learning-2026-12/README.md.
        var taught = 21.0, least = 12.0
        /// Those that only test.
        var tested = 13.0, leastTested = 4.0
    }

    /// A part of a dictation, at most 20 seconds.
    struct Piece {
        let sound: [Float]
        /// What Ramble writes today.
        var plain = ""
        /// What the teacher heard, in the letters the model has.
        var right = ""

        var seconds: Double { Double(sound.count) / 16000 }
    }

    let job: LessonJob
    var amounts = Amounts()
    var recipe = Recipe()
    let tell: (LessonMessage) -> Void

    func run() throws -> LessonOutcome {
        let personal = PersonalFolder(root: URL(fileURLWithPath: job.personal, isDirectory: true))
        let pack = try CompanyPack(folder: URL(fileURLWithPath: job.company, isDirectory: true))
        let ear = try Ear(URL(fileURLWithPath: job.model))

        var (lessons, tests) = try ownPieces(ear)
        // Before the teacher listens for nothing, and again without what it wasn't sure of.
        if let tooLittle = tooLittle(lessons, tests) { return tooLittle }
        try hear(&lessons, &tests, ear)
        if let tooLittle = tooLittle(lessons, tests) { return tooLittle }
        let (taught, tested) = (Self.minutes(lessons), Self.minutes(tests))

        let numbers = try teach(lessons, pack.lessons)
        try personal.open()
        defer { personal.discard() }
        try ModelFold.write(numbers, from: URL(fileURLWithPath: job.model), to: personal.candidate)

        let (against, sum) = try test(tests, pack.tests, plain: ear, new: Ear(personal.candidate))
        let result = LessonResult(
            taught: taught, tested: tested, words: sum.words, plain: sum.plain, before: sum.before, after: sum.after, against: against)
        guard against == nil else { return .notBetter(result) }
        try personal.keep(base: job.modelSum)
        return .better(result)
    }

    static func minutes(_ pieces: [Piece]) -> Double { pieces.reduce(0) { $0 + $1.seconds } / 60 }

    private func tooLittle(_ lessons: [Piece], _ tests: [Piece]) -> LessonOutcome? {
        let (taught, tested) = (Self.minutes(lessons), Self.minutes(tests))
        guard taught < amounts.least || tested < amounts.leastTested else { return nil }
        // One dictation in five tests, so what is missing there takes five times as long.
        let share = 1 / Double(LessonChooser.oneIn)
        let missing = max((amounts.least - taught) / (1 - share), (amounts.leastTested - tested) / share)
        return .tooLittle(minutes: taught + tested, needed: taught + tested + missing)
    }

    // MARK: Voices

    /// The newest dictations in which the person is alone, cut into pieces. A little more than is needed, because some texts will not be believed.
    private func ownPieces(_ ear: Ear) throws -> (lessons: [Piece], tests: [Piece]) {
        tell(.working(.voices, share: 0))
        let voices = try VoiceEar(URL(fileURLWithPath: job.voices))
        let (lessons, tests) = LessonChooser.choose(job.takes, lessonMinutes: 3 * amounts.taught, testMinutes: 3 * amounts.tested)
        let voice = job.voice ?? LessonVoice.common((lessons + tests).filter { $0.seconds >= 5 }.prefix(60).compactMap { take in
            sound(at: take.path).flatMap(voices.voice).map { (take.seconds, $0) }
        })
        guard let voice, voice.count == 256 else { throw LessonError.broken("whose-voice") }
        let wanted = 1.15 * (amounts.taught + amounts.tested)
        var done = 0.0
        func pieces(_ takes: [LessonTake], until minutes: Double) throws -> [Piece] {
            var out: [Piece] = [], found = 0.0
            for take in takes where found < minutes {
                guard let sound = sound(at: take.path), let look = voices.look(at: sound, for: voice), LessonVoice.isAlone(look) else { continue }
                for piece in try ear.pieces(of: sound) where piece.count >= 16000 { out.append(Piece(sound: piece)) }
                found = Self.minutes(out)
                tell(.working(.voices, share: min(1, (done + found) / wanted)))
            }
            done += found
            return out
        }
        return (try pieces(lessons, until: 1.15 * amounts.taught), try pieces(tests, until: 1.15 * amounts.tested))
    }

    // MARK: Teacher

    /// Writes down what was said, twice: by Ramble as it is, and by the teacher. Pieces with a text that can't be believed go.
    private func hear(_ lessons: inout [Piece], _ tests: inout [Piece], _ ear: Ear) throws {
        let teacher = try Teacher(folder: URL(fileURLWithPath: job.teacher, isDirectory: true)), count = Double(lessons.count + tests.count)
        defer { Memory.clearCache() }
        var done = 0.0
        func heard(_ pieces: [Piece], until minutes: Double) throws -> [Piece] {
            var out: [Piece] = []
            for var piece in pieces {
                if Self.minutes(out) < minutes {
                    piece.plain = try ear.write(piece.sound)
                    let heard = try teacher.hear(piece.sound)
                    piece.right = LessonWords.lesson(heard.text, beside: piece.plain)
                    if heard.averageLogProbability >= -1, heard.temperature == 0,
                       LessonWords.doubt(piece.right, beside: piece.plain, seconds: piece.seconds) == nil { out.append(piece) }
                }
                done += 1
                tell(.working(.teacher, share: done / count))
            }
            return out
        }
        lessons = try heard(lessons, until: amounts.taught)
        tests = try heard(tests, until: amounts.tested)
    }

    // MARK: Lesson

    private func teach(_ lessons: [Piece], _ company: [CompanyPack.Clip]) throws -> [Float] {
        tell(.working(.lesson, share: 0))
        defer { Memory.clearCache() }
        return try withError {
            let pupil = try Pupil(model: URL(fileURLWithPath: job.model))
            // Getting ready takes about as long as one pass of thirty.
            let ready = 0.04, count = Double(lessons.count) * 2
            for (index, piece) in lessons.enumerated() {
                try pupil.learn(from: piece.sound, text: piece.right)
                tell(.working(.lesson, share: ready * Double(index) / count))
            }
            // As much of other people as of this one.
            var minutes = 0.0
            for clip in company where minutes < Self.minutes(lessons) {
                try pupil.keep(company: clip)
                minutes += clip.seconds / 60
                tell(.working(.lesson, share: ready * (0.5 + minutes / Self.minutes(lessons) / 2)))
            }
            return try pupil.train(recipe) { tell(.working(.lesson, share: ready + (1 - ready) * $0)) }
        }
    }

    // MARK: Test

    /// What speaks against the new version, on what taught nothing and with Voice Lock on.
    private func test(
        _ tests: [Piece], _ company: [CompanyPack.Clip], plain: Ear, new: Ear
    ) throws -> (against: LessonVerdict.Against?, sum: LessonVerdict.Piece) {
        // Only the first lesson has no incumbent. If it exists but cannot be
        // read, leave it in place rather than scoring against a weaker model.
        let current = try job.current.map { try Ear(URL(fileURLWithPath: $0)) }
        var lock = LessonVerdict.Lock()
        let count = Double(tests.count + company.count)
        var done = 0.0, runsAway = false
        func step() {
            done += 1
            tell(.working(.test, share: done / count))
        }
        let pieces = try tests.map { piece in
            defer { step() }
            let after = try new.write(piece.sound), before = try current?.write(piece.sound) ?? piece.plain
            lock.count(.dictation, plain: piece.plain, before: before, after: after)
            runsAway = runsAway || LessonVerdict.runsAway(after, beside: piece.right)
            let count = { LessonWords.wrong($0, beside: piece.right).wrong }
            return LessonVerdict.Piece(
                words: LessonWords.wrong("", beside: piece.right).words, plain: count(piece.plain), before: count(before), after: count(after))
        }
        for clip in company {
            // Every test clip in the public pack is speaker-conditioned.
            // A missing mark must not silently turn this into an unlocked test.
            guard let mark = clip.lock, mark.voice.allSatisfy(\.isFinite), mark.curve.allSatisfy(\.isFinite)
            else { throw LessonError.broken("company") }
            let shipped = try plain.write(clip.sound, lock: mark)
            let before = try current?.write(clip.sound, lock: mark) ?? shipped
            let after = try new.write(clip.sound, lock: mark)
            lock.count(clip.isEmpty ? .strangersOnly : .ownerControl, plain: shipped, before: before, after: after)
            step()
        }
        return (LessonVerdict.against(pieces, runsAway: runsAway, lock: lock), LessonVerdict.sum(pieces))
    }
}

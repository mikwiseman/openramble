import DictationCore
import Foundation
import LocalASR
import Observation
import VoiceLessons

/// "Let Ramble learn my lips": the person holds the dictation key and reads sixteen lines
/// aloud, and then this Mac learns from them for a minute or two.
///
/// Every line is an ordinary dictation, so the camera is on only while the key is
/// held. What it saw goes through the reader's eyes at once and is gone. Their
/// numbers wait in `LipLessonDesk` until the lesson is over or the page is left.
/// What is good enough the helper decides alone, as for the voice.
@MainActor
@Observable
final class LipLesson {
    /// The Mac, so that a test can bring its own.
    struct Surroundings {
        /// What the reader's eyes make of a film.
        var look: @Sendable (LipCropSequence) async -> LipRows?
        /// No line comes any more, and their memory goes back.
        var rest: @Sendable () -> Void
        var start: @MainActor (LipLessonJob) throws -> any LessonRun<LipLessonMessage>
        /// It has an end, once.
        var isOver: @MainActor (End) -> Void = { _ in }
        /// How long a film may come after its words.
        var patience = Duration.seconds(2)
    }

    enum Stage: Equatable {
        case reading
        /// From 0 to 1.
        case learning(Double)
        case over(End)
    }

    enum End: Equatable {
        case better
        /// It didn't pass its exam, and nothing has changed.
        case notBetter
        /// Too many lines weren't heard or seen.
        case tooLittle
        case failed
        /// The person went away.
        case left
    }

    private(set) var stage = Stage.reading
    private(set) var sitting: LipSitting
    /// What became of the line that was read last.
    private(set) var last: LipSitting.Answer?
    /// Whether the camera had the person in the picture then.
    private(set) var wasSeen = true

    @ObservationIgnored private let reader: String
    @ObservationIgnored private let lips: PersonalLips
    @ObservationIgnored private let desk: LipLessonDesk
    @ObservationIgnored private let surroundings: Surroundings
    /// Films whose words aren't here yet, and words whose film isn't.
    @ObservationIgnored private var films: [DictationSessionID: LipCutTakeSnapshot] = [:]
    @ObservationIgnored private var waiting: (take: FinishedTake, isTheirs: Bool)?
    @ObservationIgnored private var known: Set<DictationSessionID> = []
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var run: (any LessonRun<LipLessonMessage>)?

    /// - Parameters:
    ///   - turn: how many lessons were kept before this one (`LipSitting`).
    ///   - reader: the lip reader's file.
    init(turn: Int, reader: String, lips: PersonalLips, surroundings: Surroundings) throws {
        sitting = LipSitting(turn: turn)
        (self.reader, self.lips, self.surroundings) = (reader, lips, surroundings)
        desk = try LipLessonDesk(in: lips.root)
    }

    // MARK: - A line

    /// What the camera saw in a take, once its key came up.
    func saw(_ film: LipCutTakeSnapshot, in session: DictationSessionID) {
        guard stage == .reading else { return }
        // What was said into another app meanwhile has a film too, and nobody asks for it.
        if films.count > 1 { films = [:] }
        films[session] = film
        if waiting?.take.session == session { readWaiting() }
    }

    /// A take that was said into this page. A second text for the same one changes nothing.
    /// - Parameter isTheirs: Voice Lock could compare the voice. If it was another one, the take says so.
    func heard(_ take: FinishedTake, isTheirs: Bool) {
        guard stage == .reading, known.insert(take.session).inserted else { return }
        readWaiting()
        waiting = (take, isTheirs && !take.isOtherVoice && !take.voiceWasRefused)
        guard films[take.session] == nil else { return readWaiting() }
        Task { [weak self, surroundings, session = take.session] in
            try? await Task.sleep(for: surroundings.patience)
            guard let self, waiting?.take.session == session else { return }
            readWaiting()
        }
    }

    private func readWaiting() {
        guard let (take, isTheirs) = waiting else { return }
        waiting = nil
        let film = films.removeValue(forKey: take.session).flatMap {
            LipLessonFilm($0, lasting: take.duration ?? 0, words: take.words)
        }
        guard stage == .reading, let line = sitting.line else { return }
        // Somebody else's lips would make the reader worse for its owner, and no exam sees it.
        let answer = sitting.read(isTheirs ? take.text : "", isSeen: film != nil)
        (last, wasSeen) = (answer, film != nil)
        if case let .counts(onlyTests) = answer, let film { look(at: film, of: line, onlyTests: onlyTests) }
        if sitting.line == nil { learn() }
    }

    /// One after another, while the next line is read already.
    private func look(at film: LipLessonFilm, of line: String, onlyTests: Bool) {
        looking = Task { [weak self, looking, surroundings] in
            await looking?.value
            guard self?.isOver == false else { return }
            let rows = await surroundings.look(film.crops)
            guard let self, !isOver else { return }
            do {
                guard let rows else { throw LessonError.broken("lip-eyes") }
                let eyes = try EyeNumbers(
                    reader: rows.reader, width: rows.width, shown: line, said: film.said, numbers: rows.numbers
                )
                try desk.lay(eyes, said: line, onlyTests: onlyTests, at: Date())
            } catch { end(.failed) }
        }
    }

    // MARK: - The lesson

    private var isOver: Bool { if case .over = stage { true } else { false } }

    private func learn() {
        guard sitting.isEnough else { return end(.tooLittle) }
        stage = .learning(0)
        Task { [looking] in
            await looking?.value
            guard !isOver else { return }
            surroundings.rest()
            do {
                let run = try surroundings.start(desk.job(reader: reader, current: lips.file?.path))
                self.run = run
                var outcome: LipLessonOutcome?
                for await news in run.news {
                    switch news {
                    case let .said(.working(share)): if !isOver { stage = .learning(min(1, max(0, share))) }
                    case let .said(.done(last)): outcome = last
                    case .gone: break
                    }
                }
                end(End(outcome))
            } catch { end(.failed) }
        }
    }

    private func end(_ how: End) {
        guard !isOver else { return }
        stage = .over(how)
        run?.end()
        run = nil
        (films, waiting) = ([:], nil)
        surroundings.rest()
        desk.clear()
        surroundings.isOver(how)
    }

    /// Whoever goes away in the middle of it leaves nothing behind.
    func leave() { end(.left) }
}

extension LipLesson.End {
    /// Nil: the helper was gone before it said how it ended.
    init(_ outcome: LipLessonOutcome?) {
        self = switch outcome {
        case .better: .better
        case .notBetter: .notBetter
        case .tooLittle: .tooLittle
        case .failed, nil: .failed
        }
    }
}

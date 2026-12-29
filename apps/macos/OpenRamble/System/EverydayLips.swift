import DictationCore
import Foundation
import LocalASR
import Observation
import VoiceLessons

/// "Learn my lips": once the person has said yes, Ramble learns their mouth from what they dictate
/// anyway. Nobody sits down for it.
///
/// A dictation teaches only if its voice was the person's (`FinishedTake.mayTeachLips`) and the lips in the
/// picture said those words (`LipWitness`). What the camera saw goes through the reader's eyes once more and is
/// gone; their numbers wait in `LipLessonShelf`, and the words stay in History. `LipLessonNight` says when a
/// lesson comes, and the helper decides alone what is good enough.
@MainActor
@Observable
final class EverydayLips {
    /// The Mac, so that a test can bring its own.
    struct Surroundings {
        /// What the reader makes of a film and of the words that were heard in it.
        var look: @Sendable (LipCropSequence, String) async -> OreLipEyes.Testimony?
        /// Their memory goes back.
        var rest: @Sendable () -> Void
        /// What History has for this dictation now. Nil: nothing any more.
        var said: @MainActor (UUID) -> String?
        /// How the Mac is, and whether Ramble needs it itself.
        var night: @MainActor () -> LessonNight
        var start: @MainActor (LipLessonJob) throws -> any LessonRun<LipLessonMessage>
        /// Something was learned, or there is more or less that waits for it.
        var hasChanged: @MainActor () -> Void = {}
        /// How long a film may come after its words.
        var patience = Duration.seconds(2)
        /// How often a lesson that only waits for quiet looks again, and one that runs.
        var whileNear = Duration.seconds(60)
        var whileLearning = Duration.seconds(5)
        /// How often a film waits for the end of the next dictation.
        var whileBusy = Duration.seconds(1)
    }

    /// The last lesson that came to an end.
    private struct Last: Codable {
        let date: Date
        /// Minutes that it asked for, where it had too little.
        var needed = 0.0
    }

    static let lastKey = "lastLipLesson"

    /// Minutes that wait for a lesson.
    private(set) var minutes = 0.0
    private(set) var isLearning = false

    @ObservationIgnored let reader: String
    @ObservationIgnored private let lips: PersonalLips
    @ObservationIgnored private let shelf: LipLessonShelf
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let surroundings: Surroundings
    /// Films whose words aren't here yet, and words whose film isn't.
    @ObservationIgnored private var films: [DictationSessionID: LipCutTakeSnapshot] = [:]
    @ObservationIgnored private var waiting: [DictationSessionID: (take: FinishedTake, id: UUID)] = [:]
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var run: (any LessonRun<LipLessonMessage>)?
    /// The dictations that teach now.
    @ObservationIgnored private var taught: Set<UUID> = []
    @ObservationIgnored private var isOver = false

    /// - Parameter reader: the lip reader's file.
    init(reader: String, lips: PersonalLips, defaults: UserDefaults, surroundings: Surroundings) {
        (self.reader, self.lips, self.defaults, self.surroundings) = (reader, lips, defaults, surroundings)
        shelf = LipLessonShelf(in: lips.root)
        minutes = shelf.minutes().all
    }

    // MARK: - A dictation

    /// What the camera saw in a take, once its key came up.
    func saw(_ film: LipCutTakeSnapshot, in session: DictationSessionID) {
        guard !isOver else { return }
        if let (take, id) = waiting.removeValue(forKey: session) { return look(at: film, of: take, id) }
        films[session] = film
        // Most of them never get words that may teach.
        Task { [weak self, pause = surroundings.patience * 5] in
            try? await Task.sleep(for: pause)
            self?.films[session] = nil
        }
    }

    /// A dictation that went in and is in History under this name.
    /// - Parameter isTheirs: Voice Lock could compare the voice. If it was another one, the take says so.
    func filed(_ take: FinishedTake, as id: UUID, isTheirs: Bool) {
        let film = films.removeValue(forKey: take.session)
        guard !isOver, isTheirs, take.mayTeachLips else { return }
        if let film { return look(at: film, of: take, id) }
        waiting[take.session] = (take, id)
        Task { [weak self, pause = surroundings.patience] in
            try? await Task.sleep(for: pause)
            self?.waiting[take.session] = nil
        }
    }

    /// One after another, and never while the next one is said.
    private func look(at film: LipCutTakeSnapshot, of take: FinishedTake, _ id: UUID) {
        // As much as one lesson takes is enough until the next.
        guard shelf.minutes(since: last?.date).new < LipLessonChooser.most,
              let film = LipLessonFilm(film, lasting: take.duration ?? 0, words: take.words) else { return }
        looking = Task { [weak self, looking, surroundings] in
            await looking?.value
            while surroundings.night().isBusy, self?.isOver == false { try? await Task.sleep(for: surroundings.whileBusy) }
            guard self?.isOver == false, surroundings.said(id) != nil else { return }
            let told = await surroundings.look(film.crops, take.text)
            surroundings.rest()
            // It may have been deleted meanwhile, and so may everything.
            guard let self, !isOver, surroundings.said(id) != nil, let told, LipWitness.shows(seen: told.seen, blind: told.blind),
                  let eyes = try? EyeNumbers(
                      reader: told.rows.reader, width: told.rows.width, shown: take.text, said: film.said, numbers: told.rows.numbers
                  ) else { return }
            try? shelf.lay(eyes, of: id)
            count()
            look()
        }
    }

    private func count() {
        minutes = shelf.minutes().all
        surroundings.hasChanged()
    }

    /// Something in History was deleted or changed. Its numbers go at once, and a lesson that has it ends.
    /// - Parameter there: what is still in it.
    func historyChanged(to there: @autoclosure () -> Set<UUID>) {
        guard !isOver, minutes > 0 || run != nil else { return }
        let there = there(), before = minutes
        if !taught.isSubset(of: there) { run?.end() }
        shelf.keep(only: there)
        minutes = shelf.minutes().all
        if minutes != before { surroundings.hasChanged() }
    }

    // MARK: - When

    private var last: Last? { defaults.data(forKey: Self.lastKey).flatMap { try? JSONDecoder().decode(Last.self, from: $0) } }

    private var night: LipLessonNight {
        let last = last
        let (all, new) = shelf.minutes(since: last?.date)
        return LipLessonNight(
            mac: surroundings.night(), minutes: all, newMinutes: new,
            sinceLesson: last.map { max(0, Date().timeIntervalSince($0.date)) }, needed: last?.needed ?? 0
        )
    }

    /// Something changed that matters: a dictation ended, the display went dark, the Mac got its power.
    func look() {
        guard !isOver, run == nil, watch == nil, minutes > 0 else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled, let pause = await self?.next() { try? await Task.sleep(for: pause) }
            self?.watch = nil
        }
    }

    /// How long until the next look. Nil: until something happens.
    private func next() async -> Duration? {
        let night = night
        guard night.mayStart else { return night.isNear ? surroundings.whileNear : nil }
        await learn()
        return nil
    }

    // MARK: - The lesson

    private func learn() async {
        let takes = shelf.takes(said: surroundings.said)
        let job = LipLessonJob(takes: takes, reader: reader, current: lips.file?.path, personal: lips.root.path)
        guard !takes.isEmpty, let run = try? surroundings.start(job) else { return }
        (self.run, taught, isLearning) = (run, Set(takes.compactMap { UUID(uuidString: $0.id) }), true)
        let following = Task { [weak self, pause = surroundings.whileLearning] in
            var rests = false
            while !Task.isCancelled {
                self?.follow(run, &rests)
                try? await Task.sleep(for: pause)
            }
        }
        var outcome: LipLessonOutcome?
        for await news in run.news { if case let .said(.done(last)) = news { outcome = last } }
        following.cancel()
        (self.run, taught, isLearning) = (nil, [], false)
        // Ended by the app, or gone by itself: the next quiet hour tries it again.
        guard !isOver, let outcome else { return }
        var last = Last(date: Date())
        switch outcome {
        case let .tooLittle(_, needed): last.needed = needed
        case .better, .notBetter, .failed: break
        }
        defaults.set(try? JSONEncoder().encode(last), forKey: Self.lastKey)
        count()
    }

    /// Lets the helper work, holds it still or ends it, as the Mac allows.
    private func follow(_ run: any LessonRun<LipLessonMessage>, _ rests: inout Bool) {
        let duty = surroundings.night().duty
        if duty == .end { return run.end() }
        guard rests != (duty == .rest) else { return }
        rests.toggle()
        if rests { run.pause() } else { run.goOn() }
    }

    // MARK: - No more

    /// Ramble ends, and a lesson with it. What waited goes on waiting.
    func quit() {
        isOver = true
        run?.end()
    }

    /// Nothing is collected or learned from here on, and what waited for a lesson is gone. What was learned
    /// stays until "Forget".
    func leave() {
        isOver = true
        (films, waiting) = ([:], [:])
        watch?.cancel()
        run?.end()
        surroundings.rest()
        shelf.clear()
        minutes = 0
    }
}

import DictationCore
import Foundation
import Observation

/// The page that the lines are read into.
@MainActor
protocol ReadingPad: AnyObject {
    /// What is dictated now goes in there.
    var isEditorFocused: Bool { get }
}

/// Six short lines, held and read like any dictation, and then Ramble knows the person's voice,
/// their whisper and, where the lip reader is here already, their mouth (`OneReading`).
///
/// The camera is on only while the key is held. What it saw is read once and is gone.
@MainActor
@Observable
final class ReadingLesson {
    /// The Mac, so that a test can bring its own.
    struct Surroundings {
        /// The numbers of a voice. Nil where it couldn't be told.
        var voice: @Sendable ([Float]) async -> [Float]?
        /// Which microphone hears the lines.
        var microphone: @MainActor () -> String?
        /// What else is measured of a voice that is whole, out of all that was read aloud.
        var measured: @MainActor (VoiceLockProfile, [Float]) async -> VoiceLockProfile
        /// Whether it is on the disk now.
        var keepVoice: @MainActor (VoiceLockProfile, [Float]) -> Bool
        var keepWhisper: @MainActor (VoiceLockProfile) -> Bool
        /// What the lips of a take's film say. Nil where they couldn't be read.
        var lips: @Sendable (LipCropSequence, DictationSessionID) async -> String?
        /// They said the line that stood on the screen.
        var meetMouth: @MainActor () -> Void
        /// It has an end, once.
        var isOver: @MainActor (End) -> Void = { _ in }
    }

    enum Stage: Equatable { case reading, over(End) }

    enum End: Equatable {
        case done
        /// Too many lines didn't count.
        case notHeard
        /// The disk didn't take it.
        case notSaved
        /// The person went away.
        case left
    }

    private(set) var stage = Stage.reading
    private(set) var reading: OneReading
    /// Whose lips these are. Until then the camera looks while a line is read.
    private(set) var knowsMouth: Bool
    /// A line was read, and what became of it isn't known yet.
    var isJudging: Bool { waiting > 0 }

    private var waiting = 0
    @ObservationIgnored let surroundings: Surroundings
    @ObservationIgnored private var heard: Set<DictationSessionID> = []
    /// What was read aloud and counted.
    @ObservationIgnored private var aloud: [Float] = []
    /// Films whose line isn't judged yet, and lines whose film isn't here.
    @ObservationIgnored private var films: [DictationSessionID: LipCutTakeSnapshot] = [:]
    @ObservationIgnored private var lines: [DictationSessionID: (line: String, seconds: Double, words: [WordTimestamp])] = [:]
    @ObservationIgnored private var judging: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?

    init(_ reading: OneReading, knowsMouth: Bool, surroundings: Surroundings) {
        (self.reading, self.knowsMouth, self.surroundings) = (reading, knowsMouth, surroundings)
    }

    // MARK: - A line

    /// A take that was said into this page. A second text for the same one changes nothing.
    func heard(_ take: FinishedTake) {
        guard stage == .reading, heard.insert(take.session).inserted else { return }
        // One after another, however fast they are read.
        waiting += 1
        judging = Task { [judging] in
            await judging?.value
            await judge(take)
            waiting -= 1
        }
    }

    private func judge(_ take: FinishedTake) async {
        guard stage == .reading, let line = reading.line else { return }
        if await learn(from: take) {
            if !knowsMouth { lines[take.session] = (line, take.duration ?? 0, take.words) }
            look(at: take.session)
        } else {
            films[take.session] = nil
        }
        if stage == .reading, reading.way == nil { end(reading.isWhole ? .done : .notHeard) }
    }

    /// Whether the line counts.
    private func learn(from take: FinishedTake) async -> Bool {
        let before = reading, sound = take.sound ?? []
        let piece = await Task.detached(priority: .userInitiated) {
            before.piece(of: sound, heard: take.text, words: take.words)
        }.value
        guard stage == .reading else { return false }
        switch piece {
        case let .failure(why):
            _ = reading.miss(why)
            return false
        case let .success(piece):
            let voice = await surroundings.voice(piece.samples)
            guard stage == .reading else { return false }
            guard let voice else {
                _ = reading.miss(.nothing)
                return false
            }
            guard reading.learn(piece, embedding: voice, on: surroundings.microphone()) == .counts else { return false }
            await keep(piece, before: before)
            return true
        }
    }

    /// The voice is saved as soon as it is whole, so whoever stops before the whispers keeps it.
    private func keep(_ piece: OneReading.Piece, before: OneReading) async {
        if before.way == .aloud { aloud += piece.samples }
        guard let voice = reading.voice, voice != before.voice else { return }
        if before.way == .aloud {
            let whole = await surroundings.measured(voice, aloud)
            guard stage == .reading else { return }
            reading.complete(whole)
            if !surroundings.keepVoice(whole, aloud) { end(.notSaved) }
            aloud = []
        } else if !surroundings.keepWhisper(voice) {
            end(.notSaved)
        }
    }

    // MARK: - The mouth

    /// What the camera saw in a take, once its key came up.
    func saw(_ film: LipCutTakeSnapshot, in session: DictationSessionID) {
        guard looksOn else { return }
        // What was said into another app meanwhile has a film too, and nobody asks for it.
        if films.count > 1 { films = [:] }
        films[session] = film
        look(at: session)
    }

    private var looksOn: Bool { !knowsMouth && stage != .over(.left) }

    /// Nobody waits for it: the next line is read already.
    private func look(at session: DictationSessionID) {
        guard let (line, seconds, words) = lines[session], let film = films.removeValue(forKey: session) else { return }
        lines[session] = nil
        guard let film = LipLessonFilm(film, lasting: seconds, words: words) else { return }
        looking = Task { [weak self, looking, surroundings] in
            await looking?.value
            guard self?.looksOn == true else { return }
            let said = await surroundings.lips(film.crops, session)
            guard let self, looksOn, let said, OneReading.lipsSay(line, said) else { return }
            knowsMouth = true
            (films, lines) = ([:], [:])
            surroundings.meetMouth()
        }
    }

    // MARK: - The end

    private func end(_ how: End) {
        guard stage == .reading else { return }
        stage = .over(how)
        aloud = []
        surroundings.isOver(how)
    }

    /// The page is left. What was learned until then stays, and no lips are read any more.
    func leave() {
        end(.left)
        stage = .over(.left)
        (films, lines) = ([:], [:])
    }
}

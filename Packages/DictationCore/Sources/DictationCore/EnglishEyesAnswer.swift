import Foundation

/// What the second recognizer has read with the mouth. It holds a text and the sound
/// it may read again, so the camera can be let go before the cleaner is through.
struct EnglishEyesAnswer: Sendable {
    enum Reading { case withMouth, forHim, forEverybody }

    let seconds: Double
    /// Nothing where the guard could not say.
    let belief: EnglishEyesRule.Belief?
    /// Nothing where that wasn't read.
    let eyes: String?
    /// Whether somebody else is louder than he is. Only then the lips read the take,
    /// and where no mouth decides, the Lock does alone.
    let isDrownedOut: Bool
    let recordedVoice: LeadingEarSource.Voice
    let read: @Sendable (Reading) async -> String?

    /// Only an explicit silence from the matched helper can ask for review.
    /// Missing, late and low-quality pictures leave dictation alone.
    var checkSilence: (@Sendable () async -> Bool)?
    var offer: MixedMouthOffer?

    static func agrees(_ locked: String, _ room: String, seconds: Double) -> Bool {
        guard locked.utf8.count <= 8192, room.utf8.count <= 8192,
              EnglishEyesRule.says(locked, seconds: seconds),
              EnglishEyesRule.says(room, seconds: seconds) else { return false }
        let a = TaughtEnglish.keys(of: locked)
        let b = TaughtEnglish.keys(of: room)
        let longest = max(a.count, b.count)
        guard min(a.count, b.count) >= 8, longest <= 400 else { return false }
        return LeadingEar.distance(a, b) * 10 <= longest
    }

    /// What stands, or nothing where the lips have to be asked first.
    var choice: EnglishEyesRule.Choice? {
        if belief == .refused, isDrownedOut { return .voice }
        // A camera that failed has no say: as if there were none.
        guard let belief, belief != .refused, let eyes else { return .today }
        let known = EnglishEyesRule.choose(belief, eyes: eyes, lips: nil, seconds: seconds)
        guard isDrownedOut, known == .today else { return known }
        return belief == .unsure && TaughtEnglish.hasWords(eyes) ? .voice : nil
    }

    func decided(with lips: String?) -> EnglishEyesRule.Choice {
        guard let belief else { return .today }
        return choice ?? EnglishEyesRule.choose(belief, eyes: eyes ?? "", lips: lips, seconds: seconds)
    }

    /// The take, an empty one where he said nothing, or nothing where the first one's
    /// words stand.
    /// - Parameter lips: what that one read with the mouth, if it was asked.
    func text(lips: String?) async -> String? {
        guard choice != .today else { return nil }
        switch decided(with: lips) {
        case .eyes: return eyes
        case .lips: return lips
        case .silent: return ""
        case .voice, .today:
            guard let his = await read(.forHim) else { return nil }
            // Hearing nobody is an answer, too. Words nobody can have said are none.
            return EnglishEyesRule.says(his, seconds: seconds) ? his : TaughtEnglish.hasWords(his) ? nil : ""
        }
    }

    /// Something for a take that would stay empty: his words, where he is heard with
    /// the mouth and without it, or everybody's, where this mouth made the sound.
    func rescue(spoke: @Sendable () async -> Bool) async -> String? {
        guard belief == .refused || eyes != nil else { return nil }
        let withMouth = if let eyes { eyes } else { await read(.withMouth) }
        if let withMouth, EnglishEyesRule.says(withMouth, seconds: seconds), let his = await said(.forHim) { return his }
        // The visible speaker can be the stranger. After both personal readings
        // failed to recover words, sync alone cannot open the room microphone.
        guard !BlankTake.hearsOnlyABystander(recordedVoice) else { return nil }
        return await spoke() ? await said(.forEverybody) : nil
    }

    private func said(_ reading: Reading) async -> String? {
        await read(reading).flatMap { EnglishEyesRule.says($0, seconds: seconds) ? $0 : nil }
    }
}

/// The camera of one take, for the second recognizer. Where somebody else is heard in
/// the take it reads first, and whoever writes without the camera waits for it.
final class EnglishEyesTake: Sendable {
    /// What Voice 5.1 heard in the recorded take, with the Lock and without the mouth.
    let track = EnglishLockTrack()
    let reads: EnglishHelperReads
    let patience: Duration
    private let session: DictationSessionID
    private let provider: any TakeEncoderHintsProviding
    private let source: EnglishEyesSource

    init(
        session: DictationSessionID, provider: any TakeEncoderHintsProviding, source: EnglishEyesSource,
        expectsEnglish: Bool = false
    ) {
        (self.session, self.provider, self.source, patience) = (session, provider, source, source.patience)
        reads = EnglishHelperReads(expectsEnglish: expectsEnglish)
    }

    /// Two voices at once can leave the first one with words so broken that the system
    /// can't tell their language. After an English take the common words may, as for
    /// the lips.
    private func isEnglish(_ text: String, by hearing: SecondEarSource) -> Bool {
        !TaughtEnglish.hasWords(text) || hearing.isEnglish(text) || reads.expectsEnglish && EyesDoor.isEnglish(text)
    }

    /// The voices of a take in which somebody else is heard, so that the mouth is asked.
    static func voice(
        in samples: [Float], by leading: LeadingEnglishSource, scope: TakeScope? = nil
    ) async -> LeadingEarSource.Voice? {
        guard samples.count <= SecondEarSource.longestTake else { return nil }
        let resolved: LeadingEarSource.Voice?
        if let cached = await scope?.existingWhisperVoice(ranges: [samples.indices]),
           !cached.mark.isEmpty, !cached.lock.isEmpty, cached.lock.count.isMultiple(of: 4) {
            resolved = cached
        } else {
            resolved = await leading.voice?(samples)
        }
        guard let voice = resolved,
              !voice.mark.isEmpty, !voice.lock.isEmpty, voice.lock.count.isMultiple(of: 4),
              TaughtEnglish.hearsOthers(voice) else { return nil }
        return voice
    }

    /// Nothing where the camera has no say in the take: another language, nobody else
    /// in it, no face, a file that is missing, or a reading that failed.
    /// - Parameter sound: the half cleaned take, or the recorded one where that isn't there.
    func answer(
        _ samples: [Float], first: ASRResult, by hearing: SecondEarSource,
        cleaner: (any VoiceCleanerTakeRunning)? = nil,
        in sound: @escaping @Sendable () async -> [Float]
    ) async -> EnglishEyesAnswer? {
        guard first.usedSpeakerConditioning, let leading = hearing.leadingEnglish,
              reads.allows(first.text), isEnglish(first.text, by: hearing),
              let voice = await Self.voice(in: samples, by: leading, scope: hearing.scope), !Task.isCancelled,
              let pictures = await provider.englishMouth(final: true), pictures.session == session,
              let heard = track.sound(for: samples), let judge = await source.open(pictures.eyesSHA256),
              let offset = pictures.offset(for: 0), !Task.isCancelled else { return nil }
        let filmInput = source.recheck == nil ? nil : MeasurementBox<([Float], LeadingEarSource.Voice)>()
        let locked = source.reviewsSilence ? MeasurementBox<String>() : nil
        let read: @Sendable (EnglishEyesAnswer.Reading) async -> String? = { [source, reads] reading in
            guard !reads.isRevoked else { return nil }
            let sound = await sound()
            guard !reads.isRevoked else { return nil }
            guard reading != .forEverybody else { return await leading.readAnyway(sound, first.text, nil) }
            // What the Lock knows of the recorded take says nothing about another sound.
            guard let whom = sound == samples ? voice : await leading.voice?(sound), !Task.isCancelled, !reads.isRevoked else { return nil }
            guard reading == .forHim else {
                filmInput?.set((sound, whom))
                return await source.read(sound, first.text, whom, pictures, offset)
            }
            let value = await leading.readAnyway(sound, first.text, .known(whom))
            if let value, !Task.isCancelled, !reads.isRevoked { locked?.set(value) }
            return value
        }
        // Without enough of a face there is no mouth to believe.
        let belief = pictures.faceSteps < EnglishEyesRule.minimumFaceSteps ? .refused
            : pictures.score(by: judge, session: session, sound: heard)
                .map { EnglishEyesRule.belief($0, border: judge.border) }
        var eyes: String?
        if let belief, belief != .refused {
            reads.take()
            eyes = await read(.withMouth)
            guard !Task.isCancelled else { return nil }
        }
        var answer = EnglishEyesAnswer(
            seconds: Double(samples.count) / 16_000, belief: belief, eyes: eyes,
            isDrownedOut: EyesDoor.isOpen(EyesDoor.score(rows: voice.lock)),
            recordedVoice: voice,
            read: { [patience] reading in
                (try? await withTranscriptionDeadline(patience) { await read(reading) }) ?? nil
            }
        )
        if let locked, eyes == "", let belief, belief != .refused {
            let seconds = answer.seconds
            answer.checkSilence = { [reads] in
                guard !reads.isRevoked, !Task.isCancelled else { return false }
                let his = if let known = locked.get() { Optional(known) } else { await read(.forHim) }
                guard let his, !reads.isRevoked, !Task.isCancelled else { return false }
                if his.isEmpty { return true }
                // The comparison needs the recorded room, before cleaning or conditioning.
                guard his.utf8.count <= 8192, OtherVoice.wordCount(his) >= 8,
                      let room = await leading.readAnyway(samples, first.text, nil),
                      !reads.isRevoked, !Task.isCancelled else { return false }
                return EnglishEyesAnswer.agrees(his, room, seconds: seconds)
            }
        }
        if let check = source.recheck, belief == .unsure, judge.border == 0.95,
           let cleaner, cleaner.isOwnerValid, let eyes, EnglishEyesRule.says(eyes, seconds: answer.seconds),
           let (mixed, speaker) = filmInput?.get(), mixed.count == samples.count, mixed != samples,
           speaker.mark == voice.mark, MixedMouthCheck.complete(voice, frames: heard.frameCount),
           MixedMouthCheck.complete(speaker, frames: heard.frameCount) {
            let count = heard.frameCount
            answer.offer = MixedMouthOffer(words: eyes, samples: samples, check: check) { [reads, session] in
                guard !reads.isRevoked, !Task.isCancelled, check.isCurrent(), cleaner.isOwnerValid,
                      let verified = await cleaner.spokenMix(samples, used: mixed),
                      verified == speaker, !Task.isCancelled, !reads.isRevoked, check.isCurrent(),
                      let frames = await check.encode(mixed, speaker), frames.frameCount == count,
                      !reads.isRevoked, !Task.isCancelled, check.isCurrent(), cleaner.isOwnerValid else { return nil }
                return pictures.score(by: judge, session: session, sound: frames)
            }
        }
        if answer.choice == .today { reads.giveBack() }
        return answer
    }

    var assistsWhispers: Bool { source.whisperPermission != nil }

    /// Issued only for the independent, locked English answer. A missing
    /// reader, punctuation, ordinary retry or another recovery cannot qualify.
    struct Recovery: Sendable {
        let audio: String
        fileprivate let session: DictationSessionID
    }

    func recovery(
        _ text: String, language: SecondEar.Language, first: ASRResult, by hearing: SecondEarSource?
    ) -> Recovery? {
        guard source.refinesRecoveredWhispers, assistsWhispers,
              let pair = source.whisperSeparation, pair.strict, pair.isCurrent(),
              first.usedSpeakerConditioning, first.text.isEmpty, first.words.isEmpty,
              language == .english, reads.allows(first.text), reads.allows(text),
              let hearing, hearing.whisperVoice != nil, hearing.leadingEnglish?.followsVoices == true,
              hearing.tongue?.isOne(text) != true,
              OtherVoice.mayHold(spoken: text, isEnglish: hearing.isEnglish) else { return nil }
        return Recovery(audio: text, session: session)
    }

    /// Preserve only this take's aligned features across end(). Leave the ordinary
    /// camera reader closed for a whisper. The locked audio helper gets priority.
    func whisperOffer(
        _ samples: [Float], first: ASRResult, by hearing: SecondEarSource,
        cleaner: (any VoiceCleanerTakeRunning)? = nil, recovery: Recovery? = nil
    ) async -> EnglishWhisperOffer? {
        if let recovery {
            guard recovery.session == session, first.text.isEmpty, first.words.isEmpty,
                  source.refinesRecoveredWhispers, source.whisperSeparation?.strict == true else { return nil }
        }
        let audio = recovery?.audio ?? first.text
        guard let allowed = source.whisperPermission, first.usedSpeakerConditioning, reads.allows(first.text),
              reads.allows(audio), TaughtEnglish.hasWords(audio), isEnglish(audio, by: hearing),
              !samples.isEmpty, samples.count <= SecondEarSource.longestTake,
              hearing.leadingEnglish?.followsVoices == true, let listener = hearing.whisperVoice,
              let scope = hearing.scope, scope.id == session,
              let voice = await scope.whisperVoice(samples: samples, limit: hearing.limit(samples.count), by: listener),
              WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps).isActive,
              TaughtEnglish.hearsOthers(voice), !Task.isCancelled, !reads.isRevoked, await allowed(),
              let pictures = await provider.englishMouth(final: true), pictures.session == session,
              pictures.faceSteps >= EnglishEyesRule.minimumFaceSteps, let offset = pictures.offset(for: 0),
              let heard = track.sound(for: samples), !Task.isCancelled, !reads.isRevoked else { return nil }
        return EnglishWhisperOffer(samples: samples, patience: patience, allowed: allowed) { [reads, source, session] hint in
            guard !Task.isCancelled, !reads.isRevoked, await allowed(),
                  let judge = await source.open(pictures.eyesSHA256),
                  !Task.isCancelled, !reads.isRevoked,
                  EnglishWhisperGate.eligible(
                      voice, score: pictures.score(by: judge, session: session, sound: heard),
                      border: judge.border, faceSteps: pictures.faceSteps
                  ), !Task.isCancelled, !reads.isRevoked, await allowed() else { return nil }
            if let separation = source.whisperSeparation {
                guard let cleaner, cleaner.isOwnerValid, let mixed = await cleaner.exactWhisperMix(samples),
                      await separation.permits(
                          samples: samples, mixed: mixed, session: session, pictures: pictures,
                          judge: judge, frameCount: heard.frameCount, valid: {
                              guard !reads.isRevoked, cleaner.isOwnerValid else { return false }
                              return await allowed()
                          }
                      ) else { return nil }
            }
            guard !Task.isCancelled, !reads.isRevoked,
                  let result = await source.read(samples, hint, voice, pictures, offset),
                  !Task.isCancelled, !reads.isRevoked, await allowed() else { return nil }
            return result
        }
    }

    func end() { track.end() }
}

/// Optional alternative to a successful locked English whisper. Never changes the
/// audio run itself. Insertion still owns speaker, permission and deadline checks.
struct EnglishWhisperOffer: Sendable {
    let samples: [Float]
    let patience: Duration
    let allowed: EnglishEyesSource.WhisperPermission
    let read: @Sendable (String) async -> String?

    func improve(
        _ original: TextPipeline.Run, audio: String, hint: String, door: SecondReadingDoor,
        pipeline: any TextProcessing, scope: TakeScope
    ) async -> TextPipeline.Run? {
        let seconds = Double(samples.count) / 16_000
        guard door.allowsAll(of: samples.indices), original.output.command == nil,
              EnglishEyesRule.says(audio, seconds: seconds), !original.output.text.isEmpty else { return nil }
        return await scope.inTime(upTo: min(patience, .milliseconds(350))) {
            guard let proposal = await read(hint),
                  let words = door.admit(untimed: proposal, heard: samples.indices),
                  EnglishWhisperGate.allows(words, over: audio, seconds: seconds) else { return nil }
            let candidate = pipeline.run(words)
            guard SecondEarSource.mayReplace(original, of: audio, by: candidate),
                  LipWordCountGuard.default.allows(lipsText: candidate.output.text, withoutLipsText: original.output.text),
                  LipWordCountGuard.default.allows(lipsText: original.output.text, withoutLipsText: candidate.output.text)
            else { return nil }
            return candidate
        }
    }
}

/// The helper and the cleaner share one camera, even after capture ends.
/// Only the helper takes the English reading away from the ordinary reader.
final class EnglishHelperReads: @unchecked Sendable {
    private let lock = NSLock()
    private var isTaken = false
    private var revoked = false
    private var ruledOut = false
    let expectsEnglish: Bool

    /// Without the English helper the cleaner keeps its own wordless recovery.
    init(expectsEnglish: Bool = true) { self.expectsEnglish = expectsEnglish }

    func allows(_ text: String) -> Bool {
        !isRevoked && SecondEar.isLatinText(text) && (expectsEnglish || TaughtEnglish.hasWords(text))
    }

    @MainActor weak var writing: TakeWriting?
    @MainActor var cancelCleaner: (@Sendable () -> Void)?

    @MainActor func revoke() {
        lock.withLock { revoked = true }
        stopReading()
    }
    /// The text isn't one for the readers with a mouth. What the camera saw may
    /// still teach, until somebody switches it off.
    @MainActor func ruleOut() {
        lock.withLock { ruledOut = true }
        stopReading()
    }
    @MainActor private func stopReading() {
        writing?.cancelCamera()
        cancelCleaner?()
    }
    /// The readers with a mouth have no say in this take.
    var isRevoked: Bool { lock.withLock { revoked || ruledOut } }
    /// The camera was switched off, or its take given up.
    var isOff: Bool { lock.withLock { revoked } }
    func take() { lock.withLock { isTaken = true } }
    func giveBack() { lock.withLock { isTaken = false } }
    var isOpen: Bool { lock.withLock { revoked || ruledOut || !isTaken } }
}

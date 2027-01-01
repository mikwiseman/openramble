import DictationCore
import Foundation
import LocalASR

/// The optional lines on the card teach a voice, a whisper and a mouth.
extension AppState {
    /// The lines are dictations, so everything that a dictation needs is here.
    private var canReadLines: Bool {
        modelState.isReady && microphoneGranted && accessibilityGranted && hasVoiceModel
            && voiceLockStore?.isUnreadable != true
    }

    /// No Hebrew café track yet. A timed reading in the user's language also
    /// works if the key cannot send words to the pad.
    var canReadForCafe: Bool { canReadLines && !knowsVoice && L10n.shared.language != .hebrew }

    private var hasVoiceModel: Bool { diarizationModelState.isReady && diarizationModelDirectory != nil }

    /// Offer the lines while there is something to learn. Leaving them never
    /// changes either switch or prevents the person from trying again later.
    var offersReading: Bool {
        canReadLines && OneReading(known: activeVoiceLockProfile, gate: voiceLockGate) != nil
    }

    /// The same for "Only me". Its lines are in the person's own language, on the page of the voice.
    var onlyMeNeedsFirst: WindowRequest? { diarizationModelState.isReady && knowsVoice ? nil : .page(.teachVoice) }

    func turnOnOnlyMe() -> WindowRequest? {
        _ = writeOnlyMe(true)
        return onlyMeNeedsFirst
    }

    // MARK: The reading

    /// The lines are read now. They are dictations, and each of them teaches.
    var isReadingLines: Bool { readingLesson?.stage == .reading }

    /// How it ended. Without a lesson nothing was left to read, or something is missing for it.
    var readingEnd: ReadingLesson.End {
        if case let .over(end) = readingLesson?.stage { return end }
        return !offersReading && knowsVoice ? .done : .notHeard
    }

    /// The camera looks at whoever reads: the lip reader is here and doesn't know them yet.
    /// Whoever turns one of the two switches off meanwhile, in the menu, has shut it.
    var isReadingForLips: Bool {
        !isReadingCafeLesson && isReadingLines && readingLesson?.knowsMouth == false && isLipReadingSwitchActive && !lipsRest && lipReader != nil
            && LipsCamera(screenCameraPermission, isDictating: false) == .ready
    }

    func beginReading(forCafe: Bool = false) {
        guard readingLesson == nil, canReadLines, let folder = diarizationModelDirectory,
              let reading = OneReading(
                  known: activeVoiceLockProfile, gate: voiceLockGate,
                  spokenLines: forCafe ? (0..<4).map { VoiceTeachingStep.spoken.line(at: $0) } : [],
                  whisperedLines: forCafe ? (0..<4).map { VoiceTeachingStep.extra(.whispered).line(at: $0) } : []
              ) else { return }
        cancelVoiceOfferCheck()
        homeOffer = nil
        stopVoiceLockTeaching()
        let isFirst = !knowsVoice, input = preferredInputDeviceID
        let level = Task { await Self.inputLevel(of: input) }
        readingLesson = ReadingLesson(
            reading, knowsMouth: knowsVoice && resolvedLipTakeCoordinator().remembersMouth,
            surroundings: .init(
                voice: voiceOfSound ?? { [speakerDiarizer] in
                    await speakerDiarizer.voiceEmbedding(samples: $0, modelDirectory: folder)
                },
                microphone: { [weak self] in self.flatMap { $0.activeInputDeviceUID($0.preferredInputDeviceID) } },
                measured: { [speakerDiarizer] voice, read in
                    var voice = voice
                    // Turned up or down while they read, it says nothing.
                    let before = await level.value, now = await Self.inputLevel(of: input)
                    voice.keepInputLevel(now == before ? before : nil)
                    return await voice.likeItself(
                        speakerDiarizer.speakerConditioning(samples: read, profile: voice, modelDirectory: folder)
                    )
                },
                keepVoice: { [weak self] voice, read in
                    guard let self, saveVoice(voice) else { return false }
                    if forCafe { keepCafeLesson(read) }
                    isVoiceFromDictations = false
                    // Until now everything was heard, because no voice was known. It begins here
                    // and not at the end, so that nobody's "Everyone" is turned back afterwards.
                    if isFirst { voiceLockEnabled = true }
                    learnVoiceCleanerOwnerIfEnabled(from: read)
                    return true
                },
                keepWhisper: { [weak self] in self?.saveExtraVoiceMark($0) == true },
                lips: { [weak self] in await self?.sentence(onLips: $0, in: $1) },
                meetMouth: { [weak self] in
                    // A film may finish after a lesson that saved no voice.
                    guard let self, self.isReadingLines || self.knowsVoice else { return }
                    self.resolvedLipTakeCoordinator().meetMouth()
                },
                isOver: { [weak self] _ in self?.endReading() }
            )
        )
        // They hear like the voice page does: one microphone, as it is.
        tellMicrophonesOfTheVoice()
        if isReadingForLips, let lips = lipJoiner() { Task { await lips.wake() } }
    }

    /// It brought nothing, or no whisper.
    func beginReadingAgain() {
        readingLesson = nil
        beginReading(forCafe: isReadingCafeLesson)
    }

    /// The page is left. A voice that is whole was saved already. The camera was open for a line
    /// that nobody reads to the end now.
    func leaveReading() {
        if isReadingLines { cancelLipCameraCapture() }
        readingLesson?.leave()
        readingLesson = nil
    }

    private func endReading() {
        if !knowsVoice, resolvedLipTakeCoordinator().remembersMouth { forgetYourMouth() }
        tellMicrophonesOfTheVoice()
    }

    private func sentence(onLips crops: LipCropSequence, in session: DictationSessionID) async -> String? {
        guard let lips = lipJoiner() else { return nil }
        // The first look opens the reader's file, too.
        let read = await lips.look(LipLookRequest(crops: crops, sessionID: session, deadline: .seconds(20)))
        await lips.cancelTake(session: session)
        return read?.sentence
    }

    private var lipReader: LipReadingPolicy.LocalModelPath? { .init(lipReadingConfiguration().developerModelPath) }

    private func lipJoiner() -> (any LipPieceJoining)? { lipReader.map { resolvedLipJoiner(for: $0) } }
}

private extension VoiceLockProfile {
    /// How much the voice resembles itself in what was read, for "Only me" with a camera.
    func likeItself(_ heard: SpeakerConditioning?) -> VoiceLockProfile {
        var voice = self
        if let own = heard.flatMap({ LipVoiceMatchGate.VoiceLikeness(fddt: $0.fddt) }),
           let likeness = LipVoiceMatchGate.SeeingLockRule.enrollmentSelfLikeness(from: own) {
            voice.enrollmentSelfLikeness = likeness
        }
        return voice
    }
}

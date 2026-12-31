import DictationCore
import Foundation
import LocalASR

/// Post-dictation offer to teach Voice Lock ("Only me") or the whisper sample,
/// decided by `VoiceOfferPolicy`. It waits on Home, where one quiet line shows it, and
/// never comes to the window of the dictation.
extension AppState {
    /// What Home offers, while there is still something to offer.
    var shownHomeOffer: VoiceOffer? {
        guard let homeOffer else { return nil }
        let fits = switch homeOffer.kind {
        case .voice: !knowsVoice
        case .whisper, .firstWhisper: !hasWhisperedVoiceMark
        case .onlyMe: knowsVoice && !voiceLockEnabled
        case .betterEnglish, .betterRussian:
            homeOffer.kind.model.map { voicePack.model(for: $0) == .off } ?? false
        }
        return fits ? homeOffer : nil
    }

    /// The line is on the screen now, and only that counts as asked.
    func homeOfferWasSeen() {
        guard let homeOffer, !homeOfferIsSeen else { return }
        homeOfferIsSeen = true
        voiceOfferState.recordShown(homeOffer.kind, at: voiceOfferClock())
    }

    /// Whoever saw it and dictates on has answered.
    func homeOfferEndsWithTheNextTake() {
        if homeOfferIsSeen { homeOffer = nil }
    }

    func cancelVoiceOfferCheck() {
        voiceOfferRevision &+= 1
        voiceOfferTask?.cancel()
        voiceOfferTask = nil
    }

    /// Evaluates whether the finished dictation warrants offering the spoken
    /// voice lesson or "Only me" (when another voice was clearly heard and
    /// everybody is written), or was somebody's first whisper with the English model
    /// (`VoiceOfferKind.firstWhisper`). The offer to read an empty take again is
    /// decided by `isUntaughtWhisper(_:on:)`.
    ///
    /// Runs strictly after insertion on `.utility` priority and does zero work
    /// when rate limits, lifetime caps, active recordings, or an offer of today that
    /// nobody has seen yet already suppress it.
    func evaluateVoiceOfferAfterTake(samples: [Float], notice: DictationNotice?, of session: DictationSessionID? = nil) {
        cancelVoiceOfferCheck()
        // Whoever only tries something isn't asked for something else on top.
        guard !samples.isEmpty, !isPractice(session) else { return }
        let model = modelToOffer(after: session)
        guard isDiarizationModelAvailable || model != nil else { return }
        guard !isRecordingForVoiceOffer, !waitsUnseenToday else { return }
        // Where something went wrong, that is what the person has to think of.
        guard notice == nil || waitingWords?.isCopied == true else { return }
        let mayWhisper = model != nil || mayOfferFirstWhisper(for: session)
        let mayTeachVoice = VoiceOfferPolicy.eligibleKind(
            canTellVoices: isDiarizationModelAvailable,
            hasTaughtVoice: knowsVoice,
            hasWhisperedSample: hasWhisperedVoiceMark
        ) == .voice && VoiceOfferPolicy.canOffer(.voice, state: voiceOfferState, now: voiceOfferClock()) == nil
        let mayTurnOnOnlyMe = knowsVoice && !voiceLockEnabled && diarizationModelState.isReady
            && VoiceOfferPolicy.canOffer(.onlyMe, state: voiceOfferState, now: voiceOfferClock()) == nil
        let asksForVoices = mayTeachVoice || mayTurnOnOnlyMe
        guard mayWhisper || asksForVoices else { return }

        let bounded: [Float] = samples.count > VoiceOfferSignal.maximumAnalysisSamples
            ? Array(samples.prefix(VoiceOfferSignal.maximumAnalysisSamples))
            : samples
        let revision = voiceOfferRevision

        let countVoices: @Sendable ([Float]) async -> SpeakerVoiceCounts?
        if !asksForVoices {
            countVoices = { _ in nil }
        } else if let custom = voiceOfferCountVoices {
            countVoices = custom
        } else if diarizationModelState.isReady, let modelDir = diarizationModelDirectory {
            let diarizer = speakerDiarizer
            countVoices = { audio in
                await diarizer.countVoices(samples: audio, modelDirectory: modelDir)
            }
        } else {
            // Nobody can count voices yet. A whisper is still one.
            guard mayWhisper else { return }
            countVoices = { _ in nil }
        }

        voiceOfferTask = Task(priority: .utility) { @MainActor [weak self] in
            // First and by itself: counting voices takes longer, and the next take may end it.
            if mayWhisper {
                let sign = await Task.detached(priority: .utility) { VoiceOfferSignal.whisperSign(samples: bounded) }.value
                guard !Task.isCancelled, let self, self.voiceOfferRevision == revision else { return }
                if self.whispersHeard.isWhisper(sign, at: self.voiceOfferClock()) {
                    self.voiceOfferTask = nil
                    self.presentVoiceOfferIfAllowed(
                        anotherVoiceHeard: false, soundsWhispered: true, isFirstWhisper: model == nil,
                        lacksModel: model
                    )
                    return
                }
            }
            let counts = await Task.detached(priority: .utility) { await countVoices(bounded) }.value
            guard !Task.isCancelled, let self, self.voiceOfferRevision == revision else { return }
            self.voiceOfferTask = nil
            guard let counts, VoiceOfferSignal.anotherVoiceClearlyHeard(counts) else { return }
            self.presentVoiceOfferIfAllowed(anotherVoiceHeard: true, soundsWhispered: false)
        }
    }

    /// The language `session` was written in, where the better model for it could be here and
    /// isn't, and the person may be asked about it.
    private func modelToOffer(after session: DictationSessionID?) -> SecondEar.Language? {
        guard let session, let last = lastDictation, last.session == session,
              let language = SecondEar.language(of: last.insertedText, isEnglish: SecondEars.isEnglish),
              !secondEars.readyLanguages.contains(language),
              voicePack.canHave(voicePack.item(for: language)), voicePack.model(for: language) == .off,
              VoiceOfferPolicy.canOffer(.init(better: language), state: voiceOfferState, now: voiceOfferClock()) == nil
        else { return nil }
        return language
    }

    /// Whether `session` wrote English with the second model for somebody whose whisper
    /// isn't known, and they were never told.
    private func mayOfferFirstWhisper(for session: DictationSessionID?) -> Bool {
        guard writesEnglish, let session, let last = lastDictation, last.session == session else { return false }
        return VoiceOfferPolicy.mayOfferFirstWhisper(
            // It is offered once, so the lesson must be able to begin.
            canTellVoices: diarizationModelState.isReady, hasTaughtVoice: knowsVoice,
            hasWhisperedSample: hasWhisperedVoiceMark, isOnlyMe: voiceLockEnabled,
            writesEnglish: SecondEar.language(of: last.insertedText, isEnglish: SecondEars.isEnglish) == .english
        ) && VoiceOfferPolicy.canOffer(.firstWhisper, state: voiceOfferState, now: voiceOfferClock()) == nil
    }

    /// Whether an empty take on `microphone`, its input turned up to `level`, was a
    /// whisper Ramble was never taught. A take that only may have been one is kept
    /// in mind: the next one within the hour counts.
    func isUntaughtWhisper(_ samples: [Float], on microphone: String?, level: Double?) async -> Bool {
        guard !isRunningTakeDeleted, voiceLockEnabled, isDiarizationModelAvailable, knowsVoice, !hasWhisperedVoiceMark,
              !isOtherRecordingForVoiceOffer, UntaughtWhisperTake.hasEnoughDuration(samples: samples),
              let profile = voiceSample(on: microphone ?? VoiceLockProfileStore.deviceKey(for: activeVoiceLockDeviceUID))
        else { return false }
        let forgotten = timesWhisperForgotten
        guard let marks = await voice(in: samples)?.lock, !Task.isCancelled,
              timesWhisperForgotten == forgotten else { return false }
        let own = if let microphone, let level { ownLoudness(on: microphone, level: level) } else { Double?.none }
        let heard = UntaughtWhisperTake.evaluate(
            isVoiceLockOn: voiceLockEnabled, hasWhisperedMark: profile.hasWhisperedMark, samples: samples, fddt: marks,
            lesson: UntaughtWhisperTake.lesson(of: profile, on: microphone, sameInput: own, level: level)
        )
        guard heard.mayBeWhisper else { return false }
        let now = voiceOfferClock()
        defer { mayHaveWhisperedAt = now }
        return heard.offersLesson(at: now, lastTime: mayHaveWhisperedAt)
    }

    /// Offers the whisper lesson for the empty take `session`, whose recording is read
    /// again after it.
    func offerWhisperLesson(for session: DictationSessionID) {
        // The offer speaks of a recording in History, where nothing of a try is.
        guard voiceLockEnabled, !isPractice(session),
              presentVoiceOfferIfAllowed(anotherVoiceHeard: false, soundsWhispered: true) else { return }
        whisperOfferReadAgainSession = session
    }

    @discardableResult
    private func presentVoiceOfferIfAllowed(
        anotherVoiceHeard: Bool,
        soundsWhispered: Bool,
        isFirstWhisper: Bool = false,
        lacksModel: SecondEar.Language? = nil
    ) -> Bool {
        let context = VoiceOfferPolicy.Context(
            canTellVoices: isDiarizationModelAvailable,
            hasTaughtVoice: knowsVoice,
            hasWhisperedSample: hasWhisperedVoiceMark,
            anotherVoiceHeard: anotherVoiceHeard,
            soundsWhispered: soundsWhispered,
            isRecording: isOtherRecordingForVoiceOffer,
            isFirstWhisper: isFirstWhisper,
            isOnlyMe: voiceLockEnabled,
            lacksModel: lacksModel
        )
        guard case let .offer(kind) = VoiceOfferPolicy.decide(
            context: context, state: voiceOfferState, now: voiceOfferClock()
        ) else { return false }
        homeOffer = VoiceOffer(
            kind: kind, knowsVoice: knowsVoice, megabytes: kind.model.map { voicePack.megabytes(for: $0) } ?? 0
        )
        homeOfferMadeAt = voiceOfferClock()
        return true
    }

    /// Fetches the better model, or leads straight to `VoicePage` (spoken lesson or whisper lesson).
    func openVoiceOffer(_ kind: VoiceOfferKind) {
        cancelVoiceOfferCheck()
        homeOffer = nil
        switch kind {
        case .voice, .firstWhisper:
            pendingVoiceLockExtraMark = kind == .firstWhisper && knowsVoice ? .whispered : nil
            pendingWhisperReadAgainSession = nil
            whisperOfferReadAgainSession = nil
        case .whisper:
            pendingVoiceLockExtraMark = .whispered
            pendingWhisperReadAgainSession = whisperOfferReadAgainSession
            whisperOfferReadAgainSession = nil
        case .onlyMe:
            _ = turn(.onlyMe, on: true)
            return
        case .betterEnglish, .betterRussian:
            if let language = kind.model { switchOnModel(for: language) }
            return
        }
        requestedPlace = .page(.teachVoice)
    }

    private var isOtherRecordingForVoiceOffer: Bool {
        meetingState != .idle
            || screenRecordingCapture != nil
            || voiceLockTeachingSource != nil
            || gameCaptureActive
    }

    private var isRecordingForVoiceOffer: Bool {
        dictationState != .idle || isOtherRecordingForVoiceOffer
    }

    /// One of today that waits on Home is enough. Counting voices after every take costs more than that.
    private var waitsUnseenToday: Bool {
        guard shownHomeOffer != nil, !homeOfferIsSeen, let homeOfferMadeAt else { return false }
        return voiceOfferClock().timeIntervalSince(homeOfferMadeAt) < VoiceOfferPolicy.minimumInterval
    }
}

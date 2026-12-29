import AppKit
import DictationCore
import Foundation
import LocalASR

/// Post-dictation offer to teach Voice Lock ("Only me") or the whisper sample,
/// decided by `VoiceOfferPolicy` and presented quietly in `DictationOverlay`.
extension AppState {
    /// Detects macOS native full-screen spaces and presentation / kiosk modes
    /// (Keynote, PowerPoint, full-screen video talks) without Screen Recording
    /// permission or reading any window content.
    static func defaultIsOverFullScreenTalk() -> Bool {
        guard let app = NSApp else { return false }
        let options = app.currentSystemPresentationOptions
        return options.contains(.fullScreen)
            || options.contains(.hideMenuBar)
            || options.contains(.hideDock)
    }

    func cancelVoiceOfferCheck() {
        voiceOfferRevision &+= 1
        voiceOfferTask?.cancel()
        voiceOfferTask = nil
    }

    /// Evaluates whether the finished dictation warrants offering the spoken
    /// voice lesson (when no voice is taught yet and another voice was clearly
    /// heard), or was somebody's first whisper with the English model
    /// (`VoiceOfferKind.firstWhisper`). The offer to read an empty take again is
    /// decided by `isUntaughtWhisper(_:on:)`.
    ///
    /// Runs strictly after insertion on `.utility` priority and does zero work
    /// when rate limits, lifetime caps, full-screen talks, or active recordings
    /// already suppress the offer.
    func evaluateVoiceOfferAfterTake(samples: [Float], notice: DictationNotice?, of session: DictationSessionID? = nil) {
        cancelVoiceOfferCheck()
        // Whoever only tries something isn't asked for something else on top.
        guard !samples.isEmpty, !isPractice(session) else { return }
        let model = modelToOffer(after: session)
        guard isDiarizationModelAvailable || model != nil else { return }
        guard !isRecordingForVoiceOffer, !isOverFullScreenTalk() else { return }
        guard !isOverlayBusyForVoiceOffer(notice: notice) else { return }
        let mayWhisper = model != nil || mayOfferFirstWhisper(for: session)
        let mayTeachVoice = VoiceOfferPolicy.eligibleKind(
            canTellVoices: isDiarizationModelAvailable,
            hasTaughtVoice: knowsVoice,
            hasWhisperedSample: hasWhisperedVoiceMark
        ) == .voice && VoiceOfferPolicy.canOffer(.voice, state: voiceOfferState, now: voiceOfferClock()) == nil
        guard mayWhisper || mayTeachVoice else { return }

        let bounded: [Float] = samples.count > VoiceOfferSignal.maximumAnalysisSamples
            ? Array(samples.prefix(VoiceOfferSignal.maximumAnalysisSamples))
            : samples
        let revision = voiceOfferRevision

        let countVoices: @Sendable ([Float]) async -> SpeakerVoiceCounts?
        if !mayTeachVoice {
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
                        lacksModel: model, notice: notice
                    )
                    return
                }
            }
            let counts = await Task.detached(priority: .utility) { await countVoices(bounded) }.value
            guard !Task.isCancelled, let self, self.voiceOfferRevision == revision else { return }
            self.voiceOfferTask = nil
            guard let counts, VoiceOfferSignal.anotherVoiceClearlyHeard(counts) else { return }
            self.presentVoiceOfferIfAllowed(
                anotherVoiceHeard: true,
                soundsWhispered: false,
                notice: notice
            )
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
    /// whisper Ramble was never taught, and the lesson may be offered for it now. A take that only may have been one is kept
    /// in mind: the next one within the hour counts.
    func isUntaughtWhisper(_ samples: [Float], on microphone: String?, level: Double?) async -> Bool {
        guard voiceLockEnabled, isDiarizationModelAvailable, knowsVoice, !hasWhisperedVoiceMark,
              !isOtherRecordingForVoiceOffer, !isOverFullScreenTalk(), !isOverlayBusyForVoiceOffer(notice: nil),
              UntaughtWhisperTake.hasEnoughDuration(samples: samples),
              VoiceOfferPolicy.canOffer(.whisper, state: voiceOfferState, now: voiceOfferClock()) == nil,
              let profile = voiceSample(on: microphone ?? VoiceLockProfileStore.deviceKey(for: activeVoiceLockDeviceUID))
        else { return false }
        guard let marks = await voice(in: samples)?.lock, !Task.isCancelled else { return false }
        let own = if let microphone, let level { ownLoudness(on: microphone, level: level) } else { Double?.none }
        let heard = UntaughtWhisperTake.evaluate(
            isVoiceLockOn: voiceLockEnabled, hasWhisperedMark: profile.hasWhisperedMark, samples: samples, fddt: marks,
            lesson: UntaughtWhisperTake.lesson(of: profile, on: microphone, sameInput: own)
        )
        guard heard.mayBeWhisper else { return false }
        let now = voiceOfferClock()
        defer { mayHaveWhisperedAt = now }
        return heard.offersLesson(at: now, lastTime: mayHaveWhisperedAt)
    }

    /// Offers the whisper lesson for the empty take `session`, whose recording is read
    /// again after it. `false` where the small window has something else to say.
    func offerWhisperLesson(for session: DictationSessionID) -> Bool {
        // The offer speaks of a recording in History, where nothing of a try is.
        guard voiceLockEnabled, !isPractice(session),
              presentVoiceOfferIfAllowed(anotherVoiceHeard: false, soundsWhispered: true, notice: nil)
        else { return false }
        whisperOfferReadAgainSession = session
        return true
    }

    /// A whisper waits for a click. The numbers of its voice are looked up now, so that
    /// "Learn it from this one" can come with the words. They stay in memory and the sound
    /// doesn't: it is gone with this look.
    func keepWhisperToLearn(_ samples: [Float], of session: DictationSessionID, on microphone: String?) {
        forgetWhisperToLearn()
        guard voiceLockEnabled, knowsVoice, !hasWhisperedVoiceMark, diarizationModelState.isReady,
              let folder = diarizationModelDirectory else { return }
        let voiceOf: @Sendable ([Float]) async -> [Float]? = voiceOfSound ?? { [speakerDiarizer] samples in
            await speakerDiarizer.voiceEmbedding(samples: samples, modelDirectory: folder)
        }
        let generation = voiceLockResetGeneration
        whisperToLearnTask = Task(priority: .utility) { @MainActor [weak self] in
            let stats = await Task.detached(priority: .utility) { WhisperFromTake.heard(in: samples) }.value
            guard !Task.isCancelled, WhisperFromTake.isEnough(stats),
                  let embedding = await voiceOf(samples), !Task.isCancelled,
                  let self, self.voiceLockResetGeneration == generation else { return }
            self.whisperToLearn = WhisperToLearn(
                session: session, microphone: microphone, embedding: embedding, stats: stats
            )
        }
    }

    func forgetWhisperToLearn() {
        whisperToLearnTask?.cancel()
        whisperToLearnTask = nil
        whisperToLearn = nil
        offersWhisperOfTake = false
    }

    /// The voice with the whisper of that take, where it says enough and none is known yet.
    private func voiceKnowing(_ whisper: WhisperToLearn) -> VoiceLockProfile? {
        guard voiceLockEnabled, !hasWhisperedVoiceMark, deletionProblems[.forgetMyVoice] != .stuck,
              let voice = voiceSample(
                  on: whisper.microphone ?? VoiceLockProfileStore.deviceKey(for: activeVoiceLockDeviceUID)
              ) else { return nil }
        return WhisperFromTake.learned(whisper.embedding, stats: whisper.stats, by: voice, gate: voiceLockGate)
    }

    /// Offers to learn the whisper after the person put in one that had waited for their
    /// click. Voice Lock misses whispers beside others where it only knows the ordinary voice,
    /// and hardly any once it knows this one. It can learn it from the very `session` they put
    /// in, or else from a lesson. `false` where nothing was offered.
    func offerToLearnTheWhisper(of session: DictationSessionID? = nil) -> Bool {
        guard voiceLockEnabled, knowsVoice, !hasWhisperedVoiceMark else {
            forgetWhisperToLearn()
            return false
        }
        whisperOfferReadAgainSession = nil
        if whisperToLearn.map({ $0.session != session || voiceKnowing($0) == nil }) ?? true { forgetWhisperToLearn() }
        let isFirst = VoiceOfferPolicy.canOffer(.firstWhisper, state: voiceOfferState, now: voiceOfferClock()) == nil
        guard presentVoiceOfferIfAllowed(
            anotherVoiceHeard: false, soundsWhispered: true, isFirstWhisper: isFirst,
            fromTake: whisperToLearn != nil, notice: nil
        ) else {
            forgetWhisperToLearn()
            return false
        }
        return true
    }

    /// The person pressed "Learn it from this one". `false` where that isn't possible any
    /// more: then the lesson opens instead, so no press is for nothing.
    private func learnTheWhisperOfTheTake() -> Bool {
        defer { forgetWhisperToLearn() }
        guard offersWhisperOfTake, let whisper = whisperToLearn, let voice = voiceKnowing(whisper),
              saveExtraVoiceMark(voice) else { return false }
        waitingPresenter?.showOutcome(.knowsWhisper)
        return true
    }

    @discardableResult
    private func presentVoiceOfferIfAllowed(
        anotherVoiceHeard: Bool,
        soundsWhispered: Bool,
        isFirstWhisper: Bool = false,
        lacksModel: SecondEar.Language? = nil,
        fromTake: Bool = false,
        notice: DictationNotice?
    ) -> Bool {
        let now = voiceOfferClock()
        let context = VoiceOfferPolicy.Context(
            canTellVoices: isDiarizationModelAvailable,
            hasTaughtVoice: knowsVoice,
            hasWhisperedSample: hasWhisperedVoiceMark,
            anotherVoiceHeard: anotherVoiceHeard,
            soundsWhispered: soundsWhispered,
            isOverFullScreenTalk: isOverFullScreenTalk(),
            isRecording: isRecordingForVoiceOffer,
            isOverlayBusy: isOverlayBusyForVoiceOffer(notice: notice),
            isFirstWhisper: isFirstWhisper,
            lacksModel: lacksModel
        )
        guard case let .offer(kind) = VoiceOfferPolicy.decide(
            context: context,
            state: voiceOfferState,
            now: now
        ) else {
            return false
        }
        let offer = VoiceOffer(
            kind: kind, knowsVoice: knowsVoice, learnsFromTake: fromTake, megabytes: kind.model.map { voicePack.megabytes(for: $0) } ?? 0
        )
        guard voiceOfferPresenter?.showVoiceOffer(offer) == true else { return false }
        offersWhisperOfTake = fromTake
        voiceOfferState.recordShown(kind, at: now)
        return true
    }

    /// Fetches the better model, learns the whisper from the take it was offered with, or leads straight to
    /// `VoicePage` (spoken lesson or whisper lesson).
    func openVoiceOffer(_ kind: VoiceOfferKind) {
        cancelVoiceOfferCheck()
        if offersWhisperOfTake, learnTheWhisperOfTheTake() { return }
        switch kind {
        case .voice, .firstWhisper:
            pendingVoiceLockExtraMark = kind == .firstWhisper && knowsVoice ? .whispered : nil
            pendingWhisperReadAgainSession = nil
            whisperOfferReadAgainSession = nil
        case .whisper:
            pendingVoiceLockExtraMark = .whispered
            pendingWhisperReadAgainSession = whisperOfferReadAgainSession
            whisperOfferReadAgainSession = nil
        case .betterEnglish, .betterRussian:
            if let language = kind.model { switchOnModel(for: language) }
            waitingPresenter?.showOutcome(.modelComes)
            return
        }
        requestedPlace = .page(.teachVoice)
    }

    /// Records an explicit "Not now" click on the offer card (after two, that
    /// offer never appears again).
    func dismissVoiceOfferAsNotNow(_ kind: VoiceOfferKind) {
        if kind == .whisper {
            whisperOfferReadAgainSession = nil
        }
        forgetWhisperToLearn()
        voiceOfferState.recordNotNow(kind)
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

    private func isOverlayBusyForVoiceOffer(notice: DictationNotice?) -> Bool {
        if let waiting = waitingWords {
            return !(waiting.isCopied && !waiting.isLesson && waiting.note == nil)
        }
        if notice != nil {
            return true
        }
        return false
    }
}

/// What Ramble would keep of a whisper that waits for a click, if the person says so.
struct WhisperToLearn {
    let session: DictationSessionID
    let microphone: String?
    let embedding: [Float]
    let stats: VoiceLockAudioStats
}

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
        guard !samples.isEmpty else { return }
        guard isDiarizationModelAvailable else { return }
        guard !isRecordingForVoiceOffer, !isOverFullScreenTalk() else { return }
        guard !isOverlayBusyForVoiceOffer(notice: notice) else { return }
        let mayWhisper = mayOfferFirstWhisper(for: session)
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
            return
        }

        voiceOfferTask = Task(priority: .utility) { @MainActor [weak self] in
            // First and by itself: counting voices takes longer, and the next take may end it.
            if mayWhisper {
                let sign = await Task.detached(priority: .utility) { VoiceOfferSignal.whisperSign(samples: bounded) }.value
                guard !Task.isCancelled, let self, self.voiceOfferRevision == revision else { return }
                if self.whispersHeard.isWhisper(sign, at: self.voiceOfferClock()) {
                    self.voiceOfferTask = nil
                    self.presentVoiceOfferIfAllowed(
                        anotherVoiceHeard: false, soundsWhispered: true, isFirstWhisper: true, notice: notice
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
        guard voiceLockEnabled, presentVoiceOfferIfAllowed(anotherVoiceHeard: false, soundsWhispered: true, notice: nil)
        else { return false }
        whisperOfferReadAgainSession = session
        return true
    }

    /// Offers the whisper lesson after the person put in a whisper that had waited for their
    /// click. Voice Lock misses whispers beside others where it only knows the ordinary voice,
    /// and hardly any once it knows this one. `false` where nothing was offered.
    func offerToLearnTheWhisper() -> Bool {
        guard voiceLockEnabled, knowsVoice, !hasWhisperedVoiceMark else { return false }
        whisperOfferReadAgainSession = nil
        let isFirst = VoiceOfferPolicy.canOffer(.firstWhisper, state: voiceOfferState, now: voiceOfferClock()) == nil
        return presentVoiceOfferIfAllowed(
            anotherVoiceHeard: false, soundsWhispered: true, isFirstWhisper: isFirst, notice: nil
        )
    }

    @discardableResult
    private func presentVoiceOfferIfAllowed(
        anotherVoiceHeard: Bool,
        soundsWhispered: Bool,
        isFirstWhisper: Bool = false,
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
            isFirstWhisper: isFirstWhisper
        )
        guard case let .offer(kind) = VoiceOfferPolicy.decide(
            context: context,
            state: voiceOfferState,
            now: now
        ) else {
            return false
        }
        guard voiceOfferPresenter?.showVoiceOffer(VoiceOffer(kind: kind, knowsVoice: knowsVoice)) == true else { return false }
        voiceOfferState.recordShown(kind, at: now)
        return true
    }

    /// Leads straight to `VoicePage` (spoken lesson or whisper lesson).
    func openVoiceOffer(_ kind: VoiceOfferKind) {
        cancelVoiceOfferCheck()
        switch kind {
        case .voice, .firstWhisper:
            pendingVoiceLockExtraMark = kind == .firstWhisper && knowsVoice ? .whispered : nil
            pendingWhisperReadAgainSession = nil
            whisperOfferReadAgainSession = nil
        case .whisper:
            pendingVoiceLockExtraMark = .whispered
            pendingWhisperReadAgainSession = whisperOfferReadAgainSession
            whisperOfferReadAgainSession = nil
        }
        requestedPlace = .page(.teachVoice)
    }

    /// Records an explicit "Not now" click on the offer card (after two, that
    /// offer never appears again).
    func dismissVoiceOfferAsNotNow(_ kind: VoiceOfferKind) {
        if kind == .whisper {
            whisperOfferReadAgainSession = nil
        }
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

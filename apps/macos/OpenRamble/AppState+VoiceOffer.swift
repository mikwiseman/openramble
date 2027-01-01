import DictationCore
import Foundation
import LocalASR

/// Post-dictation offer to teach Voice Lock ("Only me"), the whisper sample, or
/// a better speech model, decided by `VoiceOfferPolicy` and `RussianModelOfferPolicy`.
/// It waits on Home, where one quiet line shows it, and never comes to the window
/// of the dictation.
extension AppState {
    /// What Home offers, while there is still something to offer.
    var shownHomeOffer: VoiceOffer? {
        guard let homeOffer, !isRecordingForVoiceOffer, !isSystemAudioIntroPresented,
              !isScreenRecordingSetupPresented, screenRecordingHint != .showing,
              homeOfferIsSeen || VoiceOfferPolicy.canOffer(homeOffer.kind, state: voiceOfferState, now: voiceOfferClock()) == nil
        else { return nil }
        let fits = switch homeOffer.kind {
        case .voice: !knowsVoice && isDiarizationModelAvailable && !hasUnreadableVoiceProfile
        case .lips: canSuggestLips
        case .whisper: !hasWhisperedVoiceMark && isVoiceLockActive
        case .firstWhisper: !hasWhisperedVoiceMark && (!knowsVoice || isVoiceLockActive)
        case .onlyMe: knowsVoice && !voiceLockEnabled && diarizationModelState.isReady
        case .betterEnglish, .betterRussian:
            homeOffer.kind.model.map { isModelOfferStillAvailable(for: $0) } ?? false
        }
        return fits ? homeOffer : nil
    }

    /// The line is on the screen now, and only that counts as asked.
    func homeOfferWasSeen() {
        guard let homeOffer = shownHomeOffer, !homeOfferIsSeen else { return }
        if homeOffer.kind == .lips { tried(.lips) }
        if homeOffer.kind == .voice || homeOffer.kind == .onlyMe { tried(.onlyMe) }
        visibleTry = nil
        homeOfferIsSeen = true
        voiceOfferState.recordShown(homeOffer.kind, at: voiceOfferClock())
    }

    /// Whoever saw it and dictates on has answered.
    func homeOfferEndsWithTheNextTake() {
        if homeOfferIsSeen { homeOffer = nil }
    }

    /// The person pressed "Not now" on Home's offer: clear it and respect the answer.
    func dismissVoiceOffer(_ kind: VoiceOfferKind) {
        cancelVoiceOfferCheck()
        homeOffer = nil
        voiceOfferState.recordNotNow(kind, at: voiceOfferClock())
    }

    func cancelVoiceOfferCheck() {
        voiceOfferRevision &+= 1
        voiceOfferTask?.cancel()
        voiceOfferTask = nil
    }

    /// Evaluates whether the finished dictation warrants offering the Russian
    /// speech model (`RussianModelOfferPolicy`), the spoken voice lesson or
    /// "Only me", or a whisper offer (`VoiceOfferPolicy`). The offer to read an
    /// empty take again is decided by `isUntaughtWhisper(_:on:)`.
    ///
    /// Runs strictly after insertion on `.utility` priority and does zero work
    /// when rate limits, lifetime caps, active recordings, or an offer of today that
    /// nobody has seen yet already suppress it.
    func evaluateVoiceOfferAfterTake(samples: [Float], notice: DictationNotice?, of session: DictationSessionID? = nil) {
        cancelVoiceOfferCheck()
        // Whoever only tries something isn't asked for something else on top.
        guard !samples.isEmpty, !isPractice(session) else { return }
        // Where something went wrong, that is what the person has to think of.
        guard notice == nil || waitingWords?.isCopied == true else { return }

        let completedText = session.flatMap { id in
            lastDictation?.session == id ? lastDictation?.insertedText : nil
        }
        let isRussianTake = completedText.map(RussianModelOfferPolicy.isRussianDictation) ?? false
        if let completedText {
            RussianModelOfferPolicy.recordRussianDictation(
                text: completedText,
                canRunModel: canRunRussianModel,
                modelStatus: russianModelStatus(),
                state: &voiceOfferState
            )
        }

        let mayOfferRussian = RussianModelOfferPolicy.isEligibleBeforeDiskCheck(
            context: russianModelOfferContext(isRussianTake: isRussianTake, availableDiskBytes: nil),
            state: voiceOfferState,
            now: voiceOfferClock()
        )
        let model = modelToOffer(after: session)
        guard isDiarizationModelAvailable || model != nil || mayOfferRussian else { return }
        guard !isRecordingForVoiceOffer, !waitsUnseenToday else { return }
        let checkLips = VoiceOfferPolicy.canOffer(.lips, state: voiceOfferState, now: voiceOfferClock()) == nil
            && completedText != nil && lipReadingBuildEnabled && voicePack.isMacBook && !hasUsedLips
        let mayWhisper = checkLips || model != nil || mayOfferFirstWhisper(for: session)
        let mayTeachVoice = VoiceOfferPolicy.eligibleKind(
            canTellVoices: isDiarizationModelAvailable,
            hasTaughtVoice: knowsVoice,
            hasWhisperedSample: hasWhisperedVoiceMark
        ) == .voice && VoiceOfferPolicy.canOffer(.voice, state: voiceOfferState, now: voiceOfferClock()) == nil
        let mayTurnOnOnlyMe = knowsVoice && !voiceLockEnabled && diarizationModelState.isReady
            && VoiceOfferPolicy.canOffer(.onlyMe, state: voiceOfferState, now: voiceOfferClock()) == nil
        let asksForVoices = mayTeachVoice || mayTurnOnOnlyMe
        guard mayOfferRussian || mayWhisper || asksForVoices else { return }

        let bounded: [Float] = samples.count > VoiceOfferSignal.maximumAnalysisSamples
            ? Array(samples.prefix(VoiceOfferSignal.maximumAnalysisSamples))
            : samples
        let revision = voiceOfferRevision
        let freeDiskBytes = (mayOfferRussian || model != nil) ? freeDiskSpaceProvider() : nil
        let countVoices = voiceOfferCounter(asksForVoices: asksForVoices || checkLips)
        guard mayOfferRussian || mayWhisper || countVoices != nil else { return }

        voiceOfferTask = Task(priority: .utility) { @MainActor [weak self] in
            let freeBytes: Int64? = if let freeDiskBytes {
                await Task.detached(priority: .utility) { freeDiskBytes() }.value
            } else {
                nil
            }
            if mayOfferRussian {
                guard !Task.isCancelled, let current = self, current.voiceOfferRevision == revision else { return }
                if current.presentRussianModelOfferIfAllowed(isRussianTake: isRussianTake, availableDiskBytes: freeBytes) {
                    current.voiceOfferTask = nil
                    return
                }
            }
            // First and by itself: counting voices takes longer, and the next take may end it.
            if mayWhisper {
                let sign = await Task.detached(priority: .utility) { VoiceOfferSignal.whisperSign(samples: bounded) }.value
                guard !Task.isCancelled, let current = self, current.voiceOfferRevision == revision else { return }
                let whispered = current.whispersHeard.isWhisper(sign, at: current.voiceOfferClock())
                if whispered {
                    // A possible whisper counts only after the existing repeated-whisper
                    // check. A clear whisper needs a second voice to warrant the camera.
                    if checkLips, let completedText {
                        let english = SecondEar.language(of: completedText, isEnglish: current.lipReadingLanguageDetector) == .english
                        let noisy = sign == .possible
                        let counts: SpeakerVoiceCounts? = if english, !noisy, current.canSuggestLips, let countVoices {
                            await Task.detached(priority: .utility) { await countVoices(bounded) }.value
                        } else { nil }
                        guard !Task.isCancelled, current.voiceOfferRevision == revision else { return }
                        if current.suggestLips(english: english, whispered: whispered, noisy: noisy, counts: counts) {
                            current.voiceOfferTask = nil
                            return
                        }
                    }
                    current.voiceOfferTask = nil
                    let allowedModel = model.flatMap { language in
                        current.hasEnoughDiskSpace(for: language, availableDiskBytes: freeBytes) ? language : nil
                    }
                    if allowedModel != nil || current.mayOfferFirstWhisper(for: session) {
                        current.presentVoiceOfferIfAllowed(
                            anotherVoiceHeard: false, soundsWhispered: true, isFirstWhisper: allowedModel == nil,
                            lacksModel: allowedModel
                        )
                    }
                    return
                }
            }
            guard asksForVoices, let countVoices else {
                if let current = self, current.voiceOfferRevision == revision { current.voiceOfferTask = nil }
                return
            }
            let counts = await Task.detached(priority: .utility) { await countVoices(bounded) }.value
            guard !Task.isCancelled, let current = self, current.voiceOfferRevision == revision else { return }
            current.voiceOfferTask = nil
            guard let counts, VoiceOfferSignal.anotherVoiceClearlyHeard(counts) else { return }
            current.presentVoiceOfferIfAllowed(anotherVoiceHeard: true, soundsWhispered: false)
        }
    }

    private var canSuggestLips: Bool {
        !hasUsedLips && microphoneGranted && accessibilityGranted && modelState.isReady
            && !screenCameraPermission.needsSettings && canExplainLips
    }

    /// Recheck the limits and hardware after the speaker model returned.
    private func suggestLips(english: Bool, whispered: Bool, noisy: Bool, counts: SpeakerVoiceCounts?) -> Bool {
        guard english, !isRecordingForVoiceOffer,
              VoiceOfferPolicy.canOffer(.lips, state: voiceOfferState, now: voiceOfferClock()) == nil,
              VoiceOfferPolicy.mayOfferLips(
                  english: english, whispered: whispered, noisy: noisy,
                  anotherVoice: counts.map(VoiceOfferSignal.anotherVoiceClearlyHeard) == true,
                  canReadLips: canSuggestLips, used: hasUsedLips
              ) else { return false }
        homeOffer = VoiceOffer(kind: .lips)
        homeOfferMadeAt = voiceOfferClock()
        return true
    }

    private func voiceOfferCounter(asksForVoices: Bool) -> (@Sendable ([Float]) async -> SpeakerVoiceCounts?)? {
        guard asksForVoices else { return nil }
        if let custom = voiceOfferCountVoices { return custom }
        guard diarizationModelState.isReady, let modelDir = diarizationModelDirectory else { return nil }
        let diarizer = speakerDiarizer
        return { audio in
            await diarizer.countVoices(samples: audio, modelDirectory: modelDir)
        }
    }

    private var canRunRussianModel: Bool {
        let item = voicePack.item(for: .russian)
        return modelState.isReady && voicePack.snapshot.canDownload[item] == true
    }

    private func russianModelStatus() -> RussianModelOfferPolicy.ModelStatus {
        let item = voicePack.item(for: .russian)
        return RussianModelOfferPolicy.ModelStatus(
            itemState: voicePack.snapshot.states[item] ?? .notInstalled,
            isQueued: voicePack.isOnItsWay(item),
            isReadyInEngine: secondEars.state(of: .russian).isReady || voicePack.readyFiles[item] != nil,
            hasProblem: voicePack.problems[item] != nil
        )
    }

    private func russianModelOfferContext(
        isRussianTake: Bool,
        availableDiskBytes: Int64?
    ) -> RussianModelOfferPolicy.Context {
        let item = voicePack.item(for: .russian)
        return RussianModelOfferPolicy.Context(
            isRussianTake: isRussianTake,
            canRunModel: canRunRussianModel,
            modelStatus: russianModelStatus(),
            availableDiskBytes: availableDiskBytes,
            modelBytes: voicePack.snapshot.byteCounts[item] ?? 0,
            isRecording: isRecordingForVoiceOffer,
            hasActiveOffer: shownHomeOffer != nil
        )
    }

    private func presentRussianModelOfferIfAllowed(
        isRussianTake: Bool,
        availableDiskBytes: Int64?
    ) -> Bool {
        let context = russianModelOfferContext(isRussianTake: isRussianTake, availableDiskBytes: availableDiskBytes)
        guard RussianModelOfferPolicy.decide(context: context, state: voiceOfferState, now: voiceOfferClock()) == .offer
        else { return false }
        homeOffer = VoiceOffer(
            kind: .betterRussian, knowsVoice: knowsVoice, megabytes: voicePack.megabytes(for: .russian)
        )
        homeOfferMadeAt = voiceOfferClock()
        return true
    }

    private func freeDiskSpaceProvider() -> @Sendable () -> Int64? {
        if let custom = voiceOfferFreeSpaceBytes { return custom }
        let paths = self.paths
        return {
            guard let modelsRoot = try? paths.models() else { return nil }
            var probe = modelsRoot.standardizedFileURL
            let fm = FileManager()
            while !fm.fileExists(atPath: probe.path) {
                let parent = probe.deletingLastPathComponent()
                if parent.path == probe.path { break }
                probe = parent
            }
            return FreeSpace.bytes(at: probe)
        }
    }

    private func hasEnoughDiskSpace(for language: SecondEar.Language, availableDiskBytes: Int64?) -> Bool {
        let bytes = voicePack.snapshot.byteCounts[voicePack.item(for: language)] ?? 0
        if language == .russian {
            return RussianModelOfferPolicy.hasEnoughDiskSpace(availableBytes: availableDiskBytes, modelBytes: bytes)
        }
        guard let availableDiskBytes, bytes > 0 else { return true }
        return availableDiskBytes > VoiceBundleSummary.preflightRequiredBytes(for: bytes)
    }

    private func isModelOfferStillAvailable(for language: SecondEar.Language) -> Bool {
        let item = voicePack.item(for: language)
        return !secondEars.state(of: language).isReady
            && voicePack.readyFiles[item] == nil
            && !voicePack.isOnItsWay(item)
            && voicePack.snapshot.canDownload[item] == true
            && voicePack.model(for: language) == .off
    }

    /// The language `session` was written in, where the better model for it could be here and
    /// isn't, and the person may be asked about it.
    private func modelToOffer(after session: DictationSessionID?) -> SecondEar.Language? {
        guard let session, let last = lastDictation, last.session == session,
              let language = SecondEar.language(of: last.insertedText, isEnglish: SecondEars.isEnglish),
              isModelOfferStillAvailable(for: language),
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
        case .lips:
            guard canSuggestLips else { return }
            requestedPlace = route(to: .lips)
            return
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

    var isRecordingForVoiceOffer: Bool {
        dictationState != .idle || isOtherRecordingForVoiceOffer
    }

    /// One of today that waits on Home is enough. Counting voices after every take costs more than that.
    private var waitsUnseenToday: Bool {
        guard shownHomeOffer != nil, !homeOfferIsSeen, let homeOfferMadeAt else { return false }
        return voiceOfferClock().timeIntervalSince(homeOfferMadeAt) < VoiceOfferPolicy.minimumInterval
    }
}

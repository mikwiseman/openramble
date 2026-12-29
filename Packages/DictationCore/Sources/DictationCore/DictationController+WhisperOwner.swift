import Foundation

/// Per-take state for the three-microphone whisper owner rule.
struct WhisperOwnerTakeState {
    let source: WhisperOwnerSource
    var asked = false
    var answer: WhisperOwnerAnswer?
    var usedClearest = false
    var clearUsedSpeakerConditioning = false
    var skippedSilenceRecoveryForClearest = false
    /// The small network that aimed the take heard nobody speak to this Mac. Against
    /// that the judge's word alone types nothing: the words wait for a click.
    var heardNobody = false
    /// Today's text before `clearest` replaced it, kept so today's text stands
    /// if `clearest` comes out empty after cleanup.
    var fallbackText: String?
    var fallbackWords: [ASRResult.Word] = []
    var fallbackSamples: [Float]?
}

/// Result of reading the judge's `clearest` 16 kHz sound through today's readers.
enum WhisperOwnerClearestReading: Sendable {
    case primary(
        text: String,
        words: [ASRResult.Word],
        usedSpeakerConditioning: Bool,
        engineRun: UInt64?
    )
    case recovered(
        text: String,
        words: [ASRResult.Word],
        report: SecondEarReport?
    )
    case empty
}

extension DictationController {
    /// Frees any retained raw 48 kHz three-microphone audio and stops any running
    /// whisper owner judge immediately (called on "Delete all" and "Forget my voice").
    public func discardWhisperOwnerAudio() {
        for raw in activeWhisperOwnerRaw.values { raw.discard() }
        activeWhisperOwnerRaw.removeAll()
        for stop in activeWhisperOwnerStops.values { stop.stop() }
        activeWhisperOwnerStops.removeAll()
    }

    func discardWhisperOwnerAudio(for session: DictationSessionID) {
        activeWhisperOwnerRaw.removeValue(forKey: session)?.discard()
        activeWhisperOwnerStops.removeValue(forKey: session)?.stop()
    }

    func clearWhisperOwnerTracking(for session: DictationSessionID) {
        activeWhisperOwnerRaw.removeValue(forKey: session)
        activeWhisperOwnerStops.removeValue(forKey: session)?.stop()
    }

    func trackWhisperOwnerRawAudio(
        _ raw: WhisperOwnerRawAudio?,
        for session: DictationSessionID,
        in scope: TakeScope
    ) {
        guard let raw else { return }
        activeWhisperOwnerRaw[session] = raw
        scope.addCancelHandler { [weak raw] in raw?.discard() }
    }

    func makeWhisperOwnerState(microphone: String?) -> WhisperOwnerTakeState? {
        guard let source = whisperOwner?(microphone), source.judge.isReady else { return nil }
        return WhisperOwnerTakeState(source: source)
    }

    /// Child `TakeScope` for reading `clearest` so its cached `whisperVoice` does
    /// not collide with `bufferedSamples`, while sharing cancellation and end time.
    nonisolated static func makeClearestScope(from parent: TakeScope) -> TakeScope {
        let child = TakeScope(id: parent.id, end: parent.end, expectsEnglish: parent.expectsEnglish)
        parent.addCancelHandler { child.cancel() }
        parent.addOptionalWait { child.endOptionalWaits() }
        return child
    }

    func isWhisperOwnerStillValid(
        _ state: WhisperOwnerTakeState,
        cleanerOwnerValid: Bool,
        scope: TakeScope
    ) -> Bool {
        guard cleanerOwnerValid, !isRunningTakeDeleted, state.source.isOwnerValid() else {
            return false
        }
        if takeMicrophone != nil || voiceSampleDate != nil, let proof = scope.voiceReading {
            guard takeMicrophone?() == proof.microphone,
                  voiceSampleDate?(proof.microphone) == proof.sample else {
                return false
            }
        }
        return true
    }

    func whisperOwnerOutcome(
        _ state: WhisperOwnerTakeState?,
        acceptedFromCamera: Bool,
        isVoiceLockActive: Bool,
        cleanerOwnerValid: Bool,
        draftHold: DraftHoldSource?,
        scope: TakeScope
    ) -> WhisperOwnerRule.Outcome {
        guard let state else { return .today }
        let unprovenChanged = (draftHold?.microphoneChanged == true && draftHold?.usualVoiceProvenOnActiveMic == false)
            || (state.source.microphoneChanged && !state.source.usualVoiceProvenOnActiveMic)
        return WhisperOwnerRule.decide(
            WhisperOwnerRule.DecisionInput(
                answer: state.answer,
                isVoiceLockActive: isVoiceLockActive,
                acceptedFromCamera: acceptedFromCamera,
                isOwnerValid: isWhisperOwnerStillValid(state, cleanerOwnerValid: cleanerOwnerValid, scope: scope),
                isTakeDeleted: isRunningTakeDeleted,
                microphoneChanged: unprovenChanged,
                usualVoiceProvenOnActiveMic: !unprovenChanged
            )
        )
    }

    /// Checks whether Whisper Mode is active using `helper?.whisperVoice ?? whisperVoice`,
    /// reusing `TakeScope`'s single-flight cache.
    func isWhisperModeActive(
        in samples: [Float]?,
        helper: SecondEarSource?,
        scope: TakeScope,
        refused: RefusedSound
    ) async -> Bool {
        guard let samples, !samples.isEmpty,
              let listener = helper?.whisperVoice ?? whisperVoice else {
            return false
        }
        let door = SecondReadingDoor(refused)
        let allowed = door.allowedAudio(in: samples)
        guard !allowed.isEmpty, samples.count <= Self.longestWhisper else { return false }
        let limit = helper?.limit(min(samples.count, SecondEarSource.longestTake)) ?? Self.whisperPatience
        guard let voice = await scope.whisperVoice(
            samples: allowed,
            ranges: door.allowedRanges(in: samples.indices),
            limit: limit,
            by: listener
        ) else {
            return false
        }
        return WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps).isActive
    }

    /// Computes lightweight acoustic summary (`isWhisperAudio`, loudness, voiced time).
    nonisolated static func audioSummaryForWhisper(
        samples: [Float]?,
        draftHold: DraftHoldSource?
    ) -> DraftHoldAudioSummary? {
        guard let samples, !samples.isEmpty else { return nil }
        if let custom = draftHold?.analyzeAudio {
            return custom(samples)
        }
        let stats = VoiceLockGate.analyzeAudio(samples: samples)
        return DraftHoldAudioSummary(
            rmsDBFS: stats.rmsDBFS,
            voicedSeconds: stats.voicedSeconds,
            isWhisperAudio: VoiceLockGate().isWhisperAudio(stats: stats)
        )
    }

    /// Asks the whisper owner judge at most once, bounded by `releasedAt + timeout`
    /// (400 ms), freeing `recording.rawThreeMic48k` immediately when taken.
    func askWhisperOwnerJudgeIfNeeded(
        _ state: inout WhisperOwnerTakeState?,
        recording: CapturedRecording,
        session: DictationSessionID,
        releasedAt: ContinuousClock.Instant,
        scope: TakeScope,
        isVoiceLockActive: Bool,
        acceptedFromCamera: Bool,
        cleanerOwnerValid: Bool,
        draftHold: DraftHoldSource?,
        mayBeWhisper: Bool
    ) async {
        guard var current = state, !current.asked else { return }
        guard recording.duration <= WhisperOwnerRule.maxTakeSeconds else { return }
        let unprovenChanged = (draftHold?.microphoneChanged == true && draftHold?.usualVoiceProvenOnActiveMic == false)
            || (current.source.microphoneChanged && !current.source.usualVoiceProvenOnActiveMic)
        let shouldAsk = WhisperOwnerRule.shouldAskJudge(
            isEnabled: true,
            isBuiltInMicrophone: recording.microphone?.kind == .builtIn,
            isVoiceLockActive: isVoiceLockActive,
            hasTaughtWhisper: true,
            hasLearnedPlace: current.source.judge.isReady,
            acceptedFromCamera: acceptedFromCamera,
            isOwnerValid: isWhisperOwnerStillValid(current, cleanerOwnerValid: cleanerOwnerValid, scope: scope),
            isTakeDeleted: isRunningTakeDeleted,
            microphoneChanged: unprovenChanged,
            usualVoiceProvenOnActiveMic: !unprovenChanged,
            raw48FrameCount: recording.rawThreeMic48k?.frameCount,
            mayBeWhisper: mayBeWhisper
        )
        guard shouldAsk else { return }

        current.asked = true
        state = current

        let due = releasedAt + current.source.timeout
        let left = ContinuousClock.now.duration(to: due)
        guard left > .zero, scope.remaining(upTo: left) > .zero else {
            recording.rawThreeMic48k?.discard()
            return
        }
        guard let raw48 = recording.rawThreeMic48k?.take() else { return }
        activeWhisperOwnerRaw.removeValue(forKey: session)

        let stopFlag = WhisperOwnerStopFlag()
        activeWhisperOwnerStops[session] = stopFlag
        let cancelToken = scope.addCancelHandler { stopFlag.stop() }
        let waitToken = scope.addOptionalWait { stopFlag.stop() }
        defer {
            stopFlag.stop()
            scope.removeCancelHandler(cancelToken)
            scope.removeOptionalWait(waitToken)
            activeWhisperOwnerStops.removeValue(forKey: session)
        }

        let judge = current.source.judge
        let answer: WhisperOwnerAnswer? = await scope.inTime(upTo: left) {
            await judge.judge(raw48: raw48) {
                stopFlag.isStopped || Task.isCancelled
            }
        }
        let wasStopped = stopFlag.isStopped
        stopFlag.stop()
        if !wasStopped, !isRunningTakeDeleted, scope.isAlive {
            current.answer = answer
            state = current
        }
    }

    /// Reads the judge's `clearest` 16 kHz sound through the same readers in the
    /// same order as today: primary recognizer first, then whisper silence recovery
    /// if the primary returned empty.
    func readClearestWhisper(
        _ clearest: [Float],
        helper: SecondEarSource?,
        requiresVoiceLock: Bool = false,
        scope: TakeScope,
        transcribeSamples: (@Sendable ([Float]) async throws -> ASRResult)?
    ) async -> WhisperOwnerClearestReading {
        let clearScope = Self.makeClearestScope(from: scope)
        if let transcribeSamples {
            // The same whisper, so Voice Lock follows the same mark.
            let whisper = scope.voiceReading.flatMap { $0.isWhispered ? $0 : nil }
            let clearResult: ASRResult? = await clearScope.inTime(upTo: Self.whisperPatience) {
                try? await UsualVoice.Reading.$current.withValue(whisper) { try await transcribeSamples(clearest) }
            }
            if let clearResult, !requiresVoiceLock || clearResult.usedSpeakerConditioning,
               EmptyTakeFallback.hasSpokenContent(clearResult.text) {
                return .primary(
                    text: clearResult.text,
                    words: clearResult.words,
                    usedSpeakerConditioning: clearResult.usedSpeakerConditioning,
                    engineRun: clearResult.engineRun
                )
            }
        }
        guard clearScope.isAlive, !isRunningTakeDeleted else { return .empty }
        var clearHelper = helper
        // A blank aimed take may still contain other voices in the judge's mix.
        // Keep the spoken-mark retry, but never let a plain reader fill that blank.
        if requiresVoiceLock, helper?.leading == nil, helper?.leadingEnglish?.followsVoices != true {
            clearHelper = nil
        }
        clearHelper?.scope = clearScope
        if helper?.whisperVoice != nil || whisperVoice != nil,
           let recovered = await Self.whisperFromSilenceOrOrdinary(
               samples: clearest,
               source: clearHelper,
               whisperVoice: helper?.whisperVoice ?? whisperVoice,
               scope: clearScope,
               transcribeOrdinary: transcribeOrdinarySamples,
               refused: .none
           ) {
            switch recovered {
            case let .helper(text, language, waited):
                let report = SecondEarReport(
                    language: language,
                    audio: .seconds(Double(clearest.count) / 16_000),
                    waited: waited,
                    answered: true,
                    changes: 1,
                    whisper: .second
                )
                return .recovered(text: text, words: [], report: report)
            case let .ordinary(text, words):
                return .recovered(text: text, words: words, report: nil)
            }
        }
        return .empty
    }

    /// Output of `resolveWhisperOwnerBeforeHold`, telling `DictationController`
    /// whether `clearest` or fallback recovery supplied new words.
    struct WhisperOwnerResolution: Sendable {
        var reading: WhisperOwnerClearestReading?
        var clearestSamples: [Float]?
        var fallbackRecovery: WhisperSilenceRecovery?
        var whisperModeDetected: Bool
        var audioSummary: DraftHoldAudioSummary?
    }

    /// Asks the whisper owner judge (if not already asked for an empty first reading),
    /// reads `clearest` when `lands`, or runs deferred silence recovery if `clearest`
    /// came out empty. Keeps `DictationController.swift` short.
    func resolveWhisperOwnerBeforeHold(
        _ state: inout WhisperOwnerTakeState?,
        recording: CapturedRecording,
        session: DictationSessionID,
        releasedAt: ContinuousClock.Instant,
        scope: TakeScope,
        bufferedSamples: [Float]?,
        allowedSamples: [Float]?,
        primaryIntact: Bool,
        isReadTwice: Bool,
        effectiveText: String,
        effectiveWords: [ASRResult.Word],
        isVoiceLockActive: Bool,
        cleanerOwnerValid: Bool,
        draftHold: DraftHoldSource?,
        helper: SecondEarSource?,
        limitedHelper: SecondEarSource?,
        refused: RefusedSound,
        whisperModeDetected: Bool,
        transcribeSamples: (@Sendable ([Float]) async throws -> ASRResult)?,
        shouldContinue: @MainActor () -> Bool
    ) async -> WhisperOwnerResolution? {
        var modeDetected = whisperModeDetected
        var audioSummary: DraftHoldAudioSummary?
        if state?.asked != true {
            audioSummary = Self.audioSummaryForWhisper(samples: allowedSamples, draftHold: draftHold)
            var isWhisper = modeDetected || (audioSummary?.isWhisperAudio == true)
            if !isWhisper {
                isWhisper = await isWhisperModeActive(
                    in: bufferedSamples, helper: helper, scope: scope, refused: refused
                )
                if isWhisper { modeDetected = true }
            }
            let mayBe = WhisperOwnerRule.mayBeWhisper(
                isWhisperModeActive: isWhisper,
                isWhisperAudio: audioSummary?.isWhisperAudio == true,
                firstReadingEmptyWithVoiceLock: false
            )
            await askWhisperOwnerJudgeIfNeeded(
                &state, recording: recording, session: session, releasedAt: releasedAt,
                scope: scope, isVoiceLockActive: isVoiceLockActive, acceptedFromCamera: false,
                cleanerOwnerValid: cleanerOwnerValid, draftHold: draftHold, mayBeWhisper: mayBe
            )
            guard shouldContinue() else { return nil }
        }

        let preOutcome = whisperOwnerOutcome(
            state, acceptedFromCamera: false, isVoiceLockActive: isVoiceLockActive,
            cleanerOwnerValid: cleanerOwnerValid, draftHold: draftHold, scope: scope
        )
        var acceptedReading: WhisperOwnerClearestReading?
        var acceptedClearest: [Float]?
        // The raw channels still contain every interval the Lock cut.
        if primaryIntact, preOutcome == .pasteFromClearest, let clearest = state?.answer?.usableClearest {
            state?.fallbackText = effectiveText
            state?.fallbackWords = effectiveWords
            state?.fallbackSamples = bufferedSamples
            let clearRead = await readClearestWhisper(
                clearest, helper: limitedHelper, requiresVoiceLock: isReadTwice,
                scope: scope, transcribeSamples: transcribeSamples
            )
            guard shouldContinue() else { return nil }
            let stillLands = whisperOwnerOutcome(
                state, acceptedFromCamera: false, isVoiceLockActive: isVoiceLockActive,
                cleanerOwnerValid: cleanerOwnerValid, draftHold: draftHold, scope: scope
            ) == .pasteFromClearest
            if stillLands, case .empty = clearRead {
                // `clearest` read empty: keep today's text (or fall back below).
            } else if stillLands {
                acceptedReading = clearRead
                acceptedClearest = clearest
            }
        }

        var fallbackRecovery: WhisperSilenceRecovery?
        let isEffectiveEmpty = effectiveText.allSatisfy { $0.isWhitespace || $0.isNewline }
        if state?.skippedSilenceRecoveryForClearest == true,
           acceptedReading == nil,
           isEffectiveEmpty,
           let samples = bufferedSamples,
           limitedHelper?.whisperVoice != nil || whisperVoice != nil {
            fallbackRecovery = await Self.whisperFromSilenceOrOrdinary(
                samples: samples, source: limitedHelper, whisperVoice: whisperVoice,
                scope: scope, transcribeOrdinary: transcribeOrdinarySamples, refused: refused
            )
            guard shouldContinue() else { return nil }
        }

        return WhisperOwnerResolution(
            reading: acceptedReading,
            clearestSamples: acceptedClearest,
            fallbackRecovery: fallbackRecovery,
            whisperModeDetected: modeDetected,
            audioSummary: audioSummary
        )
    }

    /// Hands a verified solo quiet built-in spoken take's raw 48 kHz three-mic
    /// audio to `onQuietBuiltInWhisperOwnerPlace` (`ore_place_add`).
    func handOffQuietWhisperOwnerPlaceIfEligible(
        recording: CapturedRecording,
        bufferedSamples: [Float]?,
        usedSpeakerConditioning: Bool,
        hasText: Bool,
        primaryIntact: Bool,
        suppressedByVoiceLock: Bool,
        usedCleanedReading: Bool,
        isVerifiedSoloOwner: Bool,
        whisperModeDetected: Bool,
        cachedAudioSummary: DraftHoldAudioSummary?,
        whisperOwnerState: WhisperOwnerTakeState?,
        helper: SecondEarSource?,
        scope: TakeScope,
        refused: RefusedSound
    ) async -> Bool {
        guard let raw = recording.rawThreeMic48k,
              !raw.isEmpty,
              let onQuietBuiltInWhisperOwnerPlace else {
            return false
        }
        var isWhispered = whisperModeDetected
            || (whisperOwnerState?.asked == true)
            || (cachedAudioSummary?.isWhisperAudio == true)
        if !isWhispered, cachedAudioSummary == nil, let samples = bufferedSamples, !samples.isEmpty {
            let stats = VoiceLockGate.analyzeAudio(samples: samples)
            isWhispered = VoiceLockGate().isWhisperAudio(stats: stats)
        }
        if !isWhispered {
            isWhispered = await isWhisperModeActive(in: bufferedSamples, helper: helper, scope: scope, refused: refused)
        }
        guard WhisperOwnerRule.shouldLearnPlace(
            isEnabled: true,
            usedSpeakerConditioning: usedSpeakerConditioning,
            hasText: hasText,
            primaryIntact: primaryIntact,
            suppressedByVoiceLock: suppressedByVoiceLock,
            usedCleanedReading: usedCleanedReading,
            isBuiltInMicrophone: recording.microphone?.kind == .builtIn,
            isVerifiedSoloOwner: isVerifiedSoloOwner,
            isQuietRoom: raw.isQuietRoom,
            isWhispered: isWhispered,
            isTakeDeleted: isRunningTakeDeleted
        ) else {
            return false
        }
        onQuietBuiltInWhisperOwnerPlace(raw)
        return true
    }
}

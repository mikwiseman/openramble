import DictationCore
import Foundation
import LocalASR
import os

/// Hidden target-speaker voice cleaner wired beside Voice Lock and SecondEar.
///
/// On where its file lies among the models and Voice Lock was taught since
/// (off: `defaults write is.waiwai.dictation cleansOtherVoices -bool NO`).
/// When off, nothing is read from disk, no weights are loaded, and no threads or
/// queues are created. No switch appears in the window, only a line under "Your
/// voice" where the lesson has to be read once more. The file comes with "Extra
/// models" (`VoicePackStore`); there is no network code here.
extension AppState {
    nonisolated static let cleansOtherVoicesKey = "cleansOtherVoices"

    var cleansOtherVoices: Bool { Self.cleansOtherVoices(in: defaults) }

    private nonisolated static func cleansOtherVoices(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: cleansOtherVoicesKey) as? Bool ?? SettingsDefaults.cleansOtherVoices
    }

    /// Whether an English take that doesn't sound like the person waits for a tap
    /// instead of being typed (`OtherVoice`). Off until the person has decided:
    /// `defaults write is.waiwai.dictation otherVoiceWaits -bool YES`.
    var otherVoiceWaits: Bool {
        defaults.object(forKey: "otherVoiceWaits") as? Bool ?? SettingsDefaults.otherVoiceWaits
    }

    private func ensureVoiceCleaners() -> VoiceCleaners? {
        guard cleansOtherVoices, let folder = cleanerModelsFolder else { return nil }
        if let existing = voiceCleaners {
            return existing
        }
        let manager = VoiceCleaners(
            modelsFolder: folder,
            makeCleaner: makeVoiceCleaner ?? { OreVoiceCleaner(file: $0) },
            locateFile: locateVoiceCleanerFile ?? { OreVoiceCleaner.file(inModels: $0) }
        )
        voiceCleaners = manager
        return manager
    }

    /// Cancels any in-flight owner vector computation and drops the cached 192
    /// numbers on disk. Called when Voice Lock is reset or taught anew, so the
    /// cleaner owner is always deleted together with the voice print, even if the
    /// hidden setting was turned off afterwards, and no running take uses it on.
    func clearVoiceCleanerOwner() {
        voiceCleaners?.ownerGeneration.withLock { $0 &+= 1 }
        cleanerOwnerTask?.cancel()
        cleanerOwnerTask = nil
        try? voiceCleanerOwnerStore?.clear()
        voiceCleaners?.rest()
        cleanerNeedsLesson = false
    }

    /// Whether the cleaner could work, and only lacks the numbers of the voice
    /// that Voice Lock knows: it was taught before the cleaner came, or from the
    /// dictations. Nothing else would say why the others are still in the text.
    func refreshCleanerNeedsLesson() {
        cleanerNeedsLesson = lacksCleanerOwner()
    }

    private func lacksCleanerOwner() -> Bool {
        guard cleansOtherVoices, isVoiceLockActive, diarizationModelState.isReady,
              // The lesson was just read and is being worked on.
              cleanerOwnerTask == nil,
              let folder = cleanerModelsFolder, let store = voiceCleanerOwnerStore,
              (locateVoiceCleanerFile ?? { OreVoiceCleaner.file(inModels: $0) })(folder) != nil else { return false }
        return store.load()?.profile(in: voiceLockProfiles) == nil
    }

    /// Computes and stores the 192-float cleaner owner vector from the first ten
    /// seconds of `sample` once Voice Lock finishes teaching. No-op when off.
    /// Nothing else teaches it: a dictation may have somebody else in it, so
    /// whoever taught Voice Lock before teaches it once more.
    func learnVoiceCleanerOwnerIfEnabled(from sample: [Float]) {
        guard cleansOtherVoices,
              sample.count >= OreVoiceCleaner.minimumOwnerSamples,
              let store = voiceCleanerOwnerStore,
              let profile = voiceLockProfile, profile.isReady,
              let device = profile.enrolledDeviceUID, !device.isEmpty,
              let cleaners = ensureVoiceCleaners() else {
            return
        }
        let generation = voiceLockResetGeneration
        let prefix = Array(sample.prefix(OreVoiceCleaner.maximumOwnerSamples))
        cleanerOwnerTask?.cancel()
        cleanerNeedsLesson = false
        cleanerOwnerTask = Task(priority: .utility) { @MainActor [weak self] in
            defer {
                if !Task.isCancelled, let self {
                    self.cleanerOwnerTask = nil
                    self.refreshCleanerNeedsLesson()
                }
            }
            guard !Task.isCancelled, self?.cleansOtherVoices == true,
                  let backing = await cleaners.currentBacking(),
                  !Task.isCancelled, self?.cleansOtherVoices == true else { return }
            let embedding = await backing.owner(from: prefix)
            guard !Task.isCancelled, let self else { return }
            guard self.cleansOtherVoices,
                  self.knowsVoice,
                  self.voiceLockResetGeneration == generation,
                  let embedding,
                  let owner = VoiceCleanerOwner(embedding: embedding, of: profile) else {
                return
            }
            try? store.save(owner)
        }
    }

    /// Who the take starting now may ask to clean other voices out of the sound.
    /// Returns `nil` immediately when the hidden setting is off, Voice Lock is
    /// off, or it knows no voice on this microphone. Asked at the key-down, so it
    /// looks at no file: the take does that later, and stays plain when the
    /// cleaner file is absent or there are no 192 owner numbers made with this
    /// very voice.
    func voiceCleanerSource() -> VoiceCleanerSource? {
        guard cleansOtherVoices else { return nil }
        guard voiceLockEnabled,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory else {
            return nil
        }
        guard let deviceUID = activeVoiceLockDeviceUID, !deviceUID.isEmpty else { return nil }
        let key = VoiceLockProfileStore.deviceKey(for: deviceUID)
        guard let profile = voiceLockProfiles[key],
              profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds),
              profile.enrolledDeviceUID == deviceUID,
              let centroid = SpeakerClustering.l2Normalize(profile.embedding),
              centroid.count == OreSpeakerEngine.embeddingDimension else {
            return nil
        }
        guard let cleaners = ensureVoiceCleaners(), let ownerStore = voiceCleanerOwnerStore else { return nil }

        let reader: @Sendable ([Float], SpeakerConditioning, @escaping @Sendable () -> Bool) async throws -> ASRResult
        // An engine that was unloaded at rest says no until it is back.
        let canRead: @Sendable () -> Bool
        if let customRead = cleanerReadSound {
            canRead = { true }
            reader = customRead
        } else if let transcriber {
            canRead = { transcriber.hasSpeakerConditioning }
            reader = { samples, conditioning, shouldYield in
                try await transcriber.transcribeTimed(
                    samples: samples,
                    speakerConditioning: conditioning,
                    marks: true,
                    shouldYield: shouldYield
                )
            }
        } else {
            return nil
        }

        let generationBox = cleaners.ownerGeneration
        let generation = generationBox.withLock { $0 }
        // Thread-safe, though the SDK doesn't say so. Read again and again: the
        // setting may be turned off in the middle of a take.
        nonisolated(unsafe) let defaults = self.defaults
        let valid: @Sendable () -> Bool = {
            Self.cleansOtherVoices(in: defaults) && generationBox.withLock { $0 } == generation
        }
        let diarizer = cleaners.diarizer
        let takeVoice = takeVoice, recognizersOwn = speakerDiarizer
        let seesMouth = EyesHintsPolicy.shouldOpenCamera(eyesHintsConfiguration()) == .capture
        let whisper = WhisperCameraTrial.mode.separates && seesMouth && currentWhisperEnrollment != nil
        #if arch(arm64) && RAMBLE_PAIRED_PICTURES_TRIAL
        let keepExactWhisper = whisper || (seesMouth && currentSpokenRecheck != nil)
        #else
        let keepExactWhisper = whisper
        #endif
        let looksAhead = !(writesEnglish && secondEars.isWrittenNext)
        let customMarks = cleanerMarksOfSound
        let customLikeness = cleanerLikenessOfSound
        let threeMic = threeMicProvider

        func scanner(for comparison: VoiceLockProfile) -> VoiceCleanerSession.LikenessScan {
            let prototypes = comparison.prototypeEmbeddings
            return { samples, look in
                if let customLikeness { return await customLikeness(samples, comparison) }
                if let known = look.likeness(to: prototypes) { return known }
                return await diarizer.cleanerLikeness(
                    samples: samples,
                    againstPrototypes: prototypes,
                    modelDirectory: modelDir
                )
            }
        }

        let allMarks = scanner(for: profile)
        let spokenMarks: VoiceCleanerSession.LikenessScan?
        if otherVoiceWaits, profile.hasWhisperedMark {
            // Compare spoken takes with the same spoken marks before and after a whisper lesson.
            var spoken = profile
            spoken.prototypes = profile.effectivePrototypes.filter { $0.slot != .whispered && $0.kind == .spoken }
            spokenMarks = scanner(for: spoken)
        } else {
            spokenMarks = nil
        }

        let hearVoice: @Sendable (CoreMLSpeakerDiarizer, [Float]) async -> SpeakerConditioning? = { diarizer, samples in
            if let customMarks {
                guard let rows = await customMarks(samples, profile) else { return nil }
                var look = SpeakerConditioning(ownerEmbedding: centroid, fddt: rows)
                look?.eyesDoor = EyesDoor.score(rows: rows)
                return look
            }
            return await diarizer.speakerConditioning(samples: samples, profile: profile, modelDirectory: modelDir)
        }

        // The second recognizer asks about the same sound where it listens for the person.
        let hearHalfCleaned: @Sendable ([Float]) async -> SpeakerConditioning? = { samples in
            await takeVoice.look(at: samples, for: profile) { await hearVoice(recognizersOwn, samples) }
        }

        return VoiceCleanerSource(startTakeForSession: { session in
            VoiceCleanerSession(
                canRead: canRead,
                lookUp: {
                    guard valid(), !Task.isCancelled, let owner = ownerStore.load(), owner.belongs(to: profile),
                          valid(), !Task.isCancelled, let cleaner = await cleaners.currentBacking(while: valid) else { return nil }
                    return (cleaner, owner.embedding)
                },
                isOwnerStillValid: valid,
                hearTake: { samples, isReadWhole in
                    // A take read in pieces has its last one looked at now, and
                    // that must not wait until all of it was.
                    await takeVoice.look(at: samples, for: profile) {
                        await hearVoice(isReadWhole ? recognizersOwn : diarizer, samples)
                    }
                },
                hearVoice: { await hearVoice(diarizer, $0) },
                heardMarks: { threeMic?.pushLiveVoiceLockFDDT(for: session, firstStep: 0, fddt: $0) },
                hearHalfCleaned: hearHalfCleaned,
                seesMouth: seesMouth,
                looksAhead: looksAhead,
                keepExactWhisper: keepExactWhisper,
                followVoice: { samples, goesOn in
                    if let samples {
                        await diarizer.workAhead(samples: samples, modelDirectory: modelDir, while: goesOn)
                    } else {
                        await diarizer.forgetSoundAhead()
                    }
                },
                scanLikeness: allMarks,
                scanSpokenLikeness: spokenMarks,
                readCleaned: reader
            )
        })
    }

    /// Unified calibrated hold-for-review evidence source (`DraftHoldRule`) for
    /// Voice Lock dictations. Works even when Voice Cleaner is off/absent or
    /// when the active microphone differs from the enrolled voiceprint.
    func draftHoldSource(microphone: String?, inputLevel: Double?) -> DraftHoldSource? {
        guard otherVoiceWaits,
              voiceLockEnabled,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory else {
            return nil
        }
        let fallbackKey = activeVoiceLockDeviceUID.map(VoiceLockProfileStore.deviceKey(for:))
        guard let activeKey = microphone ?? fallbackKey, !activeKey.isEmpty,
              let profile = VoiceLockReference.choose(
                  from: voiceLockProfiles,
                  key: activeKey,
                  requiredSeconds: voiceLockGate.requiredEnrolledSeconds
              ) else {
            return nil
        }
        let enrolledKey = profile.enrolledDeviceUID.map(VoiceLockProfileStore.deviceKey(for:))
        let microphoneChanged = enrolledKey != activeKey
        let usualProven = usualVoices[activeKey]?.isProven(for: profile.updatedAt) == true
        let ownLoudness = inputLevel.flatMap { self.ownLoudness(on: activeKey, level: $0) }

        var builtSpokenProfile = profile
        let spokenPrototypes = profile.effectivePrototypes.filter { $0.slot != .whispered && $0.kind == .spoken }
        if !spokenPrototypes.isEmpty {
            builtSpokenProfile.prototypes = spokenPrototypes
        }
        let spokenProfile = builtSpokenProfile
        let spokenEmbeddings: [[Float]] = spokenPrototypes.isEmpty
            ? [profile.anchorEmbedding].compactMap { $0 }
            : spokenPrototypes.map(\.embedding)

        let diarizer = voiceCleaners?.diarizer ?? speakerDiarizer
        let customLikeness = cleanerLikenessOfSound
        let scoreSpoken: @Sendable ([Float]) async -> Float? = { samples in
            if let customLikeness {
                return await customLikeness(samples, spokenProfile)
            }
            guard !spokenEmbeddings.isEmpty else { return nil }
            return await diarizer.cleanerLikeness(
                samples: samples,
                againstPrototypes: spokenEmbeddings,
                modelDirectory: modelDir
            )
        }

        return DraftHoldSource(
            config: DraftHoldRule.defaultConfig,
            microphoneChanged: microphoneChanged,
            usualVoiceProvenOnActiveMic: usualProven,
            ownLoudnessDBFS: ownLoudness,
            analyzeAudio: nil,
            recordedLikeness: scoreSpoken,
            spokenLikeness: scoreSpoken
        )
    }

    /// Numbers only: never what was said, nor any file name.
    static func voiceCleanerLine(_ report: VoiceCleanerReport) -> String {
        String(
            format: "voice cleaner audio=%.2fs waited=%.2fs used=%@ timeout=%@",
            report.audio.appSeconds, report.waited.appSeconds,
            report.usedCleaned ? "yes" : "no", report.timedOut ? "yes" : "no"
        )
    }
}

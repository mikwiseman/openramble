import AVFoundation
import DictationAudio
import DictationCore
import Foundation
import LocalASR

/// Additional Voice Lock marks (whispered speech with the 0.15 handicap, and a
/// second language as a normal spoken mark) sharing one teaching and removal
/// path per microphone profile.
extension AppState {
    /// Ready profile that Voice Lock uses for the active microphone.
    public var activeVoiceLockProfile: VoiceLockProfile? {
        let key = VoiceLockProfileStore.deviceKey(for: activeVoiceLockDeviceUID)
        return VoiceLockReference.choose(
            from: voiceLockProfiles,
            key: key,
            requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        )
    }

    public var hasWhisperedVoiceMark: Bool {
        activeVoiceLockProfile?.hasWhisperedMark == true
    }

    /// How loud the person speaks on `microphone`, its input turned up to `level`, where
    /// that is known for certain: from the lesson on it or from what they dictate, and of
    /// two answers the softer one.
    func ownLoudness(on microphone: String, level: Double) -> Double? {
        guard voiceLockEnabled, let sample = voiceSample(on: microphone) else { return nil }
        return [
            sample.lessonLoudness(on: microphone, level: level),
            usualVoices[microphone]?.loudness(for: sample.updatedAt, level: level),
        ].compactMap(\.self).min()
    }

    /// How far the input of `device` is turned up. A device that just left can keep the
    /// system from answering for seconds: never asked on the main thread.
    static func inputLevel(of device: AudioDeviceID?) async -> Double? {
        await Task.detached(priority: .utility) { AudioInputDevices.recordingLevel(of: device) }.value
    }

    public var hasOtherLanguageVoiceMark: Bool {
        activeVoiceLockProfile?.hasOtherLanguageMark == true
    }

    public func hasVoiceLockMark(_ mode: VoiceLockExtraMark) -> Bool {
        activeVoiceLockProfile?.mark(in: mode.slot) != nil
    }

    /// Teaches one additional mark (`.whispered` or `.otherLanguage`) onto the
    /// active microphone's ready voice profile. Cancelling or leaving mid-way
    /// discards the partial reading and leaves existing marks untouched.
    public func startVoiceLockExtraMarkTeaching(_ mode: VoiceLockExtraMark) {
        cancelVoiceOfferCheck()
        voiceOfferPresenter?.dismissVoiceOffer()
        gameRunner?.say(.halt)
        stopVoiceLockTeaching()
        isVoiceFromDictations = false
        voiceLockTeachingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let auth = AVCaptureDevice.authorizationStatus(for: .audio)
            let granted: Bool
            switch auth {
            case .authorized:
                granted = true
            case .notDetermined:
                granted = await AVCaptureDevice.requestAccess(for: .audio)
                self.refreshPermissions()
            default:
                granted = false
            }
            guard !Task.isCancelled else { return }
            guard granted else {
                self.voiceLockTeachingState = .microphoneDenied
                return
            }

            guard let anchorProfile = self.activeVoiceLockProfile else {
                self.voiceLockTeachingState = .idle
                return
            }

            let required = mode.requiredSeconds
            let promptCount = mode == .whispered ? 4 : 3
            let floor = mode == .whispered
                ? VoiceLockGate.defaultMinWhisperEnrollmentRMSDBFS
                : self.voiceLockGate.minEnrollmentRMSDBFS
            var pending: VoiceLockPendingMark?
            var enrolled = 0.0
            var promptIndex = 0
            var feedback: VoiceLockTeachingFeedback?

            let ring = VoiceLockTeachingRing()
            let source = MicrophoneAudioSource(preferredInputDeviceID: self.preferredInputDeviceID)
            do {
                try source.start(
                    onBlock: { block in ring.append(block.samples) },
                    onFailure: { _ in }
                )
            } catch {
                self.voiceLockTeachingState = .listening(
                    enrolledSeconds: enrolled,
                    requiredSeconds: required,
                    level: 0,
                    promptIndex: promptIndex,
                    feedback: .microphoneMissing
                )
                return
            }
            self.voiceLockTeachingSource = source
            defer {
                source.stop()
                if self.voiceLockTeachingSource === source {
                    self.voiceLockTeachingSource = nil
                }
            }

            var lastVoicedAt = Date()
            var piece = VoiceLockLessonPiece()
            // After the first refusal the lesson takes the best whisper there is, so that
            // nobody stays at nothing.
            var again = false

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { break }

                let observation = ring.poll(at: Date(), lastActivity: &lastVoicedAt,
                                            minimumDBFS: floor)
                if observation.gone { return self.stopVoiceLockTeaching() }
                let level = observation.level
                if observation.active, feedback == .silence { feedback = nil }
                if observation.silent {
                    feedback = .silence
                    piece.beginAnew()
                }

                self.voiceLockTeachingState = .listening(
                    enrolledSeconds: min(required, enrolled),
                    requiredSeconds: required,
                    level: level,
                    promptIndex: promptIndex,
                    feedback: feedback
                )

                guard let chunk = ring.takeIfAtLeast(Int(piece.seconds * 16_000)),
                      self.diarizationModelState.isReady,
                      let modelDir = self.diarizationModelDirectory else {
                    continue
                }

                let gate = self.voiceLockGate
                /// Why a piece counted or didn't, in numbers.
                func note(_ rejection: VoiceLockEnrollmentRejection?, _ signs: VoiceLockWhisperSigns?, _ embedding: [Float]? = nil) {
                    // A pause is no try, and it can come many times.
                    guard mode == .whispered, rejection != .tooShort else { return }
                    self.diagnostics.record(.whisperLessonPiece, whisper: WhisperNumbers(
                        lesson: rejection, signs: signs, spoken: anchorProfile, embedding: embedding
                    ))
                }
                let diarizer = self.speakerDiarizer
                let (stats, signs) = await Task.detached(priority: .userInitiated) {
                    (
                        VoiceLockGate.analyzeAudio(samples: chunk),
                        mode == .whispered ? VoiceLockGate.lessonSigns(samples: chunk) : nil
                    )
                }.value
                guard !Task.isCancelled else { break }

                // A whisper that did not count costs its first second, not the
                // whole line: the rest is judged again with what comes next.
                func hearAgain() {
                    guard mode == .whispered else { return }
                    ring.putBack(Array(chunk.dropFirst(CoreMLSpeakerDiarizer.sampleRate)))
                }

                if let rejection = gate.diagnoseExtraMarkCandidate(
                    mode: mode, stats: stats, signs: signs, anchorProfile: anchorProfile, again: again
                ) {
                    note(rejection, signs)
                    switch rejection {
                    case .tooShort:
                        if piece.isKeptWithTooLittleVoice() { ring.putBack(chunk) }
                        continue
                    case .tooQuiet: feedback = mode == .whispered ? .whisperTooFar : .tooQuiet
                    case .tooNoisy: feedback = .tooNoisy
                    case .anotherVoice: feedback = .anotherVoice
                    case .notAWhisper: feedback = .notAWhisper
                    }
                    again = true
                    piece.beginAnew()
                    hearAgain()
                    continue
                }

                piece.beginAnew()

                guard let embedding = await diarizer.voiceEmbedding(samples: chunk, modelDirectory: modelDir) else {
                    continue
                }
                guard !Task.isCancelled else { break }

                switch gate.enrollExtraMarkChecked(
                    mode: mode,
                    anchorProfile: anchorProfile,
                    pending: pending,
                    embedding: embedding,
                    stats: stats.readAloud(seconds: Double(chunk.count) / 16_000),
                    signs: signs,
                    again: again
                ) {
                case let .success(result):
                    note(nil, signs, embedding)
                    pending = result.pending
                    enrolled = result.pending.enrolledSeconds
                    feedback = nil
                    promptIndex = (promptIndex + 1) % promptCount
                    if let completed = result.completedProfile {
                        guard self.saveExtraVoiceMark(completed) else {
                            self.voiceLockTeachingState = .listening(
                                enrolledSeconds: enrolled,
                                requiredSeconds: required,
                                level: 0,
                                promptIndex: promptIndex,
                                feedback: .notSaved
                            )
                            return
                        }
                        self.voiceLockTeachingState = .completed
                        return
                    }
                case let .failure(reason):
                    note(reason, signs, embedding)
                    again = true
                    hearAgain()
                    switch reason {
                    case .tooShort: break
                    case .tooQuiet: feedback = mode == .whispered ? .whisperTooFar : .tooQuiet
                    case .tooNoisy: feedback = .tooNoisy
                    case .anotherVoice: feedback = .anotherVoice
                    case .notAWhisper: feedback = .notAWhisper
                    }
                }
            }
        }
    }

    /// Removes one optional mark from the active microphone's profile without
    /// disturbing the spoken anchor or any other microphone's profile.
    @discardableResult
    public func removeVoiceLockMark(_ mode: VoiceLockExtraMark) -> Bool {
        guard let current = activeVoiceLockProfile,
              current.mark(in: mode.slot) != nil else {
            return false
        }
        let updated = current.removingMark(in: mode.slot)
        return saveExtraVoiceMark(updated)
    }

    /// Writes only this microphone's profile, preserving every other microphone.
    @discardableResult
    func saveExtraVoiceMark(_ profile: VoiceLockProfile) -> Bool {
        let key = VoiceLockProfileStore.deviceKey(for: profile.enrolledDeviceUID)
        do {
            try voiceLockStore?.save(profile)
        } catch {
            return false
        }
        voiceLockProfiles[key] = profile
        voiceLockProfile = profile
        return true
    }
}

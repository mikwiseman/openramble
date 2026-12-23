import Observation

/// Counts how often something changes that is shown to the person: a view that
/// reads the same values would be drawn again as often.
@MainActor
final class StateWatch {
    private(set) var changes = 0
    private let read: @MainActor () -> Void

    init(_ read: @escaping @MainActor () -> Void) {
        self.read = read
        look()
    }

    /// Watches what the menu bar and the window show of the app at rest.
    convenience init(_ state: AppState) {
        self.init {
            _ = (state.dictationState, state.meetingState, state.isHandsFreeActive, state.waitingWords)
            _ = (state.modelState, state.upgradeState, state.hebrewModelState, state.diarizationModelState)
            _ = (state.isPreparingEngine, state.enginePreparation, state.isEngineReady, state.hasEngineBeenReady)
            _ = (state.accessibilityGranted, state.accessibilityState, state.accessibilityReturnedWithoutGrant)
            _ = (state.microphoneGranted, state.microphoneRefused, state.systemAudioPermission, state.lastNotice)
            _ = (state.remainingDownloadMegabytes, state.activeModelName, state.hasHebrewKeyboard)
            _ = (state.recoveredRecordingCount, state.recordingRecoveryStorageFaulted, state.pendingRecoveryDrafts)
            _ = state.newestRecoveredRecording
            _ = (state.history, state.recordings, state.importActivity, state.loadedTranscripts, state.lastDictation)
            _ = (state.recoveredText, state.earlierTakes, state.isVoiceUpgradeOfferPresented, state.rambleStats)
            _ = (state.liveCaptureHealth, state.liveMicrophoneHealth, state.liveDuration, state.liveTranscript)
            _ = (state.voiceLockProfiles, state.voiceLockTeachingState, state.replacements, state.snippets)
        }
    }

    private func look() {
        withObservationTracking {
            read()
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.changes += 1
                self?.look()
            }
        }
    }
}

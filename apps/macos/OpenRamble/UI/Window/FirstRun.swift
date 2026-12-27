import DictationCore
import LocalASR

/// When the window opens on Welcome by itself.
enum FirstRun {
    /// Whoever has said something with Ramble is past it, also when an earlier
    /// version was closed in the middle of its setup. What is still missing is
    /// asked for on Home.
    static func isOver(isFinished: Bool, dictations: Int, recordings: Int, counted: Int) -> Bool {
        isFinished || dictations > 0 || recordings > 0 || counted > 0
    }
}

extension AppState {
    /// Asked when the app starts and when it is opened again. Once it is over,
    /// it stays over: deleting everything later does not bring Welcome back.
    func isPastTheFirstRun() -> Bool {
        let isFinished = hasCompletedOnboarding
        let isOver = FirstRun.isOver(
            isFinished: isFinished,
            dictations: history.count,
            recordings: recordings.count,
            // Counted also where nothing is kept.
            counted: rambleStats.totalTakes
        )
        offerHomeExample(returning: isOver)
        if isOver, !isFinished { finishOnboarding() }
        return isOver
    }
}

/// One invitation on Home. Help can bring it back without changing who is heard.
enum HomeExample: Hashable {
    case voice, recording

    static let key = "homeExampleEdition"
    static let edition = 1

    var title: String {
        switch self {
        case .voice: L10n.tr("Voice Lock")
        case .recording: L10n.tr("Record")
        }
    }

    func speakerSettings(onlyMe: Bool) -> WindowRequest? {
        self == .voice || onlyMe ? .setting(.whoIsHeard) : nil
    }

    /// Nothing is captured or changed by reading an example.
    static func suggestion(canTeach: Bool, knowsVoice: Bool, hasRecording: Bool, canType: Bool) -> Self? {
        if !canType && !hasRecording { return .recording }
        if canTeach && !knowsVoice { return .voice }
        return hasRecording ? nil : .recording
    }

    enum Visit: Equatable {
        case unchecked, waiting, quiet, showing(HomeExample)
    }
}

extension AppState {
    func offerHomeExample(returning: Bool) {
        guard homeVisit == .unchecked else { return }
        let seen = defaults.integer(forKey: HomeExample.key) >= HomeExample.edition
        homeVisit = returning && !seen && canShowExample ? .waiting : .quiet
    }

    var canShowExample: Bool {
        dictationState == .idle && meetingState == .idle && !coverHistoryText
            && !isSystemAudioIntroPresented && !isScreenRecordingSetupPresented
            && voiceLockTeachingState == .idle && !isVoiceUpgradeOfferPresented
            && pendingOpenedFiles.isEmpty && onboardingLaunchRequest == nil
    }

    /// Only a deliberate visit to the front window counts, never launching in the menu bar.
    func introduceOnHome(need: HomeNeed?) {
        guard homeVisit == .waiting, isHistoryInFront(), canShowExample,
              need == nil || need == .typing, microphoneGranted, modelState.isReady,
              waitingWords == nil, pendingRecoveryDrafts.isEmpty,
              !recordingRecoveryStorageFaulted, recoveredRecordingCount == 0 else { return }
        guard let item = HomeExample.suggestion(
            canTeach: isDiarizationModelAvailable, knowsVoice: knowsVoice,
            hasRecording: !recordings.isEmpty, canType: accessibilityGranted
        ) else {
            homeVisit = .quiet
            return
        }
        homeVisit = .showing(item)
    }

    /// A take anywhere, including with the window closed, ends this visit.
    /// An invitation that never appeared can still be offered on another launch.
    func quietHomeExample() {
        if homeVisit != .quiet { homeVisit = .quiet }
    }

    func rememberHomeExample() {
        if defaults.integer(forKey: HomeExample.key) < HomeExample.edition {
            defaults.set(HomeExample.edition, forKey: HomeExample.key)
        }
    }

    @discardableResult
    func revisitHomeExample(_ choice: HomeExample? = nil) -> Bool {
        guard canShowExample else { return false }
        let preferred = choice ?? (accessibilityGranted ? .voice : .recording)
        homeVisit = .showing(isDiarizationModelAvailable ? preferred : .recording)
        return true
    }

    var homeExample: HomeExample? {
        guard case let .showing(example) = homeVisit, canShowExample else { return nil }
        return example
    }
}

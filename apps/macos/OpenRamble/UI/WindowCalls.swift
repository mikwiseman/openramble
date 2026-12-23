import Combine
import Foundation

extension AppState {
    /// The windows that what happens in the app asks for, by their identifiers:
    /// keys pressed in another app, a file opened from Finder, a new speech
    /// model. First what waits already, then each as it comes. A click in a
    /// menu does not wait for this and opens its window directly.
    func windowCalls() -> AnyPublisher<String, Never> {
        var waiting: [String] = []
        if isSystemAudioIntroPresented { waiting.append(SystemAudioIntroSheet.windowID) }
        if isScreenRecordingSetupPresented { waiting.append(ScreenRecordingSetup.windowID) }
        if !pendingOpenedFiles.isEmpty || pendingSpotlightItemID != nil { waiting.append(RecordingsWindow.windowID) }
        if isVoiceUpgradeOfferPresented { waiting.append(VoiceUpgradeView.windowID) }
        return calledWindows.prepend(waiting).eraseToAnyPublisher()
    }

    /// Asked again while it is open, a window comes to the front again: it may
    /// lie under others, and the key would seem to do nothing.
    func callWindow(_ id: String, when isNeeded: Bool) {
        if isNeeded { calledWindows.send(id) }
    }
}

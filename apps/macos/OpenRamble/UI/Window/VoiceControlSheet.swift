import AppKit
import DictationAudio
import DictationCore
import LocalASR
import SwiftUI

/// An in-app command, independent of the dictation hotkey, formatting and insertion.
struct VoiceControlSheet: View {
    let state: AppState
    let window: WindowModel
    @State private var session = VoiceControlSession { Permissions.microphoneCaptureState.isGranted }
    @Environment(\.dismiss) private var dismiss

    nonisolated static func menuTitle(for language: AppLanguage) -> String? {
        switch language {
        case .english: "Voice controls…"
        case .russian: "Голосовое управление…"
        default: nil
        }
    }

    enum Access: Equatable {
        case ready, busy, needs(Setting)
    }

    static func access(to state: AppState, on page: WindowPage) -> Access {
        guard !state.isRecognitionInProgress, !state.isPreparingEngine, !state.isInstalling,
              !state.isScreenRecordingSetupPresented, !state.isSystemAudioIntroPresented,
              state.voiceLockTeachingState == .idle, page != .game, page != .teachVoice
        else { return .busy }
        guard state.microphoneGranted else { return .needs(.permissions) }
        // After idle unload, the first command wakes the existing reader.
        guard state.modelState.isReady, state.isEngineReady || state.hasEngineBeenReady else { return .needs(.speechModel) }
        if state.voiceLockEnabled && (!state.knowsVoice || !state.diarizationModelState.isReady) {
            return .needs(.voice)
        }
        return .ready
    }

    private var access: Access { Self.access(to: state, on: window.page) }
    private var hearing: HearsChoice { state.isVoiceLockActive ? .onlyMe : .everyone }

    var body: some View {
        VoiceControlPanel(phase: session.phase, access: access, respond: respond)
            .onDisappear { session.cancel() }
            .onChange(of: access) { if access != .ready { interrupt() } }
            .onChange(of: session.phase) { if session.phase == .missed { state.pollPermissions() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                interrupt()
            }
    }

    private func interrupt() {
        // Do not take away Undo if another task briefly needs the microphone.
        if case .changed = session.phase { return }
        session.cancel()
    }

    private func respond(_ action: VoiceControlPanel.Action) {
        switch action {
        case .close: close()
        case .setup(let setting): close(.setting(setting))
        case .finish: session.finish()
        case .listen: listen()
        case .choose(let command):
            guard access == .ready else { return }
            if let route = session.choose(command, current: hearing, write: state.writeOnlyMe) { close(route) }
        case .undo:
            guard access == .ready else { return }
            if let route = session.undo(current: hearing, write: state.writeOnlyMe) { close(route) }
        }
    }

    private func close(_ request: WindowRequest? = nil) {
        session.cancel()
        dismiss()
        if let request { window.carryOut(request) }
    }

    private func listen() {
        guard NSApp.isActive, access == .ready else { return }
        let mode = hearing
        let device = state.activeVoiceLockDeviceUID
        let input = MicrophoneAudioSource(preferredInputDeviceID: state.preferredInputDeviceID)
        session.listen(to: input, hearing: mode) { samples in
            await read(samples, mode: mode, device: device)
        }
    }

    // The game reader arbitrates the local engine and keeps audio and words
    // out of history. A command never enters the game, so it must also give
    // back the separate speaker model that leaving the game would release.
    func read(_ samples: [Float], mode: HearsChoice, device: String?) async -> [VoiceCommand] {
        guard access == .ready, mode == hearing, device == state.activeVoiceLockDeviceUID else { return [] }
        let words = await state.recognizeGamePage(samples: samples, withVoice: mode.isOnlyMe, deviceUID: device)
        if mode.isOnlyMe && window.page != .game { await state.gameDiarizer.unload() }
        guard let words, !Task.isCancelled, access == .ready, mode == hearing,
              device == state.activeVoiceLockDeviceUID else { return [] }
        let choices = VoiceCommand.parse(
            words,
            showsReadsMyLips: state.showsReadsMyLipsSetting,
            showsLearnMyLips: state.showsLearnMyLipsSetting,
            showsForgetLips: state.showsForgetLearnedLipsSetting
        )
        if choices == [.hear(.onlyMe)], !state.knowsVoice || !state.diarizationModelState.isReady {
            return [.setting(.voice)]
        }
        return choices
    }
}

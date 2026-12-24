import DictationCore
import SwiftUI

// The rows of the first group: how a dictation starts, who is heard, and where
// the words go.

struct KeyRow: View {
    var state: AppState

    var body: some View {
        SettingRow(title: Setting.key.title, hint: state.hotkeyWarning) {
            ChoiceWord(
                name: Setting.key.title,
                options: DictationHotkey.allCases,
                choice: state.binding(\.hotkey)
            ) { $0.shortTitle }
        }
    }
}

struct MicrophoneRow: View {
    var state: AppState
    /// The system is asked when something is plugged in, not while the row is
    /// drawn.
    @State private var microphones = Microphones()

    var body: some View {
        SettingRow(title: Setting.microphone.title, hint: microphones.missing) {
            // The microphone that is used, also when the Mac chooses it.
            ChangeWord(value: microphones.name ?? L10n.tr("System default"), name: Setting.microphone.title) {
                Picker(Setting.microphone.title, selection: state.binding(\.inputDeviceUID)) {
                    Text(L10n.tr("System default")).tag(String?.none)
                    ForEach(microphones.all) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        .onAppear { microphones.start(for: state) }
        .onDisappear { microphones.stop() }
        .onChange(of: state.inputDeviceUID) { microphones.ask() }
    }
}

// MARK: - Who is heard

struct HearsRow: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        SettingRow(title: Setting.whoIsHeard.title) {
            // What is true now: on without a voice, the lock leaves nobody out.
            ChangeWord(value: word(onlyMe: state.isVoiceLockActive), name: Setting.whoIsHeard.title) {
                choice(onlyMe: true)
                choice(onlyMe: false)
                Divider()
                Button(L10n.mac("Teach it my voice…")) { window.go(to: .teachVoice) }
                    .disabled(!state.isDiarizationModelAvailable)
            }
            .disabled(!canChange)
        }
    }

    /// Not in the middle of a dictation, which has begun with one of the two.
    private var canChange: Bool {
        state.dictationState == .idle && (state.isDiarizationModelAvailable || state.voiceLockEnabled)
    }

    private func word(onlyMe: Bool) -> String {
        onlyMe ? L10n.mac("Only me") : L10n.mac("Everyone here")
    }

    private func choice(onlyMe: Bool) -> some View {
        Toggle(word(onlyMe: onlyMe), isOn: Binding(
            get: { state.isVoiceLockActive == onlyMe },
            // A voice that nobody has taught yet is taught first.
            set: { _ in if state.writeOnlyMe(onlyMe) { window.go(to: .teachVoice) } }
        ))
    }
}

struct VoiceRow: View {
    var state: AppState
    let window: WindowModel
    @State private var asksToForget = false

    var body: some View {
        SettingRow(title: Setting.voice.title, hint: hint) {
            if !state.isDiarizationModelAvailable {
                RowFact(L10n.tr("Unavailable on this Mac"))
            } else if let model {
                modelControl(model)
            } else {
                voiceControl
            }
            // What was learned can be deleted in every state.
            if hasVoice, !isKnownWord { MoreMenu(kind: .quiet) { forget } }
        }
        .confirmationDialog(
            L10n.tr("Delete your voice profile?"), isPresented: $asksToForget, titleVisibility: .visible
        ) {
            Button(L10n.mac("Forget my voice"), role: .destructive) { state.resetVoiceLockProfile() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac("Ramble hears everyone again until you teach it your voice."))
        }
    }

    @ViewBuilder
    private var voiceControl: some View {
        if knowledge == .all {
            ChangeWord(value: L10n.mac("Ramble knows it"), name: Setting.voice.title) {
                Button(L10n.mac("Teach again…")) { window.go(to: .teachVoice) }
                Divider()
                forget
            }
        } else {
            Button(L10n.tr("Teach")) { window.go(to: .teachVoice) }.buttonStyle(.pill)
        }
    }

    private var forget: some View {
        Button(L10n.mac("Forget my voice…"), role: .destructive) { asksToForget = true }
    }

    @ViewBuilder
    private func modelControl(_ model: ModelStatus.Supplement) -> some View {
        if let progress = model.progress {
            RowProgress(name: Setting.voice.title, fraction: progress, label: model.progressLabel)
        }
        if let title = model.actionTitle, let role = model.actionRole {
            switch role {
            case .install: Button(title) { state.installDiarizationModel() }.buttonStyle(.pill)
            case .cancel: Button(title) { state.cancelDiarizationModelInstall() }.buttonStyle(.pill)
            }
        }
    }

    private var knowledge: VoiceKnowledge {
        VoiceKnowledge.of(
            isKnown: state.knowsVoice,
            learned: state.voiceLockProfileForActiveDevice?.enrolledSeconds ?? 0,
            needed: VoiceLockGate.defaultRequiredEnrolledSeconds
        )
    }

    /// Something of the voice is saved, on any microphone.
    private var hasVoice: Bool { state.voiceLockProfile != nil || !state.voiceLockProfiles.isEmpty }

    private var isKnownWord: Bool { state.isDiarizationModelAvailable && model == nil && knowledge == .all }

    /// The small model that tells voices apart, while it is missing.
    private var model: ModelStatus.Supplement? {
        guard state.isDiarizationModelAvailable, VoiceModelPlan.isShown(
            state.diarizationModelState,
            hasSpeechModel: state.modelState.isReady,
            isWaitedFor: state.voiceLockEnabled || hasVoice
        ) else { return nil }
        return ModelStatus.speakerSupplement(
            for: state.diarizationModelState, megabytes: max(1, state.diarizationModelMegabytes)
        )
    }

    private var hint: String? {
        guard state.isDiarizationModelAvailable else { return nil }
        if model != nil { return [modelHint, whereWordsWait].joined(separator: "\n") }
        switch knowledge {
        case .all: return L10n.mac("Kept only on this Mac")
        case .nothing: return hasVoice ? L10n.mac("Kept only on this Mac") : nil
        case let .part(learned, needed):
            return L10n.mac("Learning your voice: %@ of %@ seconds.", String(learned), String(needed))
        }
    }

    private var modelHint: String {
        switch state.diarizationModelState {
        case .downloading, .verifying, .ready, .deleting: L10n.mac("Getting what tells voices apart")
        case .notInstalled: L10n.mac("Telling voices apart needs one more small download")
        case .failed, .repairRequired: L10n.mac("The download for telling voices apart failed")
        }
    }

    /// Without the model the voice cannot be checked, and then the words are
    /// held back instead of written.
    private var whereWordsWait: String {
        guard state.voiceLockEnabled, state.knowsVoice else { return L10n.tr("Dictation keeps working without it.") }
        return state.historyRetention == .never
            ? L10n.tr("Until it is here, dictations wait under Recovered Recordings in the menu.")
            : L10n.mac("Until it is here, dictations wait in the list.")
    }
}

struct LipsRow: View {
    var state: AppState

    var isDisabled: Bool {
        !LipVoiceFeatureGate.canChangeSetting(isDictationIdle: state.dictationState == .idle)
    }

    var hint: String {
        state.isLipsCameraDenied
            ? L10n.mac("Ramble may not use the camera. Allow it in System Settings.")
            : L10n.mac("The camera is on while you dictate, to tell your voice from others. No picture is kept.")
    }

    var toggleBinding: Binding<Bool> {
        Binding(
            get: { state.lipsVoiceEnabled },
            set: { newValue in
                guard !isDisabled else { return }
                state.lipsVoiceEnabled = newValue
            }
        )
    }

    var body: some View {
        if state.showsLipsSetting {
            let _ = state.lipsVoiceEnabled
            SwitchRow(title: L10n.mac("My lips"), hint: hint, isOn: toggleBinding)
                .disabled(isDisabled)
        }
    }
}

// MARK: - While I talk, and after

struct LiveWordsRow: View {
    var state: AppState

    var body: some View {
        SettingSwitch(state: state, title: Setting.liveWords.title, path: \.showsLivePreview, hint: hint)
    }

    /// A switch that is on and shows nothing looks broken: another setting
    /// hides the words.
    private var hint: String? {
        guard state.showsLivePreview, let cover = state.livePreviewCover else { return nil }
        return switch cover {
        case .coveredText: L10n.tr("Words stay hidden while “%@” is on.", Setting.cover.title)
        case .voiceLock: L10n.mac("They stay hidden while Ramble hears only you.")
        }
    }
}

struct WordsPlaceRow: View {
    var state: AppState

    var body: some View {
        SettingRow(title: Setting.wordsPlace.title) {
            ChoiceWord(
                name: Setting.wordsPlace.title,
                options: DictationOverlayPlacement.allCases,
                choice: state.binding(\.overlayPlacement)
            ) { $0.title }
        }
    }
}

struct WindowSizeRow: View {
    var state: AppState

    var body: some View {
        SettingRow(title: Setting.windowSize.title, hint: hint) {
            ChoiceWord(
                name: Setting.windowSize.title,
                options: DictationOverlaySize.allCases,
                choice: state.binding(\.overlaySize)
            ) { $0.title }
        }
    }

    /// Who makes it tiny should not have to fear missing something.
    private var hint: String? {
        state.overlaySize == .normal ? nil : L10n.mac("It still grows when something needs you")
    }
}

struct SendItRow: View {
    var state: AppState

    var body: some View {
        let enabled = state.sendItPolicy.enabledBundleIdentifiers
        SettingRow(title: Setting.sendIt.title) {
            ChangeWord(value: SendItWords.value(on: enabled), name: Setting.sendIt.title) {
                // Terminals are what it is made for. The others are added.
                Toggle(L10n.mac("In terminals"), isOn: .constant(true)).disabled(true)
                Divider()
                ForEach(SendItWords.offered(on: enabled)) { offer in
                    Toggle(offer.app.displayName, isOn: Binding(
                        get: { offer.isOn },
                        set: { state.setSendItEnabled($0, forBundleIdentifier: offer.app.bundleIdentifier) }
                    ))
                }
            }
        }
    }
}

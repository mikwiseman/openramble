import DictationCore
import SwiftUI

// The rows of the first group: how a dictation starts, who is heard, and where
// the words go.

struct KeyRow: View {
    var state: AppState

    var hint: String {
        state.hotkeyWarning ?? L10n.mac("Press twice to start hands-free. Press once more to finish.")
    }

    var body: some View {
        SettingRow(title: Setting.key.title, hint: hint) {
            ChoiceWord(
                name: Setting.key.title,
                options: DictationHotkey.allCases,
                choice: state.binding(\.hotkey)
            ) { $0.shortTitle }
        }
    }
}

struct HandsFreeEndRow: View {
    var state: AppState

    var body: some View {
        let title = Setting.handsFreeEnd.title
        SettingRow(title: title, hint: L10n.mac("Only with your hands free")) {
            ChoiceWord(name: title, options: SilencePolicy.Wait.allCases, choice: state.binding(\.handsFreeEnd)) {
                $0 == .manual ? L10n.tr("Off") : RecordingTime.spokenSeconds(Double($0.rawValue))
            }
        }
    }
}

/// Static choice titles in `MicrophoneRow`, shared with Settings search.
enum MicrophoneChoice: Sendable {
    static func systemDefaultTitle(language: AppLanguage? = nil) -> String {
        L10n.tr("System default", language: language)
    }

    static func menuTitles(language: AppLanguage? = nil) -> [String] {
        #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
        [systemDefaultTitle(language: language), trialTitle(language: language)]
        #else
        [systemDefaultTitle(language: language)]
        #endif
    }

    #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
    static func trialTitle(language: AppLanguage? = nil) -> String {
        L10n.mac("Try three built-in microphones", language: language)
    }

    static func trialHint(language: AppLanguage? = nil) -> String {
        L10n.mac("With “%@” until you quit Ramble", HearsChoice.onlyMe.title(language: language), language: language)
    }
    #endif
}

struct MicrophoneRow: View {
    var state: AppState
    /// The system is asked when something is plugged in, not while the row is
    /// drawn.
    @State private var microphones = Microphones()

    #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
    private var idle: Bool {
        state.dictationState == .idle && state.meetingState == .idle
    }

    private var ready: Bool {
        microphones.isBuiltIn && state.microphoneGranted && state.isVoiceLockActive
            && state.diarizationModelState.isReady && state.threeMicProvider?.knowsVoice == true
            && state.threeMicProvider?.joinMode() == .live
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            choice
            if let level = microphones.level {
                SettingRow(title: MicrophoneLevelSlider.title(), hint: microphones.isLow ? level.advice : nil) {
                    if level.canBeSet {
                        MicrophoneLevelSlider(microphones: microphones, level: level)
                    } else if microphones.isLow {
                        Button(L10n.tr("Open System Settings")) { microphones.turnUp() }.buttonStyle(.pill)
                    }
                }
            }
        }
        .watches(microphones, of: state)
    }

    private var choice: some View {
        SettingRow(title: Setting.microphone.title, hint: microphones.missing) {
            // The microphone that is used, also when the Mac chooses it.
            ChangeWord(value: microphones.name ?? MicrophoneChoice.systemDefaultTitle(), name: Setting.microphone.title) {
                Picker(Setting.microphone.title, selection: state.binding(\.inputDeviceUID)) {
                    Text(MicrophoneChoice.systemDefaultTitle()).tag(String?.none)
                    ForEach(microphones.all) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
                if let test = state.testMicrophones, state.threeMicProvider?.joinMode() == .live {
                    let chosen = test.choice ?? ThreeMicSettings.isEnabled(in: state.defaults)
                    Section(MicrophoneChoice.trialHint()) {
                        Toggle(MicrophoneChoice.trialTitle(), isOn: Binding(
                            get: { test.choice ?? ThreeMicSettings.isEnabled(in: state.defaults) },
                            set: { test.set($0, idle: idle, ready: ready) }
                        ))
                        .disabled(!idle || (!chosen && !ready))
                        .accessibilityHint(MicrophoneChoice.trialHint())
                    }
                }
                #endif
            }
        }
    }
}

// MARK: - Who is heard

/// Choices in the "Ramble hears" menu, shared by `HearsRow` and Settings search
/// so a new choice is searchable automatically.
enum HearsChoice: CaseIterable, Identifiable, Sendable {
    case onlyMe
    case everyone

    var id: Self { self }
    var isOnlyMe: Bool { self == .onlyMe }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .onlyMe: L10n.mac("Only me", language: language)
        case .everyone: L10n.mac("Everyone here", language: language)
        }
    }

    static func teachTitle(language: AppLanguage? = nil) -> String {
        L10n.mac("Teach it my voice…", language: language)
    }

    static func menuTitles(language: AppLanguage? = nil) -> [String] {
        allCases.map { $0.title(language: language) } + [teachTitle(language: language)]
    }
}

struct HearsRow: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        let hint = state.isVoiceLockActive && state.diarizationModelState.isReady
            ? L10n.mac("“%@” helps keep other voices out of the text. Saved audio can still include them.", HearsChoice.onlyMe.title())
            : nil
        SettingRow(title: Setting.whoIsHeard.title, hint: hint) {
            // What is true now: on without a voice, the lock leaves nobody out.
            ChangeWord(value: currentChoice.title(), name: Setting.whoIsHeard.title) {
                ForEach(HearsChoice.allCases) { option in
                    choice(option)
                }
                Divider()
                Button(HearsChoice.teachTitle()) { window.go(to: .teachVoice) }
                    .disabled(!state.isDiarizationModelAvailable)
            }
            .disabled(!canChange)
        }
    }

    private var currentChoice: HearsChoice {
        state.isVoiceLockActive ? .onlyMe : .everyone
    }

    /// Not in the middle of a dictation, which has begun with one of the two.
    private var canChange: Bool {
        state.dictationState == .idle && (state.isDiarizationModelAvailable || state.voiceLockEnabled)
    }

    private func choice(_ option: HearsChoice) -> some View {
        Toggle(option.title(), isOn: Binding(
            get: { state.isVoiceLockActive == option.isOnlyMe },
            // A voice that nobody has taught yet is taught first.
            set: { _ in if state.writeOnlyMe(option.isOnlyMe) { window.go(to: .teachVoice) } }
        ))
    }
}

/// Items in the "My voice" row and menu, shared with Settings search.
enum VoiceMenuChoice: CaseIterable, Sendable {
    case teach
    case knowsIt
    case teachAgain
    case whisperFirst
    case whisperAgain
    case removeWhisper
    case removeOtherLanguage
    case forget

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .teach: L10n.tr("Teach", language: language)
        case .knowsIt: L10n.mac("Ramble knows it", language: language)
        case .teachAgain: L10n.mac("Teach again…", language: language)
        case .whisperFirst: L10n.mac("Now whisper it…", language: language)
        case .whisperAgain: L10n.mac("Whisper again…", language: language)
        case .removeWhisper: L10n.mac("Remove whisper", language: language)
        case .removeOtherLanguage: L10n.mac("Remove other language", language: language)
        case .forget: L10n.mac("Forget my voice…", language: language)
        }
    }
}

struct VoiceRow: View {
    var state: AppState
    let window: WindowModel
    @State private var asksToForget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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
            // With the lips on, their own row has the button for it.
            if model == nil, state.isVoiceLockActive, state.lipReaderDownload == nil, state.voicePack.summary.showsQuietRow {
                VoicePackQuietRow(controller: state.voicePack)
                    .padding(.bottom, 10)
            }
            WhisperRow(state: state, window: window)
        }
        .saysAloud(state.problem(of: .forgetMyVoice))
        .confirmationDialog(
            L10n.tr("Delete your voice profile?"), isPresented: $asksToForget, titleVisibility: .visible
        ) {
            Button(L10n.mac("Forget my voice"), role: .destructive) { state.resetVoiceLockProfile() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text([
                L10n.mac("Ramble hears everyone again until you teach it your voice."),
                state.voiceprints.isEmpty ? nil : L10n.mac("The voices you named in recordings stay."),
            ].compactMap(\.self).joined(separator: " "))
        }
        .onAppear { state.refreshCleanerNeedsLesson() }
        .onChange(of: state.isVoiceLockActive) { state.refreshCleanerNeedsLesson() }
    }

    @ViewBuilder
    private var voiceControl: some View {
        if knowledge == .all {
            if state.cleanerNeedsLesson {
                Button(VoiceMenuChoice.teachAgain.title()) {
                    state.pendingVoiceLockExtraMark = nil
                    window.go(to: .teachVoice)
                }
                .buttonStyle(.pill)
            } else if showsMissingWhisperHint {
                Button(L10n.mac("Teach my whisper")) {
                    openExtra(.whispered)
                }
                .buttonStyle(.pill)
            }
            ChangeWord(value: VoiceMenuChoice.knowsIt.title(), name: Setting.voice.title) {
                Button(VoiceMenuChoice.teachAgain.title()) {
                    state.pendingVoiceLockExtraMark = nil
                    window.go(to: .teachVoice)
                }
                Button(
                    state.hasWhisperedVoiceMark
                        ? VoiceMenuChoice.whisperAgain.title()
                        : VoiceMenuChoice.whisperFirst.title()
                ) {
                    openExtra(.whispered)
                }
                if state.hasWhisperedVoiceMark {
                    Button(VoiceMenuChoice.removeWhisper.title()) { _ = state.removeVoiceLockMark(.whispered) }
                }
                if state.hasOtherLanguageVoiceMark {
                    Button(VoiceMenuChoice.removeOtherLanguage.title()) { _ = state.removeVoiceLockMark(.otherLanguage) }
                }
                if let door = gameDoor {
                    Button { window.go(to: .game) } label: { Text(verbatim: door) }
                }
                Divider()
                forget
            }
        } else {
            Button(VoiceMenuChoice.teach.title()) {
                state.pendingVoiceLockExtraMark = nil
                window.go(to: .teachVoice)
            }
            .buttonStyle(.pill)
        }
    }

    private func openExtra(_ mode: VoiceLockExtraMark) {
        state.pendingVoiceLockExtraMark = mode
        window.go(to: .teachVoice)
    }

    private var forget: some View {
        Button(VoiceMenuChoice.forget.title(), role: .destructive) { asksToForget = true }
    }

    private var gameDoor: String? {
        let language = L10n.shared.language
        guard GameRules.mayPlay(
            knowsVoice: state.knowsVoice,
            voiceModelReady: state.diarizationModelState.isReady,
            speechModelReady: state.modelState.isReady,
            language: language
        ), state.game != nil else { return nil }
        return GameRules.doorLabel(language: language)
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
    private var hasVoice: Bool {
        state.voiceLockProfile != nil || !state.voiceLockProfiles.isEmpty || state.problem(of: .forgetMyVoice) != nil
    }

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

    private var showsMissingWhisperHint: Bool {
        VoiceLessonFlow.showsMissingWhisperHint(
            isDiarizationModelAvailable: state.isDiarizationModelAvailable,
            isVoiceModelMissing: model != nil,
            knowsVoice: knowledge == .all,
            hasWhisperedMark: state.hasWhisperedVoiceMark
        )
    }

    private var hint: String? {
        if let problem = state.problem(of: .forgetMyVoice) { return problem }
        guard state.isDiarizationModelAvailable else { return nil }
        if model != nil { return [modelHint, whereWordsWait].joined(separator: "\n") }
        switch knowledge {
        case .all:
            var lines = [knownHint]
            if showsMissingWhisperHint {
                lines.append(L10n.tr("Your whisper isn’t taught yet."))
            }
            if state.cleanerNeedsLesson {
                lines.append(L10n.mac("To take other voices out, Ramble needs to hear you once more. 15 seconds."))
            }
            return lines.joined(separator: "\n")
        case .nothing: return hasVoice ? L10n.mac("Kept only on this Mac") : nil
        case let .part(learned, needed):
            return L10n.mac("Learning your voice: %@ of %@ seconds.", String(learned), String(needed))
        }
    }

    private var knownHint: String {
        switch (state.hasWhisperedVoiceMark, state.hasOtherLanguageVoiceMark) {
        case (true, true):
            withWhisperHelp(L10n.mac("Voice, whisper and other language. Kept only on this Mac."))
        case (true, false):
            withWhisperHelp(L10n.mac("Voice and whisper. Kept only on this Mac."))
        case (false, true):
            L10n.mac("Voice and other language. Kept only on this Mac.")
        case (false, false):
            L10n.mac("Kept only on this Mac")
        }
    }

    /// The second model leads where the person whispers. If the quiet voice
    /// files row already names what is missing, do not repeat it here. And say
    /// nothing of a model that nobody can download yet.
    private func withWhisperHelp(_ text: String) -> String {
        guard !state.secondEars.isAnyReady, !state.voicePack.summary.showsQuietRow,
              SecondEar.Language.allCases.contains(where: { state.secondEars.canDownload($0) }) else { return text }
        return [
            text, L10n.mac("Ramble writes whispers best with a second speech model. It isn’t on this Mac."),
        ].joined(separator: "\n")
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

/// Nobody has to teach a whisper or to switch it on. It is said how it goes, and
/// where it can be tried.
struct WhisperRow: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        if state.aroundFacts.isReady {
            SettingRow(
                title: L10n.mac("Whisper"),
                hint: L10n.mac("Hold %@ and whisper.", HomeWords.key(state.hotkey.shortTitle, isFirst: false))
            ) {
                TryItButton(state: state, window: window, scene: .whisper)
            }
        }
    }
}

// MARK: - While I talk, and after

/// To the place where it can be tried, and back here afterwards.
struct TryItButton: View {
    var state: AppState
    let window: WindowModel
    let scene: AroundScene

    var body: some View {
        if scene == .lips ? state.mayTryLips : state.aroundFacts.isReady {
            Button(L10n.mac("Try it")) { window.carryOut(.tryIt(scene)) }
                .buttonStyle(.pill)
                .accessibilityHint(scene == .lips ? Setting.readsMyLips.title : L10n.mac("Whisper a sentence."))
        }
    }
}

struct ReadsMyLipsRow: View {
    var state: AppState
    let window: WindowModel
    @State private var asksToForget = false

    var body: some View {
        let refusal = state.lipsCameraRefusal
        let problem = state.problem(of: .forgetLips)
        let forgetsSums = state.learnsYourLipsSummary.hasAnyStoredSums && !state.showsLearnMyLipsSetting
        let download = state.lipReaderDownload
        SettingRow(
            title: Setting.readsMyLips.title,
            hint: problem ?? refusal?.title
                ?? download?.hint.map { [$0, state.lipReaderAlsoNeeds].compactMap(\.self).joined(separator: "\n") }
                ?? state.missingLips ?? ReadsMyLipsCopy.hint
        ) {
            if let progress = download?.progress {
                RowProgress(name: Setting.readsMyLips.title, fraction: progress, label: download?.progressLabel)
            }
            if let action = download?.action {
                Button(action.title) {
                    // As on Home: everything that the lips need comes with one click.
                    if case .download = action { state.fetchLipsModels() } else { state.voicePack.perform(action) }
                }
                .buttonStyle(.pill)
            }
            if let settings = refusal?.settingsTitle {
                Button(settings) { state.openCameraSettings() }
                    .buttonStyle(.pill)
            }
            VoiceForTheLips(state: state) { window.go(to: .teachVoice) }
            if state.readsMyLips, refusal == nil, download == nil, !state.lipsNeedVoiceLock {
                TryItButton(state: state, window: window, scene: .lips)
            }
            if forgetsSums || state.knowsYourMouth {
                Button(L10n.tr("Forget")) { if forgetsSums { asksToForget = true } else { state.forgetYourMouth() } }
                    .buttonStyle(.pill)
            }
            Toggle(Setting.readsMyLips.title, isOn: state.binding(\.readsMyLips))
                .toggleStyle(BlockSwitchStyle())
                .labelsHidden()
        }
        .saysAloud(problem)
        .confirmationDialog(
            L10n.mac("Forget what Ramble learned about your lips?"),
            isPresented: $asksToForget,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Forget"), role: .destructive) { state.forgetLearnedLips() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac("What it learned about your lips is deleted from this Mac."))
        }
    }
}

struct LearnMyLipsRow: View {
    var state: AppState
    @State private var asksToForget = false

    var body: some View {
        let summary = state.learnsYourLipsSummary
        let problem = state.problem(of: .forgetLips)
        SettingRow(
            title: Setting.learnMyLips.title,
            hint: problem ?? LearnMyLipsCopy.settingsHint(for: summary)
        ) {
            if summary.hasAnyStoredSums {
                Button(L10n.tr("Forget")) { asksToForget = true }
                    .buttonStyle(.pill)
            }
            if state.showsLearnMyLipsSetting {
                Toggle(Setting.learnMyLips.title, isOn: state.binding(\.learnsYourLipsEnabled))
                    .toggleStyle(BlockSwitchStyle())
                    .labelsHidden()
            }
        }
        .saysAloud(problem)
        .confirmationDialog(
            L10n.mac("Forget what Ramble learned about your lips?"),
            isPresented: $asksToForget,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Forget"), role: .destructive) { state.forgetLearnedLips() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac("What it learned about your lips is deleted from this Mac."))
        }
    }
}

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
        case .voiceLock: L10n.tr("Words stay hidden while “%@” is on.", HearsChoice.onlyMe.title())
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
            let value = SendItWords.value(on: enabled, terminals: state.sendItPolicy.allowAllTerminals)
            ChangeWord(value: value, name: Setting.sendIt.title) {
                Toggle(SendItWords.terminalsTitle(), isOn: state.binding(\.sendItPolicy.allowAllTerminals))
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

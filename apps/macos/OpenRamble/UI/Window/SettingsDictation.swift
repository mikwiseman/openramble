import DictationCore
import SwiftUI

// How a dictation starts, who is heard, and where the words go.

struct KeyRow: View {
    var state: AppState

    var hint: String {
        if state.macUsesHotkeyToo { return L10n.mac("Your Mac uses this key too.") }
        return state.hotkeyWarning ?? L10n.mac("Press it twice to talk without holding it. Press once more to finish.")
    }

    var body: some View {
        SettingRow(title: Setting.key.title, hint: hint) {
            if state.macUsesHotkeyToo {
                Button(L10n.tr("Keyboard settings…"), action: state.openKeyboardSettings)
                    .buttonStyle(.pill)
                    .help(state.hotkeyWarning ?? "")
            }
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
        SettingRow(title: title, hint: L10n.mac("Only when you don’t hold the key")) {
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
    /// The level was low or asked for. It then stays, so that it does not go away under the
    /// pointer that turns it up.
    @State private var showsLevel = false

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
            if let level = microphones.level, showsLevel {
                SettingRow(title: microphones.isLow ? L10n.mac("Your microphone is very quiet.") : MicrophoneLevelSlider.title()) {
                    if level.canBeSet {
                        MicrophoneLevelSlider(microphones: microphones, level: level)
                    } else {
                        Button(L10n.tr("Open System Settings")) { microphones.turnUp() }.buttonStyle(.pill)
                    }
                }
            }
        }
        .watches(microphones, of: state)
        .onChange(of: microphones.isLow, initial: true) { _, isLow in if isLow { showsLevel = true } }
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
                if microphones.level != nil {
                    Section { Toggle(MicrophoneLevelSlider.title(), isOn: $showsLevel) }
                }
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

/// The two ways to listen, by the names they have everywhere.
enum HearsChoice: CaseIterable, Identifiable, Sendable {
    case onlyMe
    case everyone

    var id: Self { self }
    var isOnlyMe: Bool { self == .onlyMe }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .onlyMe: L10n.mac("Only me", language: language)
        case .everyone: L10n.mac("Everyone", language: language)
        }
    }

    static func teachTitle(language: AppLanguage? = nil) -> String {
        L10n.mac("Add my voice…", language: language)
    }
}

/// What can be done with the voice that Ramble knows, shared with Settings search.
enum VoiceMenuChoice: CaseIterable, Sendable {
    case teachFirst
    case teachAgain
    case whisperFirst
    case whisperAgain
    case removeWhisper
    case removeOtherLanguage
    case forget

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .teachFirst: L10n.tr("Add my voice", language: language)
        case .teachAgain: L10n.mac("Learn again", language: language)
        case .whisperFirst: L10n.mac("Add my whisper", language: language)
        case .whisperAgain: L10n.mac("Whisper again…", language: language)
        case .removeWhisper: L10n.mac("Remove whisper", language: language)
        case .removeOtherLanguage: L10n.mac("Remove other language", language: language)
        case .forget: L10n.mac("Delete my voice…", language: language)
        }
    }
}

/// "Only me", the same switch as on Home, with what it cannot do.
struct OnlyMeRow: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        let mark = state.switchMark(.onlyMe)
        if mark.click == .none {
            SettingRow(title: Setting.whoIsHeard.title, hint: mark.explanation()) { EmptyView() }
        } else {
            SwitchRow(
                title: Setting.whoIsHeard.title, hint: mark.explanation(),
                isOn: Binding(
                    get: { state.switchMark(.onlyMe).isOn },
                    set: { if let first = state.turn(.onlyMe, on: $0) { window.carryOut(first) } }
                )
            )
            .help(L10n.mac("Leaves out most of what others say, but someone else’s whisper can get in."))
        }
    }
}

/// What Ramble knows about the voice, with the one thing that comes next. The rest is behind three
/// dots.
struct VoiceRow: View {
    var state: AppState
    let window: WindowModel
    @State private var asksToForget = false

    var body: some View {
        SettingRow(title: Setting.voice.title, hint: hint) {
            // What was learned can be deleted in every state.
            if hasVoice { rest }
            if let model {
                modelControl(model)
            } else if let verb {
                Button(verb.title()) { act(verb) }
                    .buttonStyle(.pill)
                    .help(verb == .whisperFirst ? L10n.tr("Add your whisper, and Ramble understands it better when others talk.") : "")
            }
        }
        .confirmationDialog(
            L10n.tr("Delete your voice from Ramble?"), isPresented: $asksToForget, titleVisibility: .visible
        ) {
            Button(L10n.mac("Delete my voice"), role: .destructive) { state.resetVoiceLockProfile() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text([
                L10n.mac("Ramble then goes back to writing down what everyone says, until you add your voice again."),
                state.voiceprints.isEmpty ? nil : L10n.mac("The voices you named in recordings stay."),
            ].compactMap(\.self).joined(separator: " "))
        }
        .onAppear { state.refreshCleanerNeedsLesson() }
        .onChange(of: state.isVoiceLockActive) { state.refreshCleanerNeedsLesson() }
    }

    /// What comes next: the voice, then the whisper, then both once more.
    private var verb: VoiceMenuChoice? {
        guard state.isDiarizationModelAvailable else { return nil }
        guard knowledge == .all else { return .teachFirst }
        return !state.cleanerNeedsLesson && showsMissingWhisperHint ? .whisperFirst : .teachAgain
    }

    private var rest: some View {
        MoreMenu(kind: .quiet, name: Setting.voice.title) {
            if knowledge == .all, model == nil {
                if verb == .whisperFirst {
                    choice(.teachAgain)
                } else {
                    choice(state.hasWhisperedVoiceMark ? .whisperAgain : .whisperFirst)
                }
                if state.hasWhisperedVoiceMark { choice(.removeWhisper) }
                if state.hasOtherLanguageVoiceMark { choice(.removeOtherLanguage) }
                if let door = gameDoor {
                    Button { window.go(to: .game) } label: { Text(verbatim: door) }
                }
                Divider()
            }
            choice(.forget)
        }
    }

    private func choice(_ one: VoiceMenuChoice) -> some View {
        Button(one.title(), role: one == .forget ? .destructive : nil) { act(one) }
    }

    private func act(_ one: VoiceMenuChoice) {
        switch one {
        case .teachFirst, .teachAgain: teach(nil)
        case .whisperFirst, .whisperAgain: teach(.whispered)
        case .removeWhisper: _ = state.removeVoiceLockMark(.whispered)
        case .removeOtherLanguage: _ = state.removeVoiceLockMark(.otherLanguage)
        case .forget: asksToForget = true
        }
    }

    private func teach(_ mark: VoiceLockExtraMark?) {
        state.pendingVoiceLockExtraMark = mark
        window.go(to: .teachVoice)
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

    /// What Ramble knows about the voice, or what it needs first.
    var hint: String {
        if let problem = state.problem(of: .forgetMyVoice) { return problem }
        guard state.isDiarizationModelAvailable else { return L10n.tr("Unavailable on this Mac") }
        if model != nil { return [modelHint, whereWordsWait].compactMap(\.self).joined(separator: ". ") }
        switch knowledge {
        case .all:
            if state.cleanerNeedsLesson {
                return L10n.mac("To leave out other voices, Ramble needs to hear you read once more. It takes 15 seconds.")
            }
            if state.hasWhisperedVoiceMark { return L10n.mac("Ramble knows your voice and your whisper.") }
            return L10n.mac("Ramble knows your voice.")
        case .nothing:
            return L10n.mac("First read a few lines aloud, so that Ramble knows you.")
        case let .part(learned, needed):
            return L10n.mac("Learning your voice: %@ of %@ seconds.", String(learned), String(needed))
        }
    }

    private var modelHint: String {
        switch state.diarizationModelState {
        case .downloading, .verifying, .ready, .deleting: L10n.mac("Downloading what Ramble needs to tell voices apart")
        case .notInstalled: L10n.mac("To tell voices apart, Ramble needs one small download")
        case .failed, .repairRequired: L10n.mac("The download to tell voices apart failed")
        }
    }

    /// Without the model the voice cannot be checked, and then the words are
    /// held back instead of written.
    private var whereWordsWait: String? {
        guard state.voiceLockEnabled, state.knowsVoice else { return nil }
        return state.historyRetention == .never
            ? L10n.tr("Until then, your dictations wait in the menu under Recovered Recordings.")
            : L10n.mac("Until then, your dictations wait in Ramble.")
    }
}

/// Nobody has to teach a whisper or to switch it on. It is said how it goes, and here it can be
/// tried.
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
        if state.dictationState == .idle, scene == .lips ? state.mayTryLips : state.aroundFacts.isReady {
            Button(L10n.mac("Try it")) { window.carryOut(.tryIt(scene)) }
                .buttonStyle(.pill)
                .accessibilityHint(scene == .lips ? Setting.readsMyLips.title : L10n.mac("Whisper a sentence."))
        }
    }
}

/// The switch, and beside it the one thing that the lips wait for. The rest is behind three dots.
struct ReadsMyLipsRow: View {
    var state: AppState
    let window: WindowModel
    @State private var asksToForget = false

    var body: some View {
        let mark = state.switchMark(.lips)
        VStack(alignment: .leading, spacing: 0) {
            if mark.click == .none {
                SettingRow(title: Setting.readsMyLips.title, hint: mark.explanation()) { EmptyView() }
            } else {
                row
            }
            // With the lips on, their own row has the button for it.
            if state.isVoiceLockActive, state.lipReaderDownload == nil, state.voicePack.summary.showsQuietRow {
                VoicePackQuietRow(controller: state.voicePack)
                    .environment(\.pillsLieFlat, true)
                    .environment(\.isInSettingRow, true)
                    .padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Hairline() }
            }
        }
    }

    private var row: some View {
        let forgetsSums = state.canForgetLips
        let help = state.lipsHelp
        return SettingRow(title: Setting.readsMyLips.title, hint: hint) {
            if case let .fetching(download) = help {
                RowProgress(name: Setting.readsMyLips.title, fraction: download.fraction, label: download.label)
            }
            // Whoever once said no is asked again.
            let mayAskAgain = state.canLearnLipsFromDictations && state.lipsMayLearn == false && state.isOn(.lips)
            let hasLearned = forgetsSums || state.knowsYourMouth
            if mayAskAgain || hasLearned {
                MoreMenu(kind: .quiet, name: Setting.readsMyLips.title) {
                    if mayAskAgain { Button(Setting.learnMyLips.title) { state.lipsMayLearn = nil } }
                    if hasLearned {
                        Button(L10n.mac("Delete what it learned…"), role: .destructive) {
                            if forgetsSums { asksToForget = true } else { state.forgetYourMouth() }
                        }
                    }
                }
            }
            LipsButton(state: state, window: window, help: help)
            // The same switch as on Home, where its question is.
            Toggle(Setting.readsMyLips.title, isOn: Binding(
                get: { state.switchMark(.lips).isOn }, set: { if let first = state.turn(.lips, on: $0) { window.carryOut(first) } }
            ))
                .toggleStyle(BlockSwitchStyle())
                .labelsHidden()
                .accessibilityLabel([Setting.readsMyLips.title, hint].joined(separator: ", "))
                .help(ReadsMyLipsCopy.how())
        }
        .confirmationDialog(
            L10n.mac("Delete what Ramble learned about your lips?"),
            isPresented: $asksToForget,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Delete"), role: .destructive) { state.forgetLearnedLips() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac("What it learned about your lips is deleted from this Mac."))
        }
    }

    /// What the lips are for or wait for. While Ramble learns them, what it keeps of them stands
    /// under it.
    var hint: String {
        if let problem = state.problem(of: .forgetLips) { return problem }
        let line = state.switchMark(.lips).explanation()
        let first = [line, state.lipsHelp.words(refusal: nil)].compactMap(\.self).joined(separator: "\n")
        let learns = state.canLearnLipsFromDictations && state.lipsMayLearn == true
        return learns ? "\(first)\n\(ReadsMyLipsCopy.learns())" : first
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
                MoreMenu(kind: .quiet, name: Setting.learnMyLips.title) {
                    Button(L10n.mac("Delete what it learned…"), role: .destructive) { asksToForget = true }
                }
            }
            if state.showsLearnMyLipsSetting {
                Toggle(Setting.learnMyLips.title, isOn: state.binding(\.learnsYourLipsEnabled))
                    .toggleStyle(BlockSwitchStyle())
                    .labelsHidden()
            }
        }
        .saysAloud(problem)
        .confirmationDialog(
            L10n.mac("Delete what Ramble learned about your lips?"),
            isPresented: $asksToForget,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Delete"), role: .destructive) { state.forgetLearnedLips() }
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
    /// hides the words. When it is off, say that pointing still shows them.
    private var hint: String? {
        if let cover = state.livePreviewCover {
            return state.showsLivePreview ? cover.explanation() : nil
        }
        return state.showsLivePreview ? nil : L10n.mac("Point at the dictation window to see them.")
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
        state.overlaySize == .normal ? nil : L10n.mac("It gets bigger when you point at it, or when you need to do something.")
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

/// Off, or the AI apps that are told. The list is the switch.
struct WhisperNoteRow: View {
    var state: AppState

    var body: some View {
        let chosen = state.whisperNotePolicy.bundleIdentifiers
        SettingRow(title: Setting.whisperNote.title, hint: L10n.mac("Adds a line under the text with the words you whispered.")) {
            let value = SendItWords.value(on: chosen, of: WhisperNotePolicy.apps, terminals: false)
            ChangeWord(value: value, name: Setting.whisperNote.title) {
                ForEach(SendItWords.offered(on: chosen, of: WhisperNotePolicy.apps)) { offer in
                    Toggle(offer.app.displayName, isOn: Binding(
                        get: { offer.isOn },
                        set: { state.setWhisperNote($0, forBundleIdentifier: offer.app.bundleIdentifier) }
                    ))
                }
            }
        }
    }
}

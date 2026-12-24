import DictationCore
import LocalASR
import SwiftUI

/// The first run: what Ramble is in one sentence, the three things it needs,
/// and Start. The reeds at the foot grow with the download, and while it runs
/// the person can teach Ramble their voice.
struct WelcomePage: View {
    var state: AppState
    let window: WindowModel
    /// Opened from Settings, by a person who has all of this already.
    @State private var isAgain = false
    @State private var isTeaching = false
    /// The voice is known, and the speech model came after the lesson.
    @State private var isInCafe = false

    var body: some View {
        // One page, so what it does when it comes and goes happens once.
        ZStack {
            if isTeaching {
                VoicePage(state: state, window: window, leave: { isTeaching = false }, isOver: isInCafe)
            } else {
                steps
            }
        }
        .onAppear {
            if state.hasCompletedOnboarding { isAgain = true }
        }
        // Whoever has all three and goes another way has finished as well.
        .onDisappear {
            state.forgetLesson()
            if state.microphoneGranted, state.accessibilityGranted, state.modelState.isReady { state.finishOnboarding() }
        }
        .onChange(of: state.onboardingLaunchRequest, initial: true) { _, request in
            guard let request else { return }
            isAgain = request.isReplay
            state.consumeOnboardingLaunchRequest()
        }
    }

    private var steps: some View {
        GeometryReader { sheet in
            let place = WelcomePlace(sheet: sheet.size.height, offersVoice: voice != nil)
            PageWithFoot(foot: place.foot, reachesUp: true) {
                ScrollView {
                    words
                        .frame(maxWidth: 636, alignment: .leading)
                        .padding(.horizontal, 32)
                        .padding(.top, place.top)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            } bottom: {
                GrowingReeds(state: state, place: place)
            }
        }
        // Under the strip of the window's own buttons, which takes the clicks
        // there.
        .overlay(alignment: .topTrailing) {
            LanguageWord().padding(.top, WindowSize.bar).padding(.trailing, 32)
        }
        .background {
            if isAgain {
                Button("", action: leave)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.mac("Think out loud in a loud room."))
                .written(WindowType.welcome)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.mac("Ramble writes what you say. It all happens on this Mac."))
                .written(WindowType.lead, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            MicrophoneStep(state: state)
            TypingStep(state: state)
            ModelStep(state: state)
            if let voice {
                VoiceStep(step: voice, offersCafe: voice.isDone && state.canVisitCafe) {
                    isInCafe = voice.isDone
                    isTeaching = true
                }
            }
            MoreModels(state: state)
            WayOut(state: state, isAgain: isAgain, leave: leave).padding(.top, 14)
        }
    }

    private var voice: WelcomeVoice? {
        WelcomeVoice(
            isAvailable: state.isDiarizationModelAvailable,
            isKnown: state.knowsVoice,
            voiceModel: state.diarizationModelState,
            speechModel: state.modelState
        )
    }

    private func leave() {
        state.finishOnboarding()
        if isAgain { window.leave() } else { window.go(to: .home) }
    }
}

// MARK: - The three things

/// What it is for, what macOS calls it, and its button or its check mark.
private struct StepRow<Control: View>: View {
    private static var name: WindowType.Role {
        WindowType.Role(face: .text, size: 17, lineHeight: 24, tracking: 0, tabular: false)
    }

    let title: String
    let hint: String
    let isDone: Bool
    /// The button stays beside the check mark: there is one more thing to do.
    var keepsControl = false
    @ViewBuilder let control: () -> Control

    var body: some View {
        RowLayout {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).written(Self.name)
                Text(hint)
                    .written(WindowType.small, Bauspiel.Palette.caption)
                    .monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isDone ? L10n.tr("Done") : "")
            HStack(spacing: 8) {
                if keepsControl || !isDone { control() }
                if isDone {
                    ToolIcon(symbol: "checkmark", size: 22)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .padding(.trailing, 14)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.bottom, 8)
        .frame(minHeight: 60)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

private struct MicrophoneStep: View {
    var state: AppState

    var body: some View {
        let step = WelcomeStep.microphone(isGranted: state.microphoneGranted, isRefused: state.microphoneRefused)
        let title = L10n.mac("Hear you")
        StepRow(title: title, hint: step.hint, isDone: step.isDone) {
            ForEach(step.acts, id: \.self) { act in
                Button(act.title) {
                    if act == .microphoneSettings { state.openMicrophoneSettings() } else { state.requestMicrophone() }
                }
                .buttonStyle(.pill(.ink))
                .accessibilityLabel("\(act.title), \(title)")
            }
        }
    }
}

private struct TypingStep: View {
    var state: AppState
    @State private var asksToRepair = false

    var body: some View {
        let step = WelcomeStep.typing(
            state.accessibilityState,
            returnedWithoutGrant: state.accessibilityReturnedWithoutGrant,
            modelState: state.modelState
        )
        let title = L10n.mac("Type for you")
        StepRow(title: title, hint: step.hint, isDone: step.isDone) {
            FlowRow(spacing: 8, lineSpacing: 8) {
                ForEach(step.acts, id: \.self) { act in
                    Button(act.title) { carryOut(act) }
                        .buttonStyle(.pill(act == step.acts.last ? .ink : .quiet))
                        .disabled(act == .repairLater)
                        .help(help(act))
                        .accessibilityLabel("\(act.title), \(title)")
                        .accessibilityHint(help(act))
                }
            }
        }
        .confirmationDialog(
            L10n.tr("Repair Accessibility access?"), isPresented: $asksToRepair, titleVisibility: .visible
        ) {
            Button(L10n.tr("Reset Ramble’s access and relaunch"), role: .destructive) { state.repairAccessibility() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("macOS will remove only Ramble’s Accessibility entries. After the relaunch you will need to grant access again."))
        }
    }

    private func carryOut(_ act: WelcomeStep.Act) {
        switch act {
        case .allowTyping: state.requestAccessibility()
        case .typingSettings: state.openAccessibilitySettings()
        case .showFile: state.revealApplicationForAccessibility()
        case .repair, .askRepair: asksToRepair = true
        case .repairLater, .allowMicrophone, .microphoneSettings: break
        }
    }

    private func help(_ act: WelcomeStep.Act) -> String {
        switch act {
        case .repair, .askRepair: L10n.tr("Removes Ramble’s old Accessibility entry and relaunches the app.")
        case .repairLater: L10n.tr("Available once the model has downloaded.")
        case .allowTyping, .typingSettings, .showFile, .allowMicrophone, .microphoneSettings: ""
        }
    }
}

private struct ModelStep: View {
    var state: AppState

    var body: some View {
        let status = ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .onboarding,
            downloadMegabytes: state.remainingDownloadMegabytes,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine,
            hasMirror: state.modelHasMirror
        )
        let model = WelcomeModel(state.modelState, status: status)
        StepRow(title: L10n.mac("Know the words"), hint: model.hint, isDone: model.isDone) {
            ModelControls(status: status, progress: model.progress, acts: model.acts, isMain: true) { act in
                if act == .cancel { state.cancelModelInstall() } else { state.installModel() }
            }
        }
        // The state changes many times while it downloads, these words only
        // when there is something new to say.
        .onChange(of: status.announcement) { _, now in
            SystemAccessibilityAnnouncer().announce(now, urgent: status.tone == .failure)
        }
    }
}

private struct VoiceStep: View {
    let step: WelcomeVoice
    /// The lesson can be heard in a café now.
    let offersCafe: Bool
    /// Opens the page of the lesson, to read or to see the café.
    let open: () -> Void

    var body: some View {
        let title = L10n.mac("Know your voice")
        let act = offersCafe ? L10n.mac("Try it in a café") : L10n.tr("Teach")
        StepRow(title: title, hint: step.hint, isDone: step.isDone, keepsControl: offersCafe) {
            Button(act, action: open)
                .buttonStyle(.pill)
                .disabled(!step.canTeach)
                .accessibilityLabel("\(act), \(title)")
        }
    }
}

/// A download's bar and buttons.
private struct ModelControls: View {
    let status: ModelStatus
    let progress: Double?
    let acts: [ModelStatus.Action]
    let isMain: Bool
    let carryOut: (ModelStatus.Action) -> Void

    var body: some View {
        FlowRow(spacing: 8, lineSpacing: 8) {
            if let progress {
                ShareBar(share: progress)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status.title)
                    .accessibilityValue(status.progressLabel ?? "")
                    .help(status.progressLabel ?? "")
            }
            ForEach(acts, id: \.self) { act in
                Button(status.title(for: act)) { carryOut(act) }
                    .buttonStyle(.pill(kind(act)))
                    .accessibilityHint(status.hint(for: act))
            }
        }
    }

    private func kind(_ act: ModelStatus.Action) -> PillButtonStyle.Kind {
        if act == .cancel { return .quiet }
        return isMain ? .ink : .soft
    }
}

/// How much of a download is here.
private struct ShareBar: View {
    let share: Double

    var body: some View {
        Capsule()
            .fill(Bauspiel.Palette.wellHi)
            .frame(width: 120, height: 6)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Bauspiel.Palette.ink)
                    .frame(width: max(6, 120 * min(1, max(0, share))), height: 6)
            }
            // In one line with the button beside it.
            .frame(height: WindowSize.pill)
    }
}

/// Models that are offered and not needed: a newer one, while the old one goes
/// on writing, and Hebrew for a Mac with a Hebrew keyboard.
private struct MoreModels: View {
    var state: AppState

    var body: some View {
        if let upgrade = state.upgradeState {
            let status = ModelStatus.upgrade(
                state: upgrade,
                downloadMegabytes: state.remainingDownloadMegabytes,
                modelName: state.availableUpgradeName
            )
            row(status) { act in
                if act == .cancel { state.cancelModelInstall() } else { state.installModel() }
            }
        }
        if state.isHebrewModelAvailable, state.offersHebrewModelInSetup {
            let status = ModelStatus.hebrew(
                state: state.hebrewModelState,
                place: .onboarding,
                downloadMegabytes: state.hebrewModelMegabytes,
                hasKeyboard: state.hasHebrewKeyboard
            )
            row(status) { act in
                switch act {
                case .cancel: state.cancelHebrewModelInstall()
                case .keyboardSettings: state.openKeyboardSettings()
                case .install, .upgrade, .retry, .repair, .delete: state.installHebrewModel()
                }
            }
        }
    }

    private func row(_ status: ModelStatus, carryOut: @escaping (ModelStatus.Action) -> Void) -> some View {
        StepRow(
            title: status.title, hint: status.progressLabel ?? status.detail ?? "", isDone: status.tone == .success
        ) {
            ModelControls(
                status: status, progress: status.progress, acts: status.actions, isMain: false, carryOut: carryOut
            )
        }
    }
}

// MARK: - The way out

private struct WayOut: View {
    var state: AppState
    let isAgain: Bool
    let leave: () -> Void

    var body: some View {
        let exit = WelcomeExit(
            isAgain: isAgain,
            hearsYou: state.microphoneGranted,
            typesForYou: state.accessibilityGranted,
            knowsTheWords: state.modelState.isReady
        )
        HStack(spacing: 8) {
            Button(exit == .done ? L10n.tr("Done") : L10n.tr("Start"), action: leave)
                .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                .keyboardShortcut(.defaultAction)
                .disabled(exit == .notYet)
            if exit == .notYet {
                Button(L10n.tr("Not now"), action: leave)
                    .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
            }
        }
    }
}

// MARK: - The language and the field

/// A person who cannot read the page still finds the one word that changes it:
/// a globe, and the language by its own name.
private struct LanguageWord: View {
    var body: some View {
        let own = AppLanguage.suggested(by: MacLanguages.preferred)
        HStack(spacing: 6) {
            ToolIcon(symbol: "globe", size: 16)
                .foregroundStyle(Bauspiel.Palette.secondary)
                .accessibilityHidden(true)
            ChangeWord(
                value: L10n.shared.language.title, name: L10n.tr("Interface language"), role: WindowType.small
            ) {
                Picker(L10n.tr("Interface language"), selection: language) {
                    ForEach(own) { Text($0.title).tag($0) }
                    if !own.isEmpty { Divider() }
                    ForEach(AppLanguage.listed.filter { !own.contains($0) }) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    private var language: Binding<AppLanguage> {
        Binding(get: { L10n.shared.language }, set: { L10n.shared.language = $0 })
    }
}

private struct GrowingReeds: View {
    var state: AppState
    let place: WelcomePlace

    var body: some View {
        // No microphone is open here, so there is no sun.
        QuietReeds()
            .frame(height: place.field * WelcomeModel.growth(state.modelState))
            .frame(height: place.foot, alignment: .bottom)
    }
}

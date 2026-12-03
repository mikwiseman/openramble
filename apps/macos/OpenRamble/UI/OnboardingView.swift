import AppKit
import DictationCore
import LocalASR
import SwiftUI

/// First launch: from installation to a verified dictation and the feature
/// guide.
///
/// Four steps on the page: the key that answers your hand, one setup block,
/// a try-out where the first words land, and the guide.
struct OnboardingView: View {
    @ObservedObject var state: AppState
    let onFinish: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: OnboardingStep
    @State private var movingForward = true
    @State private var trial = ""
    @State private var trialStartCount = 0
    @State private var selectedPrompt: OnboardingTryOutPrompt = .cleanUp
    @State private var guideTopic: FeatureGuideTopic = .dictation
    @State private var showAccessibilityRepairConfirmation = false
    @FocusState private var trialFocused: Bool
    @StateObject private var keyEcho = KeyEcho()

    /// - Parameter step: where to open. `nil` picks the first step that still
    ///   has something to do.
    init(state: AppState, step: OnboardingStep? = nil, onFinish: @escaping () -> Void) {
        self.state = state
        self.onFinish = onFinish
        _step = State(initialValue: step ?? OnboardingStep.first(
            microphoneGranted: state.microphoneGranted,
            accessibilityGranted: state.accessibilityGranted
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.horizontal, step == .guide ? 32 : 48)
                .padding(.top, step == .guide ? 28 : 38)
                .padding(.bottom, 12)
                .id(step)
                .transition(
                    reduceMotion
                        ? .identity
                        : .push(from: movingForward ? .trailing : .leading)
                )

            BlockDivider(inset: 0)

            VStack(spacing: 8) {
                ZStack {
                    OnboardingProgressDots(step: step)

                    HStack {
                        if step.hasPrevious {
                            Button(L10n.tr("Back")) { back() }
                                .buttonStyle(QuietButtonStyle())
                                .accessibilityHint(L10n.tr("Go back to step %@", String(describing: step.rawValue)))
                                .disabled(isDictationBusy)
                        }
                        Spacer()
                        nextButton
                    }
                }

                // Centered below the step indicator so the footer stays optically balanced.
                Text(navigationBlockReason ?? " ")
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityHidden(navigationBlockReason == nil)
            }
            .padding(.horizontal, 32)
            .padding(.top, 16)
            .padding(.bottom, 18)
        }
        .frame(width: 760, height: 700)
        .background(SurfacePalette.canvas(for: colorScheme))
        .tint(Bauspiel.Palette.ink)
        .confirmationDialog(
            L10n.tr("Repair Accessibility access?"),
            isPresented: $showAccessibilityRepairConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Reset OpenRamble's access and relaunch"), role: .destructive) {
                state.repairAccessibility()
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("macOS will remove only OpenRamble's Accessibility entries. After the relaunch you will need to grant access again."))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcome
        case .setup: setup
        case .tryIt: tryIt
        case .guide: guide
        }
    }

    // MARK: - Step 1: Welcome

    /// One thing on the screen: the key. Pressing the real key presses the cap
    /// and says that it is the one.
    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)

            BrandMarkGlyph(size: 44)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(width: 56, height: 56)
                .padding(.bottom, 20)
                .accessibilityHidden(true)

            LabelText(L10n.mac("Hold, speak, let go"), role: Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(L10n.tr("The words appear at your cursor, in any app."))
                .bauspiel(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .padding(.top, 8)

            KeyCap(title: state.hotkey.shortTitle, size: .hero, isPressed: keyEcho.isDown)
                .padding(.top, 32)

            HStack(spacing: 6) {
                if keyEcho.wasPressed {
                    SignView(sign: .done, size: 16)
                        .transition(.scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                }
                Text(keyEcho.wasPressed
                    ? L10n.tr("That is your dictation key.")
                    : L10n.tr("Press %@ to find it.", String(describing: state.hotkey.title)))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(keyEcho.wasPressed ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
            }
            .frame(height: 20)
            .padding(.top, 16)
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: keyEcho.wasPressed)
            .accessibilityHidden(true)

            Spacer(minLength: 18)

            // The whole scope, before setup.
            HStack(spacing: 8) {
                welcomePillar(
                    symbol: "waveform",
                    title: L10n.tr("Dictation anywhere"),
                    detail: L10n.tr("Hold or double-press in any app")
                )
                welcomePillar(
                    symbol: "text.badge.checkmark",
                    title: L10n.tr("Clean Verbatim"),
                    detail: L10n.tr("Removes fillers without rewriting")
                )
                welcomePillar(
                    symbol: "person.2",
                    title: L10n.tr("Meetings and screen"),
                    detail: L10n.tr("Local speakers and summaries")
                )
                welcomePillar(
                    symbol: "laptopcomputer",
                    title: L10n.tr("100% offline"),
                    detail: L10n.tr("No account, open source")
                )
            }
            .padding(.bottom, 8)

            HStack(alignment: .top, spacing: 12) {
                ToolIcon(symbol: "laptopcomputer")
                    .foregroundStyle(Bauspiel.Palette.ink)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PrivacySentence.text)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L10n.tr("No account. Free and open source."))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentBlock(padding: 12)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            let state = state
            keyEcho.start { [weak state] in state?.hotkey ?? SettingsDefaults.hotkey }
        }
        .onDisappear { keyEcho.stop() }
    }

    private func welcomePillar(symbol: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ToolIcon(symbol: symbol, size: 20)
                .foregroundStyle(Bauspiel.Palette.ink)
                .padding(.bottom, 2)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 12)
    }

    // MARK: - Step 2: Setup

    /// One unified setup card holding the speech model, both permissions, and
    /// the dictation key choice.
    private var setup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OnboardingStepHeader(
                    title: L10n.tr("Set up OpenRamble"),
                    subtitle: L10n.tr("One download, two permissions — speech never leaves this Mac.")
                )
                .padding(.bottom, 26)

                VStack(spacing: 0) {
                    ModelStatusView(
                        status: modelCard,
                        symbol: "waveform.circle",
                        install: state.installModel,
                        cancel: state.cancelModelInstall,
                        delete: state.deleteModel
                    )
                    if state.offersHebrewModelInSetup {
                        BlockDivider(inset: 56)
                        ModelStatusView(
                            status: ModelStatus.hebrew(
                                state: state.hebrewModelState,
                                place: .onboarding,
                                downloadMegabytes: state.hebrewModelMegabytes,
                                hasKeyboard: state.hasHebrewKeyboard
                            ),
                            symbol: "globe",
                            install: state.installHebrewModel,
                            cancel: state.cancelHebrewModelInstall,
                            delete: state.deleteHebrewModel,
                            openKeyboardSettings: state.openKeyboardSettings
                        )
                    }
                    BlockDivider(inset: 56)

                    OnboardingPermission(
                        status: PermissionStatus(
                            title: L10n.tr("Microphone"),
                            detail: L10n.tr("Hears your voice during dictation and recordings you start."),
                            granted: state.microphoneGranted
                        ),
                        symbol: "mic.fill",
                        action: state.requestMicrophone
                    )
                    BlockDivider(inset: 56)
                    OnboardingPermission(
                        status: PermissionStatus.accessibility(
                            state: state.accessibilityState,
                            detail: L10n.tr("Notices your dictation key and types the finished text at your cursor.")
                        ),
                        symbol: "accessibility",
                        action: performAccessibilityAction
                    ) {
                        if needsAccessibilityRepair {
                            HStack(spacing: 8) {
                                Button {
                                    state.revealApplicationForAccessibility()
                                } label: {
                                    LabelText(L10n.tr("Show the app in Finder"))
                                }
                                Button {
                                    state.openAccessibilitySettings()
                                } label: {
                                    LabelText(L10n.tr("Open System Settings"))
                                }
                            }
                            .buttonStyle(SoftButtonStyle())
                            .padding(.top, 6)
                        }
                        if AccessibilityRepairLink.isShown(
                            state: state.accessibilityState,
                            returnedWithoutGrant: state.accessibilityReturnedWithoutGrant
                        ) {
                            AccessibilityRepairLinkButton(modelState: state.modelState) {
                                showAccessibilityRepairConfirmation = true
                            }
                            .padding(.top, 4)
                        }
                    }
                    BlockDivider(inset: 56)
                    BlockRow(
                        title: L10n.tr("Dictation key"),
                        detail: L10n.tr("Hold to talk, or double-press to speak hands-free."),
                        symbol: "keyboard"
                    ) {
                        Picker("", selection: $state.hotkey) {
                            ForEach(DictationHotkey.allCases, id: \.self) { key in
                                Text(key.title).tag(key)
                            }
                        }
                        .labelsHidden()
                        .tint(Bauspiel.Palette.ink)
                        .accessibilityLabel(L10n.tr("Dictation key"))
                    }
                }
                .groupedCardSurface()

                HStack(alignment: .top, spacing: 8) {
                    ToolIcon(symbol: "keyboard", size: 16)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Text(L10n.tr("Accessibility is used only to notice your dictation key and insert finished text. Other keystrokes are never logged or stored. Input Monitoring is not needed."))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 6)
                .padding(.top, 14)
            }
            .padding(.bottom, 8)
        }
        .scrollIndicators(.hidden)
    }

    private var modelCard: ModelStatus {
        ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .onboarding,
            downloadMegabytes: state.remainingDownloadMegabytes,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine,
            hasMirror: state.modelHasMirror
        )
    }

    private var needsAccessibilityRepair: Bool {
        if case .failed = state.accessibilityState { return true }
        return false
    }

    private func performAccessibilityAction() {
        switch state.accessibilityState {
        case .denied:
            state.requestAccessibility()
        case .waitingForSettings:
            state.openAccessibilitySettings()
        case .failed:
            showAccessibilityRepairConfirmation = true
        case .repairing, .granted:
            break
        }
    }

    // MARK: - Step 3: Interactive Try-Out Playground

    /// Teach by doing: three practice prompts over a soft block where the
    /// person's first spoken words land.
    private var tryIt: some View {
        VStack(alignment: .leading, spacing: 16) {
            OnboardingStepHeader(
                title: L10n.tr("Hold %@ and say something.", String(describing: state.hotkey.shortTitle)),
                subtitle: L10n.tr("Let go when you are done. The words land in the note below.")
            )

            HStack(spacing: 8) {
                OnboardingPromptTray(selection: $selectedPrompt) {
                    if !trialSucceeded { trial = "" }
                    trialFocused = true
                }
                .disabled(isDictationBusy)
                Spacer()
                if !trial.isEmpty {
                    Button(L10n.tr("Clear")) {
                        trial = ""
                        trialFocused = true
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(isDictationBusy)
                }
            }

            if let line = modelCard.setupLine {
                HStack(spacing: 8) {
                    if state.isPreparingEngine {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Bauspiel.Palette.ink)
                            .accessibilityHidden(true)
                    }
                    Text(line)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(modelCard.announcement)
            }

            // Where the first words land: the person's words, in the system face.
            ZStack(alignment: .topTrailing) {
                TextEditor(text: $trial)
                    .font(Bauspiel.Typography.words.font())
                    .lineSpacing(Bauspiel.Typography.words.lineHeight - Bauspiel.Typography.words.size * 1.2)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(minHeight: 130, maxHeight: .infinity)
                    .focused($trialFocused)
                    .scrollContentBackground(.hidden)
                    .onAppear { trialFocused = true }
                    .accessibilityLabel(L10n.tr("Trial dictation field"))
                    .overlay(alignment: .topLeading) {
                        if trial.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                LabelText(L10n.tr("Try saying"), role: Bauspiel.Typography.smallLabel)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                                Text(selectedPrompt.phrase())
                                    .bauspiel(Bauspiel.Typography.words)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.leading, 5)
                            .padding(.top, 1)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(20)

                Group {
                    if trialSucceeded {
                        trialState(sign: .done, title: L10n.mac("Dictation works"))
                    } else if isListening {
                        trialState(sign: .sky, title: L10n.tr("Listening"))
                    }
                }
                .padding(14)
                .accessibilityHidden(true)
            }
            .contentBlock(padding: 0)
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: trialSucceeded)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isListening)

            Text(selectedPrompt.note(hotkeyTitle: state.hotkey.title))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            // The key, and what it does now.
            HStack(alignment: .center, spacing: (4 * Bauspiel.grid)) {
                DictationKeyMenu(
                    hotkey: $state.hotkey,
                    isPressed: isListening && !state.isHandsFreeActive
                )
                .disabled(isDictationBusy)

                VStack(alignment: .leading, spacing: 4) {
                    if trialSucceeded {
                        HStack(spacing: 8) {
                            SignView(sign: .done, size: 16)
                            LabelText(L10n.mac("Dictation works"), role: Bauspiel.Typography.heading)
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                        .accessibilityElement(children: .combine)
                        Text(L10n.tr("Continue to see all shortcuts, voice commands, and local meeting tools."))
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if isDictationBusy {
                        // Escape cancels while the take listens or writes.
                        HStack(spacing: 8) {
                            StateGlyphView(glyph: isListening ? .listening : .working, size: 16)
                            LabelText(isListening ? L10n.tr("Listening") : L10n.mac("Writing"), role: Bauspiel.Typography.heading)
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(isListening ? L10n.tr("Recording") : L10n.mac("Writing"))
                        EscapeHint()
                    } else if let warning = state.hotkeyWarning {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            StateGlyphView(glyph: .attention, size: 16)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                            Text(warning)
                                .bauspiel(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(L10n.tr("Key warning. %@", String(describing: warning)))
                    } else {
                        LabelText(L10n.mac("Hold, speak, let go"), role: Bauspiel.Typography.heading)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        Text(L10n.tr("Hold to talk. Double-press for hands-free.") + " " + L10n.tr("Click the key to choose another."))
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 10)

                if !trialSucceeded {
                    HStack(spacing: 8) {
                        if isDictationBusy {
                            Button(L10n.tr("Cancel Dictation")) { state.cancelCurrentDictation() }
                                .buttonStyle(SoftButtonStyle())
                                .accessibilityHint(L10n.tr("Stops the current dictation so you can continue setup."))
                        }
                        Button(L10n.tr("Skip the try-out")) { forward() }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(isDictationBusy)
                            .accessibilityHint(
                                isDictationBusy ? L10n.tr("Finish or cancel the current dictation first") : ""
                            )
                    }
                    .fixedSize()
                }
            }
            .frame(minHeight: KeyCap.Size.large.height + KeyCap.Size.large.travel)
            .padding(.bottom, 4)
        }
    }

    /// A state beside the words: its sign and its label. No colour behind it.
    private func trialState(sign: Sign, title: String) -> some View {
        HStack(spacing: 6) {
            SignView(sign: sign, size: 16)
            LabelText(title, role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
        }
        .transition(.opacity)
    }

    // MARK: - Step 4: Feature Guide

    private var guide: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                LabelText(L10n.tr("Everything OpenRamble can do"), role: Bauspiel.Typography.display)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.tr("OpenRamble lives in your menu bar at the top of the screen. You can open this guide again anytime from Settings or the Help menu."))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)

            FeatureGuideView(state: state, selectedTopic: $guideTopic)
        }
    }

    private var isListening: Bool {
        state.dictationState == .preparing || state.dictationState == .listening
    }

    // MARK: - Navigation

    private var nextButton: some View {
        Button {
            if step.isLast {
                finishOnboarding()
            } else {
                if step.downloadsOnContinue(modelState: state.modelState) {
                    state.installModel()
                }
                forward()
            }
        } label: {
            LabelText(step.continueTitle(
                modelState: state.modelState,
                downloadMegabytes: state.remainingDownloadMegabytes
            ))
        }
        .keyboardShortcut(.defaultAction)
        .disabled(navigationBlockReason != nil)
        .accessibilityHint(navigationBlockReason ?? "")
        .prominentActionButtonStyle()
    }

    private var navigationBlockReason: String? {
        OnboardingGate.blockReason(
            step: step,
            conditions: OnboardingConditions(state: state, trialSucceeded: trialSucceeded)
        )
    }

    private var trialSucceeded: Bool {
        state.successfulDictationCount > trialStartCount
            && !trial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isDictationBusy: Bool { state.dictationState.isBusy }

    private func forward() {
        guard let next = step.next else { return }
        if next == .tryIt { trialStartCount = state.successfulDictationCount }
        movingForward = true
        withAnimation(stepTransition) { step = next }
    }

    private func back() {
        guard !isDictationBusy else { return }
        guard let previous = step.previous else { return }
        movingForward = false
        withAnimation(stepTransition) { step = previous }
    }

    private var stepTransition: Animation? {
        reduceMotion ? nil : Bauspiel.Motion.slide
    }

    private func finishOnboarding() {
        guard !isDictationBusy else { return }
        onFinish()
        dismiss()
    }
}

extension OnboardingConditions {
    @MainActor
    init(state: AppState, trialSucceeded: Bool) {
        self.init(
            microphoneGranted: state.microphoneGranted,
            accessibilityGranted: state.accessibilityGranted,
            modelState: state.modelState,
            isDictationBusy: state.dictationState.isBusy,
            trialSucceeded: trialSucceeded,
            dictationRefusal: DictationReadiness.reason(
                accessibilityGranted: state.accessibilityGranted,
                microphoneGranted: state.microphoneGranted,
                modelState: state.modelState,
                isEngineReady: state.isEngineReady,
                engineWasReadyBefore: state.hasEngineBeenReady
            )
        )
    }
}

/// Step header. A short title is a label, in the label face; a sentence is
/// set as one, in the system face.
private struct OnboardingStepHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(spacing: 8) {
            PageTitle(title)
            .foregroundStyle(Bauspiel.Palette.ink)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)

            if let subtitle {
                Text(subtitle)
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Where the steps are: one ink block for this step, soft squares for the
/// others. Blocks, not dots.
private struct OnboardingProgressDots: View {
    let step: OnboardingStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Bauspiel.Size.progressGap) {
            ForEach(OnboardingStep.allCases, id: \.self) { candidate in
                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                    .fill(candidate == step ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3)
                    .frame(width: candidate == step ? 20 : 6, height: 6)
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: step)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.progressAccessibilityLabel)
        .help(step.progressText)
    }
}

/// The three practice prompts: a soft tray with the chosen one standing on
/// the page. A choice among three, so it reads as one control.
private struct OnboardingPromptTray: View {
    @Binding var selection: OnboardingTryOutPrompt
    let onChoose: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) {
            ForEach(OnboardingTryOutPrompt.allCases) { prompt in
                let chosen = prompt == selection
                Button {
                    selection = prompt
                    onChoose()
                } label: {
                    LabelText(prompt.title())
                        .foregroundStyle(chosen ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .padding(.horizontal, Bauspiel.Size.segmentPadding)
                        .frame(height: Bauspiel.Size.segment)
                        .background {
                            if chosen {
                                RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                                    .fill(Bauspiel.Palette.page)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(Bauspiel.Size.trayInset)
        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                    .strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.segmentEdge)
            }
        }
    }
}

/// The way out of a take, drawn: the escape key cap, then "cancel".
struct EscapeHint: View {
    var body: some View {
        HStack(spacing: 6) {
            KeyCap(title: "esc")
            LabelText(L10n.tr("Cancel"), role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.mac("Press Escape to cancel"))
    }
}

/// A permission row inside the unified setup card.
private struct OnboardingPermission<Secondary: View>: View {
    let status: PermissionStatus
    let symbol: String
    let action: () -> Void
    @ViewBuilder var secondary: Secondary

    init(
        status: PermissionStatus,
        symbol: String,
        action: @escaping () -> Void,
        @ViewBuilder secondary: () -> Secondary = { EmptyView() }
    ) {
        self.status = status
        self.symbol = symbol
        self.action = action
        self.secondary = secondary()
    }

    var body: some View {
        SetupRow(
            glyph: status.glyph,
            title: status.title,
            detail: status.detail,
            symbol: symbol,
            spoken: (status.accessibilityLabel, status.accessibilityValue),
            action: {
                if let title = status.actionTitle {
                    Button(action: action) { LabelText(title) }
                        .buttonStyle(SoftButtonStyle())
                        .accessibilityLabel(status.actionAccessibilityLabel ?? title)
                } else if status.glyph == .pasted {
                    StatusPill(title: L10n.tr("Allowed"), role: .success)
                        .accessibilityHidden(true)
                }
            },
            below: { secondary }
        )
    }
}

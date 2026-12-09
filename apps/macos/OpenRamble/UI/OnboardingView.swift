import AppKit
import DictationCore
import LocalASR
import SwiftUI

/// Five screens, one idea each:
/// 1. What it does: the gesture, playing by itself, in the person's language.
/// 2. What it needs: the microphone, then typing, one question at a time.
/// 3. The first real dictation.
/// 4. Everything else it does, one picture each.
/// 5. Where it lives afterwards, and what its four signs mean.
///
/// Every screen has one button that matters, and it is always in the same
/// place: the trailing end of the footer.
struct OnboardingView: View {
    static let windowSize = CGSize(width: 780, height: 680)

    @ObservedObject var state: AppState
    /// The window's height. `nil` lets a screen take the height it asks for,
    /// which is how the tests prove that every step, state and language fits
    /// the window instead of being cut off by it.
    let height: CGFloat?
    let onFinish: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: OnboardingStep
    @State private var isReplay: Bool
    @State private var movingForward = true
    @State private var trial = ""
    @State private var trialStartCount = 0
    @State private var trialSkipped = false
    @State private var topic: OnboardingTourTopic
    @State private var tourPlaysByItself = true
    @State private var showAccessibilityRepairConfirmation = false
    @FocusState private var trialFocused: Bool
    @StateObject private var keyEcho = KeyEcho()

    /// - Parameters:
    ///   - step: where to open. `nil` picks the first step that still has something to do.
    ///   - isReplay: opened intentionally from Settings or Help so the person can step freely.
    ///   - topic: the tour topic shown first.
    ///   - height: the window's height, or `nil` to measure what a screen asks for.
    init(
        state: AppState,
        step: OnboardingStep? = nil,
        isReplay: Bool = false,
        topic: OnboardingTourTopic = .cleanUp,
        height: CGFloat? = OnboardingView.windowSize.height,
        onFinish: @escaping () -> Void
    ) {
        self.state = state
        self.height = height
        self.onFinish = onFinish
        _isReplay = State(initialValue: isReplay)
        _topic = State(initialValue: topic)
        _step = State(initialValue: step ?? OnboardingStep.first(
            microphoneGranted: state.microphoneGranted,
            accessibilityGranted: state.accessibilityGranted
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, 40)
                .padding(.top, 26)
                .padding(.bottom, 12)
                .id(step)
                .transition(
                    reduceMotion
                        ? .identity
                        : .push(from: movingForward ? .trailing : .leading)
                )

            Rectangle()
                .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                .frame(height: 1)
                .accessibilityHidden(true)

            footer
                .padding(.horizontal, 32)
                .padding(.top, 14)
                .padding(.bottom, 16)
        }
        .frame(width: Self.windowSize.width, height: height)
        .background(SurfacePalette.canvas(for: colorScheme))
        .tint(Bauspiel.Palette.ink)
        .onChange(of: state.onboardingLaunchRequest, initial: true) { _, request in
            guard let request else { return }
            applyLaunchRequest(request)
        }
        .onChange(of: setupIsComplete) { wasComplete, isComplete in
            guard OnboardingGate.leavesSetupByItself(
                step: step,
                wasComplete: wasComplete,
                isComplete: isComplete,
                isReplay: isReplay,
                hasOffer: state.offersHebrewModelInSetup
            ) else { return }
            Task {
                // Long enough to see the last tick land, short enough not to wait.
                try? await Task.sleep(for: .seconds(1.1))
                guard step == .setup, setupIsComplete, !isDictationBusy else { return }
                forward()
            }
        }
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
        case .tour: tour
        case .ready: ready
        }
    }

    // MARK: - Step 1: what it does

    private var welcome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BrandMarkGlyph(size: 20)
                    .accessibilityHidden(true)
                LabelText("OpenRamble", role: Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 12)
                LanguageMenu()
            }

            Spacer(minLength: 10)

            LabelText(L10n.mac("Hold, speak, let go"), role: Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(L10n.tr("Talk instead of typing, in any app on your Mac."))
                .bauspiel(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 540)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            WelcomeDemoStage(
                hotkeyTitle: state.hotkey.title,
                hotkeyShortTitle: state.hotkey.shortTitle,
                isKeyDown: keyEcho.isDown,
                wasPressed: keyEcho.wasPressed
            )
            .padding(.top, 22)

            Spacer(minLength: 10)

            promise(symbol: "laptopcomputer", text: PrivacySentence.text)
                .frame(maxWidth: 600)
                .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            let state = state
            keyEcho.start { [weak state] in state?.hotkey ?? SettingsDefaults.hotkey }
        }
        .onDisappear { keyEcho.stop() }
    }

    /// A promise, under the thing it is about: an icon and one plain sentence.
    private func promise(symbol: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            ToolIcon(symbol: symbol, size: 14)
                .foregroundStyle(Bauspiel.Palette.grey)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                .accessibilityHidden(true)
            Text(text)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Step 2: what it needs

    private var setup: some View {
        let task = OnboardingSetupTask.current(currentConditions)
        return VStack(spacing: 0) {
            SetupTracker(conditions: currentConditions)
                .padding(.bottom, 24)

            Group {
                switch task {
                case .microphone: microphoneTask
                case .typing: typingTask
                case .voice: voiceTask
                case nil: setupDone
                }
            }
            .id(task)
            .transition(reduceMotion ? .identity : .opacity)
            .frame(maxHeight: .infinity)

            // The download keeps going under the two permission questions, and
            // says so, so nobody wonders whether it started.
            if task == .microphone || task == .typing, let line = modelCard.setupLine {
                HStack(spacing: 8) {
                    if isDownloadInMotion {
                        WritingDots(dot: 5)
                    }
                    Text(line)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(modelCard.announcement)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: task)
    }

    private var microphoneTask: some View {
        VStack(spacing: 0) {
            if state.microphoneRefused {
                OnboardingStepHeader(
                    title: L10n.tr("Turn the microphone on"),
                    subtitle: L10n.tr("macOS has the microphone turned off for OpenRamble. Turn it on in System Settings, then come back.")
                )
                Spacer(minLength: 24)
                SettingsSwitchPicture(
                    isOn: false,
                    spoken: L10n.tr("Turn on OpenRamble in the list.")
                )
                .frame(maxWidth: 380)
            } else {
                OnboardingStepHeader(
                    title: L10n.tr("First, your microphone"),
                    subtitle: L10n.tr("OpenRamble listens only while you hold your key, or while a recording you started is running.")
                )
                let question = MicrophoneQuestion.current()
                Spacer(minLength: 24)
                MicrophoneAlertPicture(question: question)
                    .frame(maxWidth: 380)
                Text(L10n.tr("macOS will ask once. Choose “%@”.", question.allow))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }

            promise(
                symbol: "laptopcomputer",
                text: L10n.tr("Your voice becomes text on this Mac. It is never sent anywhere.")
            )
            .frame(maxWidth: 520)
            .padding(.top, 18)

            // Twice the room below as above: the picture sits at the optical
            // centre, a little higher than the measured one.
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
    }

    private var typingTask: some View {
        VStack(spacing: 0) {
            OnboardingStepHeader(
                title: L10n.tr("Now, let it type"),
                subtitle: L10n.tr("This lets OpenRamble notice your key in any app and put your words where the cursor is.")
            )

            Spacer(minLength: 24)

            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    let steps = TypingPermissionFlow.current.steps()
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, text in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(String(index + 1))
                                .bauspiel(Bauspiel.Typography.smallLabel)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .frame(width: 22, height: 22)
                                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 6 }
                            Text(text)
                                .bauspiel(Bauspiel.Typography.wordsSmall)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                SettingsSwitchPicture(
                    isOn: false,
                    spoken: L10n.tr("Turn on OpenRamble in the list. Your Mac may ask for your password.")
                )
                .frame(width: 290)
            }

            promise(symbol: "keyboard", text: L10n.tr("It never logs or stores what you type."))
                .frame(maxWidth: 520)
                .padding(.top, 20)

            typingStatus
                .padding(.top, 12)

            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
    }

    /// What is happening with the typing permission right now, when anything is.
    @ViewBuilder
    private var typingStatus: some View {
        switch state.accessibilityState {
        case .waitingForSettings:
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    WritingDots(dot: 5)
                    Text(L10n.tr("Waiting for you in System Settings"))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                }
                .accessibilityElement(children: .combine)
                if AccessibilityRepairLink.isShown(
                    state: state.accessibilityState,
                    returnedWithoutGrant: state.accessibilityReturnedWithoutGrant
                ) {
                    AccessibilityRepairLinkButton(modelState: state.modelState) {
                        showAccessibilityRepairConfirmation = true
                    }
                }
            }
        case .repairing, .failed:
            VStack(spacing: 8) {
                Text(PermissionStatus.accessibility(state: state.accessibilityState, detail: "").detail)
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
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
                }
            }
        case .denied, .granted:
            EmptyView()
        }
    }

    private var voiceTask: some View {
        VStack(spacing: 0) {
            OnboardingStepHeader(
                title: L10n.tr("Almost there"),
                subtitle: isDownloadInMotion
                    ? L10n.tr("The speech model is finishing its download. This happens once.")
                    : L10n.tr("OpenRamble needs its speech model to understand you. It downloads once and then works without the internet.")
            )
            Spacer(minLength: 24)
            modelCards
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
    }

    private var setupDone: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)
            SignView(sign: .done, size: 40)
                .padding(.bottom, 18)
                .accessibilityHidden(true)
            OnboardingStepHeader(
                title: L10n.tr("Everything is set"),
                subtitle: L10n.tr("Next: your first dictation.")
            )
            if state.offersHebrewModelInSetup {
                modelCards
                    .padding(.top, 28)
            }
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
    }

    /// The speech model, and the Hebrew one where the Mac has a Hebrew keyboard.
    private var modelCards: some View {
        VStack(spacing: 0) {
            ModelStatusView(
                status: modelCardBesideTheFooter,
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
        }
        .groupedCardSurface()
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

    /// The footer's button already downloads, retries and repairs. The card
    /// keeps what only it can do: show progress and cancel.
    private var modelCardBesideTheFooter: ModelStatus {
        var card = modelCard
        card.actions.removeAll { $0 == .install || $0 == .retry || $0 == .repair }
        return card
    }

    private var isDownloadInMotion: Bool {
        switch state.modelState {
        case .downloading, .verifying: return true
        case .notInstalled, .ready, .repairRequired, .failed, .deleting: return false
        }
    }

    private var needsAccessibilityRepair: Bool {
        if case .failed = state.accessibilityState { return true }
        return false
    }

    private var setupIsComplete: Bool {
        OnboardingSetupTask.current(currentConditions) == nil
    }

    private var setupAction: OnboardingSetupAction {
        OnboardingSetupAction.current(
            currentConditions,
            microphoneAsked: state.microphoneRefused,
            typingRepairFailed: needsAccessibilityRepair,
            downloadMegabytes: state.remainingDownloadMegabytes
        )
    }

    private func perform(_ action: OnboardingSetupAction) {
        switch action {
        case .askMicrophone:
            state.requestMicrophone()
        case .openMicrophoneSettings:
            state.openMicrophoneSettings()
        case .openTypingSettings:
            if state.accessibilityState == .denied {
                state.requestAccessibility()
            } else {
                state.openAccessibilitySettings()
            }
        case .repairTyping:
            showAccessibilityRepairConfirmation = true
        case .download, .retryDownload:
            state.installModel()
        case .wait:
            break
        case .next:
            forward()
        }
    }

    // MARK: - Step 3: the first dictation

    private var tryIt: some View {
        VStack(spacing: 14) {
            OnboardingStepHeader(
                title: L10n.tr("Now say something"),
                subtitle: L10n.tr("Hold %@, talk, then let go.", state.hotkey.titleInSentence)
            )

            if let line = modelCard.setupLine {
                HStack(spacing: 8) {
                    if state.isPreparingEngine {
                        WritingDots(dot: 5)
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

            trialPad

            Text(OnboardingDemo.note())
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)

            // The key, and what it does now.
            HStack(alignment: .center, spacing: 4 * Bauspiel.grid) {
                DictationKeyMenu(
                    hotkey: $state.hotkey,
                    isPressed: isListening && !state.isHandsFreeActive
                )
                .disabled(isDictationBusy)

                keyCaption

                Spacer(minLength: 10)

                if isDictationBusy {
                    Button(L10n.tr("Cancel Dictation")) { state.cancelCurrentDictation() }
                        .buttonStyle(SoftButtonStyle())
                        .accessibilityHint(L10n.tr("Stops the current dictation so you can continue setup."))
                        .fixedSize()
                }
            }
            .frame(minHeight: KeyCap.Size.large.height + KeyCap.Size.large.travel)
            .padding(.bottom, 4)
        }
    }

    /// The note the first words land in, with the state of the take above it.
    private var trialPad: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if trialSucceeded {
                    SignView(sign: .done, size: 16)
                        .transition(.scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                    LabelText(L10n.mac("Dictation works"), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.ink)
                } else if isListening {
                    LiveDemoSkyline(active: true, color: Bauspiel.Palette.red, scale: 0.65)
                    LabelText(
                        state.isHandsFreeActive ? L10n.tr("Hands-free · press key to finish") : L10n.tr("Listening"),
                        role: Bauspiel.Typography.smallLabel
                    )
                    .foregroundStyle(Bauspiel.Palette.ink)
                } else if state.dictationState == .transcribing {
                    WritingDots(dot: 5)
                    LabelText(L10n.mac("Writing"), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.ink)
                } else {
                    LabelText(L10n.tr("Try saying"), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
                Spacer()
                if isDictationBusy {
                    EscapeHint()
                } else if !trial.isEmpty {
                    Button(L10n.tr("Clear")) {
                        trial = ""
                        trialFocused = true
                    }
                    .buttonStyle(QuietButtonStyle())
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .frame(minHeight: 44)
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: trialSucceeded)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: state.dictationState)

            TextEditor(text: $trial)
                .font(Bauspiel.Typography.words.font())
                .lineSpacing(Bauspiel.Typography.words.lineHeight - Bauspiel.Typography.words.size * 1.2)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(minHeight: 110, maxHeight: .infinity)
                .focused($trialFocused)
                .scrollContentBackground(.hidden)
                .onAppear { trialFocused = true }
                .accessibilityLabel(L10n.tr("Trial dictation field"))
                .overlay(alignment: .topLeading) {
                    if trial.isEmpty {
                        Text(OnboardingDemo.suggestion())
                            .bauspiel(Bauspiel.Typography.words)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 5)
                            .padding(.top, 1)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            BlockDivider(inset: 0)

            HStack(spacing: 18) {
                gestureLegend(key: state.hotkey.shortTitle, label: L10n.tr("Hold to talk"))
                gestureLegend(key: "\(state.hotkey.shortTitle) ×2", label: L10n.tr("Hands-free"))
                gestureLegend(key: "esc", label: L10n.tr("Cancel"))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .contentBlock(padding: 0)
    }

    /// Beside the key: what to do with it, or what it is doing.
    @ViewBuilder
    private var keyCaption: some View {
        VStack(alignment: .leading, spacing: 4) {
            if trialSucceeded {
                Text(L10n.tr("It works the same way in every app. Put the cursor where you want the words."))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isDictationBusy {
                HStack(spacing: 8) {
                    StateGlyphView(glyph: isListening ? .listening : .working, size: 16)
                    LabelText(isListening ? L10n.tr("Listening") : L10n.mac("Writing"), role: Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.ink)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(isListening ? L10n.tr("Recording") : L10n.mac("Writing"))
                Text(L10n.tr("Press Escape to cancel, or let go when you finish speaking."))
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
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
                LabelText(L10n.tr("Your dictation key"), role: Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("Click the key to choose another."))
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func gestureLegend(key: String, label: String) -> some View {
        HStack(spacing: 6) {
            KeyCap(title: key, size: .inline)
            Text(label)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Step 4: everything else

    private var tour: some View {
        VStack(spacing: 16) {
            OnboardingStepHeader(
                title: L10n.tr("And there’s more"),
                subtitle: L10n.tr("A quick look at the rest. All of it runs on this Mac.")
            )

            HStack(alignment: .top, spacing: 18) {
                tourList
                    .frame(width: 216, alignment: .topLeading)
                tourStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .id(topic)
                    .transition(reduceMotion ? .identity : .opacity)
            }
            .frame(maxHeight: .infinity)
        }
        // Until the person picks a topic, the list walks through itself once,
        // so someone who only watches still sees what there is.
        .task(id: tourPlaysByItself) {
            guard tourPlaysByItself, !reduceMotion else { return }
            let all = OnboardingTourTopic.allCases
            for _ in 1..<all.count {
                guard (try? await Task.sleep(for: .seconds(5))) != nil, tourPlaysByItself else { return }
                let next = all[((all.firstIndex(of: topic) ?? 0) + 1) % all.count]
                withAnimation(Bauspiel.Motion.quick) { topic = next }
            }
            tourPlaysByItself = false
        }
    }

    private var tourList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(OnboardingTourTopic.Group.allCases) { group in
                LabelText(group.title(), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .padding(.leading, 10)
                    .padding(.top, group == .dictation ? 0 : 12)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(group.topics) { candidate in
                    tourRow(candidate)
                }
            }
        }
    }

    private func tourRow(_ candidate: OnboardingTourTopic) -> some View {
        let isChosen = candidate == topic
        return Button {
            tourPlaysByItself = false
            withAnimation(reduceMotion ? nil : Bauspiel.Motion.quick) { topic = candidate }
        } label: {
            HStack(spacing: 8) {
                ToolIcon(symbol: candidate.symbol, size: 15)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(width: 18)
                Text(candidate.title())
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(
                isChosen ? Bauspiel.Palette.soft : Color.clear,
                in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
            )
            .overlay(alignment: .leading) {
                if isChosen {
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                        .fill(Bauspiel.Palette.ink)
                        .frame(width: Bauspiel.Line.selectionBar)
                        .padding(.vertical, 6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var tourStage: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnboardingTourScene(
                topic: topic,
                keys: tourKeys,
                callDetectionEnabled: state.detectCalls
            )
            .frame(height: 236)

            LabelText(topic.title(), role: Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(topic.detail(tourKeys))
                .bauspiel(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)

            tourExtra

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button(L10n.tr("Open the full guide")) {
                    tourPlaysByItself = false
                    openWindow(id: FeatureGuideWindowView.windowID)
                    WindowFronting.raiseOpenedWindow(id: FeatureGuideWindowView.windowID)
                }
                .buttonStyle(QuietButtonStyle())
            }
        }
    }

    /// The one live control a topic has, where it has one.
    @ViewBuilder
    private var tourExtra: some View {
        switch topic {
        case .calls:
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { state.detectCalls },
                    set: { state.detectCalls = $0; tourPlaysByItself = false }
                )) {
                    Text(L10n.tr("Tell me when a call starts"))
                        .bauspiel(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.ink)
                }
                .toggleStyle(BlockSwitchStyle(showsLabel: true))
                Text(L10n.tr("The first time you record, macOS asks to let OpenRamble hear the call."))
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .screen:
            Text(L10n.tr("The first time you record, macOS asks to let OpenRamble see the screen."))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        case .editByVoice:
            HStack(spacing: 6) {
                if state.isOnDeviceIntelligenceAvailable {
                    SignView(sign: .done, size: 14)
                    Text(L10n.tr("Available on this Mac"))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                } else {
                    Text(L10n.tr("Not available on this Mac yet: it needs Apple Intelligence turned on."))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        case .developers:
            OnboardingAIConnectButton()
        case .cleanUp, .handsFree, .words, .languages, .files, .history:
            EmptyView()
        }
    }

    private var tourKeys: OnboardingTourKeys {
        OnboardingTourKeys(
            dictation: state.hotkey.titleInSentence,
            dictationKeyCap: state.hotkey.shortTitle,
            editSelection: shortcutLabel(state.editSelectionShortcut, fallback: "⌃⌘E"),
            recording: shortcutLabel(state.recordingShortcut, fallback: "⌃⌘R"),
            screenRecording: shortcutLabel(state.screenRecordingShortcut, fallback: "⌃⇧⌘R"),
            lastTake: shortcutLabel(state.lastTakeShortcut, fallback: "⌃⌘V")
        )
    }

    // MARK: - Step 5: where it lives

    private var ready: some View {
        VStack(spacing: 0) {
            OnboardingStepHeader(
                title: L10n.tr("You’re all set"),
                subtitle: L10n.tr("Put the cursor anywhere, hold %@ and talk.", state.hotkey.titleInSentence)
            )

            Spacer(minLength: 24)

            if state.presence.showsMenuBarIcon {
                MenuBarHomePicture()
            }

            Text(OnboardingHome.sentence(for: state.presence))
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)

            LabelText(L10n.tr("Four signs, four meanings"), role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.grey)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 26)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)

            SignsLegend()
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 6)
            Spacer(minLength: 6)

            Text(L10n.tr("You can replay this tour anytime from Settings."))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)
        }
    }

    // MARK: - Footer & Navigation

    private var footer: some View {
        VStack(spacing: 8) {
            ZStack {
                OnboardingProgressBlocks(
                    currentStep: step,
                    canJumpTo: { target in
                        OnboardingGate.canJump(from: step, to: target, conditions: currentConditions)
                    },
                    onSelect: jump(to:)
                )

                HStack(spacing: 10) {
                    if step.hasPrevious {
                        Button(L10n.tr("Back")) { back() }
                            .buttonStyle(QuietButtonStyle())
                            .accessibilityHint(L10n.tr("Go back to step %@", String(describing: step.rawValue)))
                            .disabled(isDictationBusy)
                    }

                    if step == .tryIt, !isReplay, !trialSucceeded {
                        Button(L10n.tr("Skip")) {
                            trialSkipped = true
                            forward()
                        }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(isDictationBusy)
                        .accessibilityHint(
                            isDictationBusy ? L10n.tr("Finish or cancel the current dictation first") : ""
                        )
                    }

                    Spacer()

                    primaryButton
                }
            }

            // Centered below the step indicator so the footer stays optically balanced.
            Text(footnote ?? " ")
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityHidden(footnote == nil)
        }
    }

    /// The one button that matters on each screen. On setup it is the task in
    /// hand; everywhere else it moves on.
    private var primaryButton: some View {
        Button {
            switch step {
            case .setup:
                perform(setupAction)
            case .ready:
                finishOnboarding()
            case .welcome, .tryIt, .tour:
                if step.downloadsOnContinue(modelState: state.modelState) {
                    state.installModel()
                }
                forward()
            }
        } label: {
            LabelText(primaryTitle)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(primaryBlockReason != nil)
        .accessibilityHint(primaryBlockReason ?? "")
        .prominentActionButtonStyle()
    }

    private var primaryTitle: String {
        step == .setup
            ? setupAction.title
            : step.continueTitle(
                modelState: state.modelState,
                downloadMegabytes: state.remainingDownloadMegabytes
            )
    }

    /// Why the button is dead, in words; `nil` when it works.
    private var primaryBlockReason: String? {
        OnboardingGate.buttonBlockReason(
            step: step,
            conditions: currentConditions,
            setupAction: setupAction,
            isRepairingTyping: state.accessibilityState == .repairing
        )
    }

    /// The line under the buttons: why the button is dead, or what it will cost.
    private var footnote: String? {
        primaryBlockReason ?? step.continueNote(modelState: state.modelState)
    }

    private var currentConditions: OnboardingConditions {
        OnboardingConditions(
            state: state,
            trialSucceeded: trialSucceeded || trialSkipped,
            isReplay: isReplay
        )
    }

    private var isListening: Bool {
        state.dictationState == .preparing || state.dictationState == .listening
    }

    private var trialSucceeded: Bool {
        state.successfulDictationCount > trialStartCount
            && !trial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isDictationBusy: Bool { state.dictationState.isBusy }

    private func applyLaunchRequest(_ request: OnboardingLaunchRequest) {
        isReplay = request.isReplay
        movingForward = true
        trial = ""
        trialStartCount = state.successfulDictationCount
        trialSkipped = false
        topic = .cleanUp
        tourPlaysByItself = true
        step = request.step
        state.consumeOnboardingLaunchRequest()
    }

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

    private func jump(to target: OnboardingStep) {
        guard OnboardingGate.canJump(from: step, to: target, conditions: currentConditions) else { return }
        if target == .tryIt { trialStartCount = state.successfulDictationCount }
        movingForward = target.rawValue > step.rawValue
        withAnimation(stepTransition) { step = target }
    }

    private var stepTransition: Animation? {
        reduceMotion ? nil : Bauspiel.Motion.slide
    }

    private func finishOnboarding() {
        guard !isDictationBusy else { return }
        onFinish()
        dismiss()
    }

    private func shortcutLabel(_ shortcut: KeyCombination?, fallback: String) -> String {
        shortcut?.displayString ?? fallback
    }
}

extension OnboardingConditions {
    @MainActor
    init(state: AppState, trialSucceeded: Bool, isReplay: Bool = false) {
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
            ),
            isReplay: isReplay
        )
    }
}

/// Step header. A short title is a label, in the label face; a sentence is
/// set as one, in the system face.
private struct OnboardingStepHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(spacing: 6) {
            // Always the label face, like the motto on the first screen. A
            // title that takes five words in Greek or Russian is still the
            // step's name, and the steps must look like one family.
            LabelText(title, role: Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if let subtitle {
                Text(subtitle)
                    .bauspiel(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 540)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// The three things setup needs, in a row: done, now, later. It answers "how
/// much is left?" without a sentence.
private struct SetupTracker: View {
    let conditions: OnboardingConditions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = OnboardingSetupTask.current(conditions)
        HStack(spacing: 6) {
            ForEach(OnboardingSetupTask.allCases) { task in
                let isDone = task.isDone(conditions)
                let isCurrent = task == current
                HStack(spacing: 6) {
                    if isDone {
                        SignView(sign: .done, size: 14)
                            .transition(.scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                    } else {
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(isCurrent ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3)
                            .frame(width: 8, height: 8)
                            .frame(width: 14, height: 14)
                    }
                    LabelText(task.title(), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(isDone || isCurrent ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .fixedSize()
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    isCurrent ? Bauspiel.Palette.soft : Color.clear,
                    in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(task.title())
                .accessibilityValue(isDone ? L10n.tr("Done") : "")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: current)
    }
}

/// Interactive step blocks: one wide ink block for the current step, clickable
/// blocks for any step the user is allowed to jump to.
private struct OnboardingProgressBlocks: View {
    let currentStep: OnboardingStep
    let canJumpTo: (OnboardingStep) -> Bool
    let onSelect: (OnboardingStep) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases) { candidate in
                let isCurrent = candidate == currentStep
                let isPast = candidate.rawValue < currentStep.rawValue
                let jumpable = canJumpTo(candidate)
                let tooltip = "\(candidate.rawValue + 1). \(candidate.title())"
                let spoken = L10n.tr("Step %@ of %@", String(describing: candidate.rawValue + 1), String(describing: OnboardingStep.allCases.count))
                    + ": " + candidate.title()

                if isCurrent {
                    // Render the active block directly so it stays pure ink instead of taking disabled button dimming.
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                        .fill(Bauspiel.Palette.ink)
                        .frame(width: 24, height: 6)
                        .padding(.vertical, 8)
                        .help(tooltip)
                        .accessibilityLabel(spoken)
                        .accessibilityAddTraits(.isSelected)
                } else {
                    Button {
                        onSelect(candidate)
                    } label: {
                        RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                            .fill(blockColor(isPast: isPast, jumpable: jumpable))
                            .frame(width: 8, height: 6)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!jumpable)
                    .help(tooltip)
                    .accessibilityLabel(spoken)
                }
            }
        }
        .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: currentStep)
    }

    private func blockColor(isPast: Bool, jumpable: Bool) -> Color {
        if isPast { return Bauspiel.Palette.grey }
        return jumpable ? Bauspiel.Palette.edge : Bauspiel.Palette.soft3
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

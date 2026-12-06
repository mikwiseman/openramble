import AppKit
import DictationCore
import LocalASR
import SwiftUI

/// Five-step interactive onboarding:
/// 1. Welcome & live key press
/// 2. Unified setup (speech model, permissions, dictation key)
/// 3. Hands-on dictation try-out
/// 4. Visual guide to meetings, screen recording, and audio/video files (+ live call detection toggle)
/// 5. Where OpenRamble lives in the menu bar, the 4 signs, and power tools
struct OnboardingView: View {
    static let windowSize = CGSize(width: 780, height: 680)

    @ObservedObject var state: AppState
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
    @State private var selectedPrompt: OnboardingTryOutPrompt = .cleanUp
    @State private var recordingTab: OnboardingRecordingTab = .meetings
    @State private var showAccessibilityRepairConfirmation = false
    @FocusState private var trialFocused: Bool
    @StateObject private var keyEcho = KeyEcho()

    /// - Parameters:
    ///   - step: where to open. `nil` picks the first step that still has something to do.
    ///   - isReplay: opened intentionally from Settings or Help so the person can step freely.
    init(
        state: AppState,
        step: OnboardingStep? = nil,
        isReplay: Bool = false,
        recordingTab: OnboardingRecordingTab = .meetings,
        onFinish: @escaping () -> Void
    ) {
        self.state = state
        self.onFinish = onFinish
        _isReplay = State(initialValue: isReplay)
        _recordingTab = State(initialValue: recordingTab)
        _step = State(initialValue: step ?? OnboardingStep.first(
            microphoneGranted: state.microphoneGranted,
            accessibilityGranted: state.accessibilityGranted
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 40)
                .padding(.top, 30)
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
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .background(SurfacePalette.canvas(for: colorScheme))
        .tint(Bauspiel.Palette.ink)
        .onChange(of: state.onboardingLaunchRequest, initial: true) { _, request in
            guard let request else { return }
            applyLaunchRequest(request)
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
        case .meetings: meetings
        case .ready: ready
        }
    }

    // MARK: - Step 1: Welcome

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)

            BrandMarkGlyph(size: 44)
                .frame(width: 52, height: 52)
                .padding(.bottom, 16)
                .accessibilityHidden(true)

            LabelText(L10n.mac("Hold, speak, let go"), role: Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(L10n.tr("Dictate into any app, record meetings without bots, and capture your screen, all offline on this Mac."))
                .bauspiel(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 540)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            WelcomeKeyStage(
                hotkeyTitle: state.hotkey.title,
                hotkeyShortTitle: state.hotkey.shortTitle,
                isKeyDown: keyEcho.isDown,
                wasPressed: keyEcho.wasPressed
            )
            .padding(.top, 26)

            Spacer(minLength: 20)

            HStack(spacing: 10) {
                welcomePillar(
                    symbol: "mic",
                    title: L10n.tr("Dictate anywhere"),
                    detail: L10n.tr("Hold or double-press in any app. Clean Verbatim removes fillers without rewriting.")
                )
                welcomePillar(
                    symbol: "person.2",
                    title: L10n.tr("Meetings and screen"),
                    detail: L10n.tr("Records both sides of a call with no bots, or your screen with a camera bubble.")
                )
                welcomePillar(
                    symbol: "laptopcomputer",
                    title: L10n.tr("100% offline"),
                    detail: L10n.tr("Everything runs on this Mac. No account, no cloud, open source.")
                )
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 14)

            HStack(alignment: .firstTextBaseline, spacing: 7) {
                ToolIcon(symbol: "laptopcomputer", size: 14)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                Text(PrivacySentence.text)
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 640, alignment: .center)
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            LabelText(title)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 14)
    }

    // MARK: - Step 2: Setup

    private var setup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                OnboardingStepHeader(
                    title: L10n.tr("Set up OpenRamble"),
                    subtitle: L10n.tr("One speech model and two permissions. Speech never leaves this Mac.")
                )
                .padding(.bottom, 22)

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

                VStack(alignment: .leading, spacing: 8) {
                    setupNote(
                        symbol: "keyboard",
                        text: L10n.tr("Accessibility is used only to notice your dictation key and insert finished text. Other keystrokes are never logged or stored. Input Monitoring is not needed.")
                    )
                    setupNote(
                        symbol: "person.2",
                        text: L10n.tr("System Audio and Screen Recording permissions are optional. macOS asks for them only the first time you record a meeting or your screen.")
                    )
                }
                .padding(.horizontal, 6)
                .padding(.top, 14)
            }
            .padding(.bottom, 8)
        }
        .scrollIndicators(.hidden)
    }

    private func setupNote(symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ToolIcon(symbol: symbol, size: 15)
                .foregroundStyle(Bauspiel.Palette.grey)
                .padding(.top, 1)
            Text(text)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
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

    // MARK: - Step 3: Interactive Try-Out

    private var tryIt: some View {
        VStack(alignment: .leading, spacing: 14) {
            OnboardingStepHeader(
                title: L10n.tr("Hold %@ and say something.", String(describing: state.hotkey.shortTitle)),
                subtitle: L10n.tr("Let go when you are done. The words land in the note below.")
            )

            HStack(spacing: 8) {
                BlockSwitcher(
                    options: OnboardingTryOutPrompt.allCases,
                    selection: $selectedPrompt,
                    title: { $0.title() }
                ) {
                    if !trialSucceeded { trial = "" }
                    trialFocused = true
                }
                .fixedSize()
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

            // Live dictation pad with real Bauspiel status strip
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
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: trialSucceeded)
                .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: state.dictationState)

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
                            Text(selectedPrompt.phrase())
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

            Text(selectedPrompt.note(hotkeyTitle: state.hotkey.title))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            // The key, and what it does now.
            HStack(alignment: .center, spacing: 4 * Bauspiel.grid) {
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
                        Text(L10n.tr("Continue to see how meeting recordings, screen capture, and your menu bar work."))
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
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
                        if !isReplay {
                            Button(L10n.tr("Skip the try-out")) {
                                trialSkipped = true
                                forward()
                            }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(isDictationBusy)
                            .accessibilityHint(
                                isDictationBusy ? L10n.tr("Finish or cancel the current dictation first") : ""
                            )
                        }
                    }
                    .fixedSize()
                }
            }
            .frame(minHeight: KeyCap.Size.large.height + KeyCap.Size.large.travel)
            .padding(.bottom, 4)
        }
    }

    // MARK: - Step 4: Meetings, Screen & Files

    private var meetings: some View {
        VStack(alignment: .leading, spacing: 14) {
            OnboardingStepHeader(
                title: L10n.tr("Record meetings and screen"),
                subtitle: L10n.tr("No bots join your calls. Audio, video, and transcripts stay on this Mac.")
            )

            HStack {
                Spacer()
                BlockSwitcher(
                    options: OnboardingRecordingTab.allCases,
                    selection: $recordingTab,
                    title: { $0.title() }
                )
                Spacer()
            }

            // Two-column architectural visual showcase
            HStack(alignment: .top, spacing: 16) {
                recordingPreview
                    .frame(width: 320, height: 268)

                recordingInstructions
                    .frame(maxWidth: .infinity, minHeight: 268, alignment: .topLeading)
            }
            .id(recordingTab)
            .transition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: recordingTab)

            // Live actionable meeting settings right inside onboarding
            VStack(spacing: 0) {
                BlockRow(
                    title: L10n.tr("Notify when a call starts"),
                    detail: L10n.tr("Shows a quiet Record pill when Zoom, Meet, Teams, or Slack opens your microphone. Never joins calls or reads your calendar."),
                    symbol: "phone.badge.waveform"
                ) {
                    Toggle("", isOn: $state.detectCalls)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Notify when a call starts"))
                }

                BlockDivider(inset: 54)

                systemAudioCompactRow
            }
            .groupedCardSurface()
        }
    }

    @ViewBuilder
    private var recordingPreview: some View {
        switch recordingTab {
        case .meetings:
            MeetingsPreviewCanvas(
                callDetectionEnabled: state.detectCalls,
                recordingShortcut: shortcutLabel(state.recordingShortcut, fallback: "⌃⌘R")
            )
        case .screen:
            ScreenRecordingPreviewCanvas(
                screenShortcut: shortcutLabel(state.screenRecordingShortcut, fallback: "⌃⇧⌘R")
            )
        case .files:
            FileImportPreviewCanvas()
        }
    }

    @ViewBuilder
    private var recordingInstructions: some View {
        let recKey = shortcutLabel(state.recordingShortcut, fallback: "⌃⌘R")
        let screenKey = shortcutLabel(state.screenRecordingShortcut, fallback: "⌃⇧⌘R")

        VStack(alignment: .leading, spacing: 14) {
            LabelText(recordingTab.headline(), role: Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)

            switch recordingTab {
            case .meetings:
                VStack(alignment: .leading, spacing: 12) {
                    numberedInstruction(
                        index: 1,
                        title: L10n.tr("Start from anywhere"),
                        detail: L10n.tr("Press %@, choose Start Recording in the menu bar, or press the red button in History.", recKey),
                        badge: recKey
                    )
                    numberedInstruction(
                        index: 2,
                        title: L10n.tr("Both sides, separated locally"),
                        detail: L10n.tr("Captures your mic (You) and Mac audio (Others), then separates speakers offline. Click any speaker in History to name them and save their Voiceprint.")
                    )
                    numberedInstruction(
                        index: 3,
                        title: L10n.tr("Headphones and summaries"),
                        detail: L10n.tr("Headphones keep both sides cleanly separated. On macOS 26, click Summarize for on-device decisions and action items, or Copy for Agent.")
                    )
                }

            case .screen:
                VStack(alignment: .leading, spacing: 12) {
                    numberedInstruction(
                        index: 1,
                        title: L10n.tr("Open screen choices anywhere"),
                        detail: L10n.tr("Press %@ from any app, or click Record Screen in the menu bar or History.", screenKey),
                        badge: screenKey
                    )
                    numberedInstruction(
                        index: 2,
                        title: L10n.tr("Choose display, audio, and camera"),
                        detail: L10n.tr("Pick which screen to capture and toggle the movable camera bubble, your microphone, and Mac audio.")
                    )
                    numberedInstruction(
                        index: 3,
                        title: L10n.tr("Local MP4 video and transcript"),
                        detail: L10n.tr("Press Stop (or %@ again) to save an H.264 MP4 video alongside a searchable transcript in History with zero uploads.", screenKey)
                    )
                }

            case .files:
                VStack(alignment: .leading, spacing: 12) {
                    numberedInstruction(
                        index: 1,
                        title: L10n.tr("Drop files into History"),
                        detail: L10n.tr("Drag any M4A, MP3, WAV, MP4, or MOV file into the History window, or click Import in its toolbar.")
                    )
                    numberedInstruction(
                        index: 2,
                        title: L10n.tr("Or open straight from Finder"),
                        detail: L10n.tr("Right-click any audio or video file in Finder and choose Open With → OpenRamble.")
                    )
                    numberedInstruction(
                        index: 3,
                        title: L10n.tr("Search everything with %@", "⌘K"),
                        detail: L10n.tr("All dictations, meetings, screen videos, and imported files live together in History. Tap any word to jump playback."),
                        badge: "⌘K"
                    )
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func numberedInstruction(
        index: Int,
        title: String,
        detail: String,
        badge: String? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index)")
                .bauspiel(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.onInk)
                .frame(width: 20, height: 20)
                .background(Bauspiel.Palette.ink, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Spacer(minLength: 4)
                    if let badge {
                        KeyCap(title: badge, size: .inline)
                    }
                }
                Text(detail)
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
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

    private var systemAudioCompactRow: some View {
        let status = PermissionStatus.systemAudio(mode: state.systemAudioPermission)
        let compactDetail = state.systemAudioPermission == .notChecked
            ? L10n.tr("Lets OpenRamble record the other people in a call. Used only while you are recording.")
            : status.detail
        return HStack(spacing: 12) {
            SetupStateBadge(glyph: status.glyph, symbol: "speaker.wave.2.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(compactDetail)
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let actionTitle = status.actionTitle {
                Button(action: state.performSystemAudioAction) {
                    LabelText(actionTitle)
                }
                .buttonStyle(SoftButtonStyle())
            } else if status.granted {
                StatusPill(title: L10n.tr("Working"))
            } else {
                StatusPill(title: L10n.tr("Asked on first recording"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
    }

    // MARK: - Step 5: Menu Bar & Power Tools

    private var ready: some View {
        let editKey = shortcutLabel(state.editSelectionShortcut, fallback: "⌃⌘E")

        return VStack(alignment: .leading, spacing: 14) {
            OnboardingStepHeader(
                title: L10n.tr("In your menu bar and Dock"),
                subtitle: L10n.tr("OpenRamble stays in your menu bar and Dock. You can change this or replay this walkthrough anytime in Settings.")
            )

            MenuBarAnchorDiagram(
                lastTakeShortcut: shortcutLabel(state.lastTakeShortcut, fallback: "⌃⌘V"),
                recordingShortcut: shortcutLabel(state.recordingShortcut, fallback: "⌃⌘R"),
                screenShortcut: shortcutLabel(state.screenRecordingShortcut, fallback: "⌃⇧⌘R")
            )

            // 2 × 2 high-signal interactive power tools
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    OnboardingCleanVerbatimCard()
                    editModeCard(shortcut: editKey)
                }
                .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 10) {
                    dictionaryAndLanguagesCard
                    OnboardingAIConnectCard()
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }

    private func editModeCard(shortcut: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ToolIcon(symbol: "wand.and.stars", size: 18)
                    .foregroundStyle(Bauspiel.Palette.ink)
                LabelText(L10n.tr("Edit Mode"))
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 4)
                KeyCap(title: shortcut, size: .inline)
            }

            Text(L10n.tr("Highlight text in any app, press %@, and say how to change it, like \"make this shorter\" or \"translate to English\".", shortcut))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if state.isOnDeviceIntelligenceAvailable {
                    SignView(sign: .done, size: 14)
                    Text(L10n.tr("Available on this Mac"))
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.ink)
                } else {
                    Text(L10n.tr("On-device with Apple Intelligence on macOS 26"))
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 14)
    }

    private var dictionaryAndLanguagesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ToolIcon(symbol: "character.book.closed", size: 18)
                    .foregroundStyle(Bauspiel.Palette.ink)
                LabelText(L10n.tr("Dictionary and languages"))
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 4)
            }

            Text(L10n.tr("Teach names and spoken snippets in Settings → Dictionary, then sync offline to iPhone via QR code or AirDrop."))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Text(L10n.tr("25 European languages auto-detected and optional Hebrew"))
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 14)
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

                    if step == .ready {
                        Button(L10n.tr("Feature Guide")) {
                            openWindow(id: FeatureGuideWindowView.windowID)
                            WindowFronting.raiseOpenedWindow(id: FeatureGuideWindowView.windowID)
                        }
                        .buttonStyle(QuietButtonStyle())
                    }

                    Spacer()

                    if step == .ready {
                        Button(L10n.tr("Open History")) {
                            openWindow(id: RecordingsWindow.windowID)
                            WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
                            finishOnboarding()
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isDictationBusy)
                    }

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
    }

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

    private var currentConditions: OnboardingConditions {
        OnboardingConditions(
            state: state,
            trialSucceeded: trialSucceeded || trialSkipped,
            isReplay: isReplay
        )
    }

    private var navigationBlockReason: String? {
        OnboardingGate.blockReason(step: step, conditions: currentConditions)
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
        selectedPrompt = .cleanUp
        recordingTab = .meetings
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
                    .frame(maxWidth: 520)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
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
                    // The leading sign already says done.
                    StatusPill(title: L10n.tr("Allowed"))
                        .accessibilityHidden(true)
                }
            },
            below: { secondary }
        )
    }
}

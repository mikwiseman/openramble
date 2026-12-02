import AppKit
import DictationCore
import LocalASR
import SwiftUI

/// First launch: from installation to a verified dictation and full feature guide.
///
/// Four focused steps on a calm architectural canvas: a physical keycap that
/// answers your hand, one unified setup checklist card, an interactive try-out
/// playground, and a complete feature guide you can revisit anytime.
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

            // Subtle architectural seam separating step content from footer navigation.
            Rectangle()
                .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                .frame(height: GlassTokens.Stroke.hairline)
                .accessibilityHidden(true)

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
                    .controlSize(.large)
                }

                // Centered below the step indicator so the footer stays optically balanced.
                Text(navigationBlockReason ?? " ")
                    .font(.detail)
                    .foregroundStyle(.secondary)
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

    /// One physical centerpiece: the machined keycap in its well. Pressing the
    /// real key depresses it and confirms the hand's landing spot.
    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)

            BrandMarkGlyph(size: 26)
                .foregroundStyle(.primary)
                .frame(width: 50, height: 50)
                .groupedCardSurface(cornerRadius: 14)
                .padding(.bottom, 18)

            Text(L10n.tr("Hold a key, speak, let go."))
                .displayHeading(36)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(L10n.tr("The words appear at your cursor, in any app."))
                .font(.system(size: 15.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)

            KeyCap(title: state.hotkey.shortTitle, size: .hero, isPressed: keyEcho.isDown)
                .padding(.top, 30)

            HStack(spacing: 7) {
                if keyEcho.wasPressed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(StatusColorRole.success.color)
                }
                Text(keyEcho.wasPressed
                    ? L10n.tr("That is your dictation key.")
                    : L10n.tr("Press %@ to find it.", String(describing: state.hotkey.title)))
                    .font(.system(size: 12.5, weight: keyEcho.wasPressed ? .medium : .regular))
                    .foregroundStyle(keyEcho.wasPressed ? .primary : .secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                keyEcho.wasPressed
                    ? StatusColorRole.success.color.opacity(colorScheme == .dark ? 0.16 : 0.10)
                    : SurfacePalette.recessed(for: colorScheme),
                in: Capsule(style: .continuous)
            )
            .padding(.top, 16)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.2), value: keyEcho.wasPressed)
            .accessibilityHidden(true)

            Spacer(minLength: 18)

            // Four concrete pillars so the person sees the full scope before setup.
            HStack(spacing: 10) {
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
                    symbol: "record.circle",
                    title: L10n.tr("Meetings and screen"),
                    detail: L10n.tr("Local speakers and summaries")
                )
                welcomePillar(
                    symbol: "lock.shield",
                    title: L10n.tr("100% offline"),
                    detail: L10n.tr("No account, open source")
                )
            }
            .padding(.bottom, 12)

            // The privacy promise, calm and transparent.
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(PrivacySentence.text)
                        .font(.detail)
                        .foregroundStyle(.primary.opacity(0.84))
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L10n.tr("No account. Free and open source."))
                        .font(.detail)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupedCardSurface(cornerRadius: 14)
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
            RowIconBadge(symbol: symbol)
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.small)
                .foregroundStyle(.secondary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .groupedCardSurface(cornerRadius: 14)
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
                                Button(L10n.tr("Show the app in Finder")) {
                                    state.revealApplicationForAccessibility()
                                }
                                Button(L10n.tr("Open System Settings")) {
                                    state.openAccessibilitySettings()
                                }
                            }
                            .controlSize(.small)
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
                        .accessibilityLabel(L10n.tr("Dictation key"))
                    }
                }
                .groupedCardSurface()

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    Text(L10n.tr("Accessibility is used only to notice your dictation key and insert finished text. Other keystrokes are never logged or stored. Input Monitoring is not needed."))
                        .font(.detail)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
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

    /// Teach by doing: three switchable practice prompts over an editorial paper
    /// surface where the person's first spoken words arrive.
    private var tryIt: some View {
        VStack(alignment: .leading, spacing: 16) {
            OnboardingStepHeader(
                title: L10n.tr("Hold %@ and say something.", String(describing: state.hotkey.shortTitle)),
                subtitle: L10n.tr("Let go when you are done. The words land in the note below.")
            )

            // Switchable scenario pills so the person can try Clean Verbatim,
            // hands-free lists, or terminal commands right away.
            HStack(spacing: 8) {
                ForEach(OnboardingTryOutPrompt.allCases) { prompt in
                    Button {
                        selectedPrompt = prompt
                        if !trialSucceeded { trial = "" }
                        trialFocused = true
                    } label: {
                        Text(prompt.title())
                            .font(.system(size: 12.5, weight: selectedPrompt == prompt ? .semibold : .medium))
                            .foregroundStyle(selectedPrompt == prompt ? .primary : .secondary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(
                                selectedPrompt == prompt
                                    ? SurfacePalette.card(for: colorScheme)
                                    : SurfacePalette.recessed(for: colorScheme),
                                in: Capsule(style: .continuous)
                            )
                            .overlay {
                                if selectedPrompt == prompt {
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            SurfacePalette.cardStroke(for: colorScheme, increasedContrast: contrast == .increased),
                                            lineWidth: 0.75
                                        )
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(isDictationBusy)
                }
                Spacer()
                if !trial.isEmpty {
                    Button(L10n.tr("Clear")) {
                        trial = ""
                        trialFocused = true
                    }
                    .buttonStyle(QuietButtonStyle())
                    .controlSize(.small)
                    .disabled(isDictationBusy)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selectedPrompt)

            if let line = modelCard.setupLine {
                HStack(spacing: 8) {
                    if state.isPreparingEngine {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                    }
                    Text(line)
                        .font(.detail.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(SurfacePalette.recessed(for: colorScheme), in: Capsule(style: .continuous))
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(modelCard.announcement)
            }

            // Editorial manuscript paper card.
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 0) {
                    TextEditor(text: $trial)
                        .font(.words(21))
                        .lineSpacing(6)
                        .frame(minHeight: 130, maxHeight: .infinity)
                        .focused($trialFocused)
                        .scrollContentBackground(.hidden)
                        .onAppear { trialFocused = true }
                        .accessibilityLabel(L10n.tr("Trial dictation field"))
                        .overlay(alignment: .topLeading) {
                            if trial.isEmpty {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(L10n.tr("Try saying"))
                                        .font(.small.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                    Text(selectedPrompt.phrase())
                                        .font(.words(21))
                                        .lineSpacing(5)
                                        .foregroundStyle(.tertiary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.leading, 5)
                                .padding(.top, 1)
                                .allowsHitTesting(false)
                                .accessibilityElement(children: .combine)
                            }
                        }
                }
                .padding(22)

                if trialSucceeded {
                    HStack(spacing: 6) {
                        StateGlyphView(glyph: .pasted, size: 11)
                        Text(L10n.tr("Done — dictation works"))
                            .font(.small.weight(.semibold))
                    }
                    .foregroundStyle(StatusColorRole.success.color)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        StatusColorRole.success.color.opacity(colorScheme == .dark ? 0.20 : 0.12),
                        in: Capsule(style: .continuous)
                    )
                    .padding(14)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .accessibilityHidden(true)
                } else if isListening {
                    HStack(spacing: 6) {
                        StateGlyphView(glyph: .listening, size: 9)
                        Text(L10n.tr("Listening"))
                            .font(.small.weight(.semibold))
                    }
                    .foregroundStyle(StatusColorRole.recording.color)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        StatusColorRole.recording.color.opacity(colorScheme == .dark ? 0.20 : 0.12),
                        in: Capsule(style: .continuous)
                    )
                    .padding(14)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .accessibilityHidden(true)
                }
            }
            .background(
                SurfacePalette.card(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        trialSucceeded
                            ? StatusColorRole.success.color.opacity(colorScheme == .dark ? 0.08 : 0.045)
                            : .clear
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        trialBorder,
                        lineWidth: trialSucceeded || isListening ? 1.25 : 0.75
                    )
            }
            .shadow(color: SurfacePalette.cardShadow(for: colorScheme), radius: 5, y: 1.5)
            .animation(reduceMotion ? nil : .spring(duration: 0.30, bounce: 0.18), value: trialSucceeded)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isListening)

            Text(selectedPrompt.note(hotkeyTitle: state.hotkey.title))
                .font(.detail)
                .foregroundStyle(.secondary)
                .lineSpacing(1.8)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            // Tactile key strip beneath the manuscript.
            HStack(alignment: .center, spacing: GlassTokens.Space.stack) {
                DictationKeyMenu(
                    hotkey: $state.hotkey,
                    isPressed: isListening && !state.isHandsFreeActive
                )
                .disabled(isDictationBusy)

                VStack(alignment: .leading, spacing: 3) {
                    if trialSucceeded {
                        HStack(spacing: 7) {
                            StateGlyphView(glyph: .pasted, size: 13)
                            Text(L10n.tr("Done — dictation works"))
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .accessibilityElement(children: .combine)
                        Text(L10n.tr("Continue to see all shortcuts, voice commands, and local meeting tools."))
                            .font(.detail)
                            .foregroundStyle(.secondary)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if isListening {
                        HStack(spacing: 7) {
                            StateGlyphView(glyph: .listening, size: 12)
                            Text(L10n.tr("Listening"))
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(L10n.tr("Recording"))
                    } else if let warning = state.hotkeyWarning {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            StateGlyphView(glyph: .attention, size: 12)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                            Text(warning)
                                .font(.detail)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(L10n.tr("Key warning. %@", String(describing: warning)))
                    } else {
                        Text(L10n.tr("Hold to talk. Double-press for hands-free."))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.85))
                        Text(L10n.tr("Click the key to choose another."))
                            .font(.detail)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 10)

                if !trialSucceeded {
                    HStack(spacing: 8) {
                        if isDictationBusy {
                            Button(L10n.tr("Cancel Dictation")) { state.cancelCurrentDictation() }
                                .buttonStyle(.bordered)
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
            .frame(minHeight: KeyCap.Size.large.height + KeyCap.Size.large.travel + KeyCap.Size.large.wellInset * 2)
            .padding(.bottom, 4)
        }
    }

    // MARK: - Step 4: Feature Guide

    private var guide: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("Everything OpenRamble can do"))
                    .displayHeading(28)
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.tr("OpenRamble lives in your menu bar at the top of the screen. You can open this guide again anytime from Settings or the Help menu."))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)

            FeatureGuideView(state: state, selectedTopic: $guideTopic)
        }
    }

    private var trialBorder: AnyShapeStyle {
        if trialSucceeded {
            return AnyShapeStyle(StatusColorRole.success.color.opacity(0.45))
        }
        if isListening {
            return AnyShapeStyle(StatusColorRole.recording.color.opacity(0.42))
        }
        return AnyShapeStyle(SurfacePalette.cardStroke(for: colorScheme, increasedContrast: contrast == .increased))
    }

    private var isListening: Bool {
        state.dictationState == .preparing || state.dictationState == .listening
    }

    // MARK: - Navigation

    private var nextButton: some View {
        Button(step.continueTitle(
            modelState: state.modelState,
            downloadMegabytes: state.remainingDownloadMegabytes
        )) {
            if step.isLast {
                finishOnboarding()
            } else {
                if step.downloadsOnContinue(modelState: state.modelState) {
                    state.installModel()
                }
                forward()
            }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(navigationBlockReason != nil)
        .accessibilityHint(navigationBlockReason ?? "")
        .prominentActionButtonStyle()
        .buttonBorderShape(.capsule)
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
        reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.0)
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

/// Step header: calibrated optical-tracked serif title and quiet subtitle.
private struct OnboardingStepHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .displayHeading(30)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Animated capsule progress dots centered in the onboarding footer.
private struct OnboardingProgressDots: View {
    let step: OnboardingStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.self) { candidate in
                Capsule(style: .continuous)
                    .fill(candidate == step ? Color.accentColor : Color.secondary.opacity(0.28))
                    .frame(width: candidate == step ? 20 : 6, height: 6)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.15), value: step)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.progressAccessibilityLabel)
        .help(step.progressText)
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
                    Button(title, action: action)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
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

import AppKit
import DictationCore
import LocalASR
import SwiftUI

/// Three screens, one idea each (`HANDOFF.md` §8):
/// 1. Welcome: what Ramble is; "Get started" starts both downloads (speaker model first).
/// 2. Your voice: teaches Voice Lock (skippable with "Not now") while the speech model downloads.
/// 3. Try it: Accessibility row, dictation key with "Change key", real trial field,
///    "Start Ramble at login", Guide link, and "Done".
struct OnboardingView: View {
    static let windowSize = CGSize(width: 720, height: 560)

    @ObservedObject var state: AppState
    /// The window's height. `nil` lets a screen take the height it asks for,
    /// which is how tests verify every step fits without clipping.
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
    @State private var showAccessibilityRepairConfirmation = false
    @FocusState private var trialFocused: Bool

    init(
        state: AppState,
        step: OnboardingStep? = nil,
        isReplay: Bool = false,
        height: CGFloat? = OnboardingView.windowSize.height,
        onFinish: @escaping () -> Void
    ) {
        self.state = state
        self.height = height
        self.onFinish = onFinish
        _isReplay = State(initialValue: isReplay)
        let saved = UserDefaults.standard.object(forKey: AppState.onboardingSavedStepKey) as? Int
        _step = State(initialValue: step ?? OnboardingStep.first(
            savedRawValue: isReplay ? nil : saved,
            microphoneGranted: state.microphoneGranted,
            accessibilityGranted: state.accessibilityGranted
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 28)
                .padding(.top, 18)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, 36)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .id(step)
                .transition(
                    reduceMotion
                        ? .identity
                        : .push(from: movingForward ? .trailing : .leading)
                )

            footer
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 18)
        }
        .frame(width: Self.windowSize.width, height: height)
        .background { NeutralSurface() }
        .tint(Bauspiel.Palette.ink)
        .onChange(of: state.onboardingLaunchRequest, initial: true) { _, request in
            guard let request else { return }
            applyLaunchRequest(request)
        }
        .onChange(of: step) { _, newStep in
            if !isReplay {
                UserDefaults.standard.set(newStep.rawValue, forKey: AppState.onboardingSavedStepKey)
            }
        }
        .confirmationDialog(
            L10n.tr("Repair Accessibility access?"),
            isPresented: $showAccessibilityRepairConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Reset Ramble’s access and relaunch"), role: .destructive) {
                state.repairAccessibility()
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("macOS will remove only Ramble’s Accessibility entries. After the relaunch you will need to grant access again."))
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            if step == .yourVoice || step == .tryIt {
                Text(step.progressText)
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .accessibilityLabel(step.progressAccessibilityLabel)
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .trailing) {
            LanguageMenu()
        }
        .frame(minHeight: 28)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcome
        case .yourVoice: yourVoice
        case .tryIt: tryIt
        }
    }

    // MARK: - Screen 1: Welcome

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)

            WelcomeWaveformPicture()
                .accessibilityHidden(true)

            LabelText(L10n.mac("Think out loud in a loud room."), role: Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 16)

            Text(L10n.mac("Runs on this Mac. No connection needed."))
                .bauspiel(Bauspiel.Typography.wordsSmall)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)

            VStack(spacing: 8) {
                Button {
                    if step.downloadsOnContinue(modelState: state.modelState) {
                        state.installModel()
                    }
                    forward()
                } label: {
                    LabelText(L10n.tr("Get started"))
                        .padding(.horizontal, 16)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isDictationBusy)
                .prominentActionButtonStyle()

                if let note = step.continueNote(
                    modelState: state.modelState,
                    downloadMegabytes: combinedDownloadMegabytes
                ) {
                    Text(note)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.top, 22)

            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Screen 2: Your voice

    private var yourVoice: some View {
        VoiceLockTeachingView(
            state: state,
            fresh: false,
            embeddedInOnboarding: true,
            onSkip: { forward() },
            onCompleted: { forward() }
        )
    }

    // MARK: - Screen 3: Try it

    private var tryIt: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                LabelText(L10n.tr("Try it."), role: Bauspiel.Typography.title)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .accessibilityAddTraits(.isHeader)

                HStack(spacing: 6) {
                    Text(L10n.tr("Hold %@ and talk. Let go, and your words are typed.", state.hotkey.shortTitle))
                        .bauspiel(Bauspiel.Typography.wordsSmall)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)

                    Menu(L10n.tr("Change key")) {
                        Picker(L10n.tr("Dictation key"), selection: $state.hotkey) {
                            ForEach(DictationHotkey.allCases, id: \.self) { key in
                                Text(key.title).tag(key)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(isDictationBusy)
                }

                Text(L10n.mac("In History, hold the red button to record. Let go to pause, click to stop."))
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }

            accessibilityRow

            trialCard

            HStack(spacing: 12) {
                Toggle(L10n.tr("Start Ramble at login"), isOn: $state.launchAtLogin)
                    .toggleStyle(.switch)
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)

                Spacer(minLength: 12)

                Button(L10n.tr("See everything Ramble can do")) {
                    openWindow(id: FeatureGuideWindowView.windowID)
                }
                .buttonStyle(QuietButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Inline Accessibility card on Screen 3: one button only, never duplicated.
    private var accessibilityRow: some View {
        HStack(spacing: 12) {
            if state.accessibilityGranted {
                SignView(sign: .done, size: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    LabelText(L10n.tr("Ramble can type for you"), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text(L10n.tr("Accessibility is on. Ramble puts text at your cursor and reads nothing else."))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    LabelText(L10n.tr("Let Ramble type for you"), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text(L10n.tr("macOS calls this Accessibility. Ramble puts text at your cursor and reads nothing else."))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                if state.accessibilityState == .waitingForSettings || needsAccessibilityRepair {
                    Button(L10n.tr("Not in the list?")) {
                        state.revealApplicationForAccessibility()
                    }
                    .buttonStyle(QuietButtonStyle())
                    .fixedSize()
                }

                if needsAccessibilityRepair {
                    Button(L10n.tr("Repair")) {
                        showAccessibilityRepairConfirmation = true
                    }
                    .buttonStyle(SoftButtonStyle())
                    .fixedSize()
                } else {
                    Button(L10n.tr("Open System Settings")) {
                        if state.accessibilityState == .denied {
                            state.requestAccessibility()
                        } else {
                            state.openAccessibilitySettings()
                        }
                    }
                    .buttonStyle(SoftButtonStyle())
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Bauspiel.Palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased),
                    lineWidth: 1
                )
        )
    }

    private var trialCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !state.modelState.isReady {
                VStack(alignment: .leading, spacing: 10) {
                    LabelText(L10n.tr("Almost ready"), role: Bauspiel.Typography.heading)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    if let line = modelCard.setupLine {
                        Text(line)
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let fraction = modelCard.progress {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                    }
                    HStack(spacing: 8) {
                        if isDownloadInMotion {
                            Button(L10n.tr("Cancel download")) {
                                state.cancelModelInstall()
                            }
                            .buttonStyle(QuietButtonStyle())
                        } else {
                            Button(L10n.tr("Try again")) {
                                state.installModel()
                            }
                            .buttonStyle(SoftButtonStyle())
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 8) {
                    if state.dictationState == .preparing {
                        BrandMarkGlyph(size: 16, pose: .preparing)
                        LabelText(L10n.tr("Turning on the microphone"), role: Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                    } else if isListening {
                        StateGlyphView(glyph: .listening, size: 16)
                        LabelText(
                            state.isHandsFreeActive ? L10n.tr("Hands-free · press key to finish") : L10n.tr("Listening"),
                            role: Bauspiel.Typography.smallLabel
                        )
                        .foregroundStyle(Bauspiel.Palette.ink)
                    } else if state.dictationState == .transcribing {
                        WritingSign()
                        LabelText(L10n.mac("Writing"), role: Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.ink)
                    } else if !trialSucceeded {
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
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .frame(minHeight: 32)

                TextEditor(text: $trial)
                    .font(Bauspiel.Typography.words.font())
                    .lineSpacing(Bauspiel.Typography.words.lineHeight - Bauspiel.Typography.words.size * 1.2)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(minHeight: 92, maxHeight: .infinity)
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
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)

                if trialSucceeded {
                    HStack(spacing: 6) {
                        SignView(sign: .done, size: 14)
                        Text(L10n.tr("That’s it. Ramble lives in the menu bar."))
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Bauspiel.Palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Footer & Navigation

    private var footer: some View {
        VStack(spacing: 8) {
            if let downloadBanner {
                HStack(spacing: 8) {
                    if isDownloadInMotion {
                        WritingSign()
                    }
                    Text(downloadBanner.text)
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(downloadBanner.isProblem ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .lineLimit(1)
                    if downloadBanner.isProblem {
                        Button(L10n.tr("Try again")) {
                            state.installModel()
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(modelCard.announcement)
            }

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

                    Spacer()

                    if step == .yourVoice {
                        Button(L10n.tr("Not now")) {
                            state.resetVoiceLockTeachingUI()
                            forward()
                        }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(isDictationBusy)
                    } else if step == .tryIt {
                        Button {
                            finishOnboarding()
                        } label: {
                            LabelText(L10n.tr("Done"))
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isDictationBusy)
                        .prominentActionButtonStyle()
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var combinedDownloadMegabytes: Int {
        let speech = state.remainingDownloadMegabytes
        let speaker = state.diarizationModelState.isReady ? 0 : state.diarizationModelMegabytes
        return max(1, speech + speaker)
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

    private var downloadBanner: (text: String, isProblem: Bool)? {
        switch state.modelState {
        case .downloading, .verifying:
            return (modelCard.setupLine ?? L10n.tr("Downloading the speech model"), false)
        case .failed, .repairRequired:
            return (modelCard.detail ?? L10n.tr("The download stopped. Try again."), true)
        case .ready:
            guard step != .welcome else { return nil }
            return (L10n.tr("Speech model ready"), false)
        case .notInstalled, .deleting:
            return nil
        }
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

    private var currentConditions: OnboardingConditions {
        OnboardingConditions(
            state: state,
            trialSucceeded: trialSucceeded,
            isReplay: isReplay
        )
    }

    private var isListening: Bool { state.dictationState == .listening }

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
        if step == .yourVoice { state.resetVoiceLockTeachingUI() }
        movingForward = false
        withAnimation(stepTransition) { step = previous }
    }

    private func jump(to target: OnboardingStep) {
        guard OnboardingGate.canJump(from: step, to: target, conditions: currentConditions) else { return }
        if step == .yourVoice && target != .yourVoice { state.resetVoiceLockTeachingUI() }
        if target == .tryIt { trialStartCount = state.successfulDictationCount }
        movingForward = target.rawValue > step.rawValue
        withAnimation(stepTransition) { step = target }
    }

    private var stepTransition: Animation? {
        reduceMotion ? nil : Bauspiel.Motion.slide
    }

    private func finishOnboarding() {
        guard !isDictationBusy else { return }
        state.resetVoiceLockTeachingUI()
        UserDefaults.standard.removeObject(forKey: AppState.onboardingSavedStepKey)
        onFinish()
        dismiss()
    }
}

/// Centered level-bar picture on Screen 1 ("around you" · "you" · "around you").
private struct WelcomeWaveformPicture: View {
    private static let heights: [(CGFloat, Bool)] = [
        (14, false), (22, false), (12, false), (26, false), (16, false),
        (10, false), (20, false), (14, false), (24, false), (16, false),
        (36, true), (56, true), (42, true), (26, true), (66, true), (50, true), (22, true), (60, true), (44, true),
        (16, false), (24, false), (14, false), (20, false), (12, false),
        (26, false), (16, false), (22, false), (12, false), (16, false),
    ]

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RadialGradient(
                    colors: [Bauspiel.Palette.live.opacity(0.12), .clear],
                    center: .center,
                    startRadius: 8,
                    endRadius: 96
                )
                .frame(width: 220, height: 84)

                HStack(spacing: 4) {
                    ForEach(Array(Self.heights.enumerated()), id: \.offset) { _, bar in
                        Capsule()
                            .fill(bar.1 ? Bauspiel.Palette.live : Bauspiel.Palette.soft3)
                            .frame(width: 3, height: bar.0)
                    }
                }
            }

            HStack {
                Text(L10n.tr("around you"))
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                Spacer()
                Text(L10n.tr("you"))
                    .bauspiel(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.live)
                Spacer()
                Text(L10n.tr("around you"))
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
            .frame(width: 280)
        }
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

/// Interactive step blocks: one wide ink pill for the current step, clickable
/// dots for the other steps.
private struct OnboardingProgressBlocks: View {
    let currentStep: OnboardingStep
    let canJumpTo: (OnboardingStep) -> Bool
    let onSelect: (OnboardingStep) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(OnboardingStep.allCases) { candidate in
                let isCurrent = candidate == currentStep
                let isPast = candidate.rawValue < currentStep.rawValue
                let jumpable = canJumpTo(candidate)
                let tooltip = "\(candidate.rawValue + 1). \(candidate.title())"
                let spoken = L10n.tr("Step %@ of %@", String(describing: candidate.rawValue + 1), String(describing: OnboardingStep.allCases.count))
                    + ": " + candidate.title()

                if isCurrent {
                    Capsule()
                        .fill(Bauspiel.Palette.ink)
                        .frame(width: 22, height: 6)
                        .frame(width: 26, height: 28)
                        .help(tooltip)
                        .accessibilityLabel(spoken)
                        .accessibilityAddTraits(.isSelected)
                } else {
                    Button {
                        onSelect(candidate)
                    } label: {
                        Capsule()
                            .fill(isPast ? Bauspiel.Palette.grey : Bauspiel.Palette.soft3)
                            .frame(width: 6, height: 6)
                            .frame(width: 22, height: 28)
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
}

/// The way out of a take, drawn: the escape key cap, then "Cancel".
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

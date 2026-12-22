import DictationCore
import SwiftUI

/// Active Voice Lock teaching view, shared between Settings ("Teach" / "Teach again")
/// and Screen 2 of First Run (`HANDOFF.md` §7.4).
struct VoiceLockTeachingView: View {
    @ObservedObject var state: AppState
    let fresh: Bool
    var embeddedInOnboarding: Bool = false
    let onSkip: () -> Void
    let onCompleted: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static let readAloudLines: [String] = [
        "Coffee machines, open offices and trains are all fine by me.",
        "I talk, Ramble types, and the room stays out of it.",
        "This is my voice on an ordinary day, at an ordinary pace.",
        "When someone else speaks, leave their words where they are.",
    ]

    private var enrolledSeconds: Double {
        if case let .listening(enrolled, _, _, _, _) = state.voiceLockTeachingState {
            return enrolled
        }
        if case .completed = state.voiceLockTeachingState {
            return VoiceLockGate.defaultRequiredEnrolledSeconds
        }
        return fresh ? 0 : (state.voiceLockProfileForActiveDevice?.enrolledSeconds ?? 0)
    }

    private var requiredSeconds: Double {
        VoiceLockGate.defaultRequiredEnrolledSeconds
    }

    private var progress: Double {
        min(1, max(0, requiredSeconds > 0 ? enrolledSeconds / requiredSeconds : 0))
    }

    private var level: Float {
        if case let .listening(_, _, level, _, _) = state.voiceLockTeachingState {
            return level
        }
        return 0
    }

    private var promptIndex: Int {
        if case let .listening(_, _, _, idx, _) = state.voiceLockTeachingState {
            return idx
        }
        return 0
    }

    private var isListening: Bool {
        // Without a microphone nothing listens: Start and the choice of a
        // microphone have to be there again.
        if case let .listening(_, _, _, _, feedback) = state.voiceLockTeachingState {
            return feedback != .microphoneMissing && feedback != .notSaved
        }
        return false
    }

    private var isCompleted: Bool {
        if case .completed = state.voiceLockTeachingState { return true }
        return false
    }

    private var isMicrophoneDenied: Bool {
        if case .microphoneDenied = state.voiceLockTeachingState { return true }
        return false
    }

    private var feedbackText: String? {
        switch state.voiceLockTeachingState {
        case .microphoneDenied:
            return L10n.tr("The microphone is off for Ramble.")
        case let .listening(_, _, _, _, feedback):
            switch feedback {
            case .tooQuiet:
                return L10n.tr("A little louder, or closer to the microphone.")
            case .tooNoisy:
                return L10n.tr("It is loud here. Try once more, or do this somewhere quieter.")
            case .anotherVoice:
                return L10n.tr("Ramble heard someone else too. Read the line on your own.")
            case .silence:
                return L10n.tr("Ramble cannot hear you. Check the microphone.")
            case .microphoneMissing:
                return L10n.tr("Ramble cannot find a microphone.")
            case .notSaved:
                return L10n.tr("Your voice couldn't be saved on this Mac.")
            case nil:
                return nil
            }
        case .idle, .completed:
            return nil
        }
    }

    var body: some View {
        Group {
            if embeddedInOnboarding {
                onboardingBody
            } else {
                standaloneBody
            }
        }
        // Only what comes with the microphone closed: anything spoken while it
        // listens would be learned as the voice.
        .onChange(of: state.voiceLockTeachingState) { _, now in
            switch now {
            case .completed:
                SystemAccessibilityAnnouncer().announce(L10n.tr("Voice Lock is on."), urgent: true)
            case .microphoneDenied, .listening(_, _, _, _, .microphoneMissing):
                if let feedbackText { SystemAccessibilityAnnouncer().announce(feedbackText, urgent: true) }
            case .idle, .listening:
                break
            }
        }
        .onDisappear {
            state.resetVoiceLockTeachingUI()
        }
        // The full ring stays until the page is gone, and a page that was left
        // in this moment does not move the next one on.
        .task(id: isCompleted) {
            guard isCompleted else { return }
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            onCompleted()
        }
    }

    private var onboardingBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            // The ring keeps its place while the lines beside it change.
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("Teach Ramble your voice."))
                            .bauspiel(Bauspiel.Typography.title)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .accessibilityAddTraits(.isHeader)

                        Text(
                            L10n.tr("Read the line aloud. It takes about 15 seconds, once, somewhere quiet.")
                                + " "
                                + L10n.tr("After that Voice Lock follows you and leaves out other voices.")
                        )
                        .bauspiel(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if !isCompleted {
                        readAloudCard(alignment: .leading)
                    }

                    microphoneRow

                    if let feedbackText {
                        feedbackRow(feedbackText)
                    } else {
                        voiceModel(alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 12) {
                    progressRing
                    levelBars
                }
                .frame(width: 170)
                .padding(.top, 28)
            }

            Spacer(minLength: 8)

            Text(L10n.tr("Your voice profile is about 1 KB. It stays on this Mac, and you can delete it in Settings."))
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var standaloneBody: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text(L10n.tr("Teach Ramble your voice."))
                    .bauspiel(Bauspiel.Typography.title)
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(
                    L10n.tr("Read the line aloud. It takes about 15 seconds, once, somewhere quiet.")
                        + " "
                        + L10n.tr("After that Voice Lock follows you and leaves out other voices.")
                )
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            }

            if state.diarizationModelState.isReady {
                progressRing
                levelBars

                if !isCompleted {
                    readAloudCard(alignment: .center)
                        .frame(maxWidth: 440)
                }

                if let feedbackText {
                    feedbackRow(feedbackText)
                }

                microphoneRow
            } else {
                voiceModel(alignment: .center)
            }

            Text(L10n.tr("Your voice profile is about 1 KB. It stays on this Mac, and you can delete it in Settings."))
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)

            HStack(spacing: 12) {
                Button(L10n.tr("Not now")) {
                    state.resetVoiceLockTeachingUI()
                    onSkip()
                }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        // The sheet is as high as its lines at this width, not at their own.
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 500)
        .background { NeutralSurface() }
    }

    /// The small model that tells voices apart, while it is not here yet:
    /// what it is doing, and the way on when it stopped.
    @ViewBuilder
    private func voiceModel(alignment: HorizontalAlignment) -> some View {
        if state.isDiarizationModelAvailable, let supplement = ModelStatus.speakerSupplement(
            for: state.diarizationModelState, megabytes: max(1, state.diarizationModelMegabytes)
        ) {
            VStack(alignment: alignment, spacing: 8) {
                Text(supplement.title)
                    .bauspiel(Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let progress = supplement.progress { BlockProgress(fraction: progress) }
                if let line = supplement.progressLabel ?? supplement.detail {
                    Text(line)
                        .bauspiel(Bauspiel.Typography.note)
                        .monospacedDigit()
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let title = supplement.actionTitle, let role = supplement.actionRole {
                    switch role {
                    case .install:
                        Button(title) { state.installDiarizationModel() }.buttonStyle(SoftButtonStyle())
                    case .cancel:
                        Button(title) { state.cancelDiarizationModelInstall() }
                            .buttonStyle(QuietButtonStyle())
                            .padding(.leading, alignment == .leading ? -Bauspiel.Size.quietPadding : 0)
                    }
                }
            }
            .multilineTextAlignment(alignment == .leading ? .leading : .center)
            .accessibilityElement(children: .contain)
        }
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(Bauspiel.Palette.soft2, lineWidth: 7)
                .frame(width: 132, height: 132)

            Circle()
                .trim(from: 0, to: isCompleted ? 1 : progress)
                .stroke(
                    isCompleted ? Bauspiel.Palette.ink : Bauspiel.Palette.live,
                    style: StrokeStyle(lineWidth: 7, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .frame(width: 132, height: 132)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress)

            if isCompleted {
                Text(L10n.tr("Voice Lock is on."))
                    .bauspiel(Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    // Two lines inside the ring rather than one across it.
                    .frame(width: 100)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isListening {
                Text(L10n.tr("%@ of 12 s", String(min(12, Int(enrolledSeconds)))))
                    .bauspiel(Bauspiel.Typography.label)
                    .monospacedDigit()
                    .foregroundStyle(Bauspiel.Palette.ink)
            } else {
                Button(L10n.tr("Start")) {
                    state.startVoiceLockTeaching(fresh: fresh)
                }
                .buttonStyle(InkButtonStyle())
                .disabled(!state.diarizationModelState.isReady)
            }
        }
    }

    private func readAloudCard(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            Text(L10n.tr("Read this aloud"))
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)

            Text(L10n.tr(Self.readAloudLines[promptIndex % Self.readAloudLines.count]))
                .bauspiel(Bauspiel.Typography.words)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
        .background(
            RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous)
                .fill(Bauspiel.Palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous)
                .strokeBorder(Bauspiel.Palette.divider, lineWidth: 1)
        )
    }

    private var microphoneRow: some View {
        HStack(spacing: 8) {
            Text(state.activeMicrophoneDisplayName)
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)

            Menu(L10n.tr("Change")) {
                Button(L10n.tr("System default")) {
                    state.inputDeviceUID = nil
                }
                ForEach(state.availableInputDevices) { device in
                    Button(device.name) {
                        state.inputDeviceUID = device.uid
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .accessibilityValue(state.activeMicrophoneDisplayName)
            .fixedSize()
            .disabled(isListening)
        }
    }

    private func feedbackRow(_ text: String) -> some View {
        let said = Text(text)
            .bauspiel(Bauspiel.Typography.note)
            .foregroundStyle(Bauspiel.Palette.ink)
        return Group {
            if isMicrophoneDenied {
                let button = Button(L10n.tr("Open System Settings")) {
                    state.openMicrophoneSettings()
                }
                .buttonStyle(SoftButtonStyle())
                .fixedSize()
                // Under the words where a language is too long for one line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { said.fixedSize(); button }
                    VStack(alignment: embeddedInOnboarding ? .leading : .center, spacing: 8) {
                        said.fixedSize(horizontal: false, vertical: true)
                        button
                    }
                }
            } else {
                said.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var levelBars: some View {
        let weights: [CGFloat] = [0.45, 0.72, 0.92, 1.0, 0.92, 0.72, 0.45]
        return HStack(spacing: 5) {
            ForEach(0..<weights.count, id: \.self) { index in
                let height = isListening ? max(6, 6 + CGFloat(level) * 20 * weights[index]) : 6
                Capsule()
                    .fill(isListening ? Bauspiel.Palette.live : Bauspiel.Palette.soft3)
                    .frame(width: 4, height: height)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

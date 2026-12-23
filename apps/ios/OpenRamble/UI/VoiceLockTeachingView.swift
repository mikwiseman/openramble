import DictationCore
import OpenRambleKit
import SwiftUI
import UIKit

/// Active Voice Lock teaching view, shared between Settings ("Teach" / "Teach again"),
/// Stage chip, and Screen 2 of First Run (`HANDOFF.md` §7.4).
///
/// The loudness changes with every sound, a dozen times a second. It is taken
/// off here, so the lesson is drawn again only when something happens in it.
struct VoiceLockTeachingView: View {
    @Environment(Dictation.self) private var dictation
    let fresh: Bool
    var embeddedInOnboarding: Bool = false
    let onSkip: () -> Void
    let onCompleted: () -> Void

    var body: some View {
        VoiceLockLesson(
            state: dictation.voiceLockTeachingState.withoutLoudness, fresh: fresh,
            embeddedInOnboarding: embeddedInOnboarding, onSkip: onSkip, onCompleted: onCompleted
        )
    }
}

private extension Dictation.VoiceLockTeachingState {
    var loudness: Float {
        if case let .listening(_, _, level, _, _) = self { return level }
        return 0
    }

    var withoutLoudness: Self {
        guard case let .listening(enrolled, required, _, prompt, feedback) = self else { return self }
        return .listening(
            enrolledSeconds: enrolled, requiredSeconds: required, level: 0, promptIndex: prompt, feedback: feedback
        )
    }
}

private struct VoiceLockLesson: View {
    @Environment(Dictation.self) private var dictation
    @Environment(ModelSetup.self) private var setup
    @Environment(DiarizationSetup.self) private var diarization
    let state: Dictation.VoiceLockTeachingState
    let fresh: Bool
    let embeddedInOnboarding: Bool
    let onSkip: () -> Void
    let onCompleted: () -> Void

    private static let readAloudLines: [LocalizedStringKey] = [
        "Coffee machines, open offices and trains are all fine by me.",
        "I talk, Ramble types, and the room stays out of it.",
        "This is my voice on an ordinary day, at an ordinary pace.",
        "When someone else speaks, leave their words where they are.",
    ]

    private var enrolledSeconds: Double {
        if case let .listening(enrolled, _, _, _, _) = state {
            return enrolled
        }
        if case .completed = state {
            return VoiceLockGate.defaultRequiredEnrolledSeconds
        }
        return fresh ? 0 : (dictation.voiceLockProfileForActiveDevice?.enrolledSeconds ?? 0)
    }

    private var requiredSeconds: Double {
        VoiceLockGate.defaultRequiredEnrolledSeconds
    }

    private var progress: Double {
        min(1, max(0, requiredSeconds > 0 ? enrolledSeconds / requiredSeconds : 0))
    }

    private var promptIndex: Int {
        if case let .listening(_, _, _, idx, _) = state {
            return idx
        }
        return 0
    }

    private var isListening: Bool {
        if case .listening = state { return true }
        return false
    }

    private var isCompleted: Bool {
        if case .completed = state { return true }
        return false
    }

    private var isMicrophoneDenied: Bool {
        if case .microphoneDenied = state { return true }
        return false
    }

    private var feedbackKey: LocalizedStringResource? {
        switch state {
        case .microphoneDenied:
            return "The microphone is off for Ramble."
        case let .listening(_, _, _, _, feedback):
            return message(for: feedback)
        case let .failed(reason):
            return message(for: reason)
        case .idle, .starting, .completed:
            return nil
        }
    }

    private func message(for feedback: Dictation.VoiceLockTeachingFeedback?) -> LocalizedStringResource? {
        switch feedback {
        case .tooQuiet:
            return "A little louder, or closer to the microphone."
        case .tooNoisy:
            return "It is loud here. Try once more, or do this somewhere quieter."
        case .anotherVoice:
            return "Ramble heard someone else too. Read the line on your own."
        case .silence:
            return "Ramble cannot hear you. Check the microphone."
        case .interrupted:
            return "Recording paused."
        case .microphoneMissing:
            return "Ramble cannot find a microphone."
        case .modelUnavailable:
            return "The model could not be installed. Try again."
        case .saveFailed:
            return "Couldn’t save your voice profile."
        case nil:
            return nil
        }
    }

    var body: some View {
        let _ = Drawn.note("lesson")
        Group {
            if embeddedInOnboarding {
                teachingContent
            } else {
                NavigationStack {
                    teachingContent
                        .background { NeutralSurface() }
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Not now") {
                                    dictation.resetVoiceLockTeachingUI()
                                    onSkip()
                                }
                            }
                        }
                }
            }
        }
        .onDisappear {
            dictation.resetVoiceLockTeachingUI()
        }
        // Only with the microphone closed: it would learn what VoiceOver says.
        .announces(isCompleted
            ? String(localized: "Voice Lock is on.")
            : isListening ? nil : feedbackKey.map { String(localized: $0) })
        .task(id: isCompleted) {
            guard isCompleted else { return }
            try? await Task.sleep(for: .milliseconds(900))
            // `state` is from before the wait.
            guard !Task.isCancelled, dictation.voiceLockTeachingState == .completed else { return }
            onCompleted()
        }
    }

    private var teachingContent: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text("Teach Ramble your voice.")
                    .typeset(Bauspiel.Typography.title)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                if isCompleted {
                    SignView(sign: .done, size: 64)
                    Text("Voice Lock is on.")
                        .typeset(Bauspiel.Typography.label)
                } else {
                    if isListening {
                        LevelBars()
                    } else if feedbackKey == nil {
                        Text("Read the line aloud. It takes about 15 seconds, once, somewhere quiet.")
                            .typeset(Bauspiel.Typography.body)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }

                    Text(Self.readAloudLines[promptIndex % Self.readAloudLines.count])
                        .typeset(Bauspiel.Typography.words)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 112)
                        .accessibilityAddTraits(.updatesFrequently)

                    // Nothing to measure before the first word.
                    if isListening || enrolledSeconds > 0 {
                        VStack(spacing: 12) {
                            ProgressView(value: progress)
                                .tint(isListening ? Bauspiel.Palette.live : Bauspiel.Palette.ink)
                                .accessibilityLabel("Voice Lock")
                            Text("\(min(12, Int(enrolledSeconds))) of 12 s")
                                .monospacedDigit()
                                .typeset(Bauspiel.Typography.label)
                        }
                    }

                    if let feedbackKey {
                        Text(feedbackKey)
                            .typeset(Bauspiel.Typography.note)
                            .accessibilityAddTraits(.isStaticText)
                    }
                    if !isListening { startControl }
                }
                // Asked for once: the answer comes from the audio system.
                let microphone = dictation.activeMicrophoneDisplayName
                if !microphone.isEmpty {
                    Text(verbatim: microphone)
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(maxWidth: 440)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var startControl: some View {
        if isMicrophoneDenied {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.ink)
        } else if case .starting = state {
            ProgressView()
        } else {
            switch diarization.phase {
            case .ready:
                Button {
                    dictation.startVoiceLockTeaching(fresh: fresh)
                } label: {
                    if feedbackKey != nil { Text("Try again") } else { Text("Start") }
                }
                .buttonStyle(.ink)
                if case .failed(.anotherVoice) = state, !fresh {
                    Button("Teach again") { dictation.startVoiceLockTeaching(fresh: true) }
                        .buttonStyle(.soft)
                }
            case .absent, .failed:
                if embeddedInOnboarding && !setup.isReady {
                    Text("Getting Voice Lock ready…")
                        .typeset(Bauspiel.Typography.note)
                } else {
                    if case let .failed(reason) = diarization.phase {
                        Text(verbatim: reason)
                            .typeset(Bauspiel.Typography.note)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Download · \(DownloadPace.size(diarization.byteCount))") { diarization.download() }
                        .buttonStyle(.ink)
                }
            case .checking, .downloading, .verifying, .removing:
                ProgressView("Getting Voice Lock ready…")
            }
        }
    }
}

/// Seven bars as high as the voice is loud.
private struct LevelBars: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var level: Float { dictation.voiceLockTeachingState.loudness }

    var body: some View {
        let _ = Drawn.note("level bars")
        let weights: [CGFloat] = [0.45, 0.72, 0.92, 1.0, 0.92, 0.72, 0.45]
        HStack(spacing: 5) {
            ForEach(0..<weights.count, id: \.self) { index in
                let height = max(6, 6 + CGFloat(level) * 20 * weights[index])
                Capsule()
                    .fill(Bauspiel.Palette.live)
                    .frame(width: 4, height: height)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }
}

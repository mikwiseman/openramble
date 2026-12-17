import DictationCore
import OpenRambleKit
import SwiftUI
import UIKit

/// Active Voice Lock teaching view, shared between Settings ("Teach" / "Teach again"),
/// Stage chip, and Screen 2 of First Run (`HANDOFF.md` §7.4).
struct VoiceLockTeachingView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fresh: Bool
    var embeddedInOnboarding: Bool = false
    let onSkip: () -> Void
    let onCompleted: () -> Void

    @State private var scheduledCompletion = false

    private static let readAloudLines: [LocalizedStringKey] = [
        "Coffee machines, open offices and trains are all fine by me.",
        "I talk, Ramble types, and the room stays out of it.",
        "This is my voice on an ordinary day, at an ordinary pace.",
        "When someone else speaks, leave their words where they are.",
    ]

    private var enrolledSeconds: Double {
        if case let .listening(enrolled, _, _, _, _) = dictation.voiceLockTeachingState {
            return enrolled
        }
        if case .completed = dictation.voiceLockTeachingState {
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

    private var level: Float {
        if case let .listening(_, _, level, _, _) = dictation.voiceLockTeachingState {
            return level
        }
        return 0
    }

    private var promptIndex: Int {
        if case let .listening(_, _, _, idx, _) = dictation.voiceLockTeachingState {
            return idx
        }
        return 0
    }

    private var isListening: Bool {
        if case .listening = dictation.voiceLockTeachingState { return true }
        return false
    }

    private var isCompleted: Bool {
        if case .completed = dictation.voiceLockTeachingState { return true }
        return false
    }

    private var isMicrophoneDenied: Bool {
        if case .microphoneDenied = dictation.voiceLockTeachingState { return true }
        return false
    }

    private var feedbackKey: LocalizedStringKey? {
        switch dictation.voiceLockTeachingState {
        case .microphoneDenied:
            return "The microphone is off for Ramble."
        case let .listening(_, _, _, _, feedback):
            switch feedback {
            case .tooQuiet:
                return "A little louder, or closer to the microphone."
            case .tooNoisy:
                return "It is loud here. Try once more, or do this somewhere quieter."
            case .anotherVoice:
                return "Ramble heard someone else too. Read the line on your own."
            case .silence:
                return "Ramble cannot hear you. Check the microphone."
            case .microphoneMissing:
                return "Ramble cannot find a microphone."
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
                teachingContent
            } else {
                NavigationStack {
                    teachingContent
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
        .onChange(of: dictation.voiceLockTeachingState) { _, newValue in
            if case .completed = newValue, !scheduledCompletion {
                scheduledCompletion = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    dictation.resetVoiceLockTeachingUI()
                    onCompleted()
                }
            }
        }
    }

    private var teachingContent: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text("Teach Ramble your voice.")
                    .typeset(Bauspiel.Typography.title)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text("Read the line aloud. It takes about 15 seconds, once, somewhere quiet.")
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 8)

            Spacer(minLength: 8)

            ZStack {
                Circle()
                    .stroke(Bauspiel.Palette.soft2, lineWidth: 7)
                    .frame(width: 144, height: 144)

                Circle()
                    .trim(from: 0, to: isCompleted ? 1 : progress)
                    .stroke(
                        isCompleted ? Bauspiel.Palette.ink : Bauspiel.Palette.live,
                        style: StrokeStyle(lineWidth: 7, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 144, height: 144)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress)

                if isCompleted {
                    Text("Voice Lock is on.")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                } else if isListening {
                    let secs = min(12, Int(enrolledSeconds))
                    Text("\(secs) of 12 s")
                        .typeset(Bauspiel.Typography.label)
                        .monospacedDigit()
                        .foregroundStyle(Bauspiel.Palette.ink)
                } else {
                    Button("Start") {
                        dictation.startVoiceLockTeaching(fresh: fresh)
                    }
                    .buttonStyle(.ink)
                    .disabled(!diarization.isReady)
                }
            }

            levelBars

            if !isCompleted {
                VStack(spacing: 6) {
                    Text("Read this aloud")
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)

                    Text(Self.readAloudLines[promptIndex % Self.readAloudLines.count])
                        .typeset(Bauspiel.Typography.words)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: 520)
                .background(Bauspiel.Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Bauspiel.Palette.divider, lineWidth: 1)
                )
            }

            if let feedbackKey {
                VStack(spacing: 10) {
                    Text(feedbackKey)
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .multilineTextAlignment(.center)

                    if isMicrophoneDenied {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.soft)
                    }
                }
            } else if !diarization.isReady {
                Text("Getting Voice Lock ready…")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }

            Text(verbatim: dictation.activeMicrophoneDisplayName)
                .typeset(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)

            Spacer(minLength: 8)

            Text("Your voice profile is about 1 KB. It stays on this \(DeviceName.current), and you can delete it in Settings.")
                .typeset(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Bauspiel.Palette.page)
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

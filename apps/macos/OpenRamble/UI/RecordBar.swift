import DictationCore
import SwiftUI

/// The recorder's glass dock: at rest, what it records and the record block;
/// while it runs, the voice sign, the clock, the two meters, pause, and the
/// stop block.
struct RecordBar: View {
    @ObservedObject var state: AppState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRecording: Bool {
        state.meetingState == .recording || state.meetingState == .paused
    }

    private var isBusy: Bool {
        state.meetingState == .starting || state.meetingState == .stopping
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 12) {
                if state.meetingState == .stopping {
                    WritingDots()
                } else {
                    StateGlyphView(glyph: state.meetingState == .recording ? .listening : .silent, size: 20)
                }

                if isRecording {
                    HStack(spacing: 8) {
                        LabelText(
                            LabelCase.text(state.meetingState == .paused ? L10n.tr("Paused") : L10n.tr("Recording")),
                            role: Bauspiel.Typography.heading
                        )
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize()
                        Text(RecordingTime.clock(state.liveDuration))
                            .bauspiel(Bauspiel.Typography.heading)
                            .monospacedDigit()
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .fixedSize()
                    }
                    .frame(minWidth: 132, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Paused") : L10n.tr("Recording"))
                    .accessibilityValue(RecordingTime.spoken(state.liveDuration))
                } else {
                    Text(line)
                        .bauspiel(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(1)
                }
            }

            Rectangle()
                .fill(contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.soft3)
                .frame(width: Bauspiel.Line.field, height: 20)
                .accessibilityHidden(true)

            if isRecording {
                LiveLevelMeters(
                    levels: state.liveLevels,
                    isPaused: state.meetingState == .paused,
                    showsOthers: state.liveRecording?.isMeeting ?? false,
                    othersDegraded: state.liveCaptureHealth.marksRecordingDegraded,
                    youDegraded: state.liveMicrophoneHealth.marksRecordingDegraded
                )

                Button {
                    if state.meetingState == .paused { state.resumeRecording() } else { state.pauseRecording() }
                } label: {
                    ToolIcon(symbol: state.meetingState == .paused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(IconBlockButtonStyle())
                .help(state.meetingState == .paused ? L10n.tr("Resume recording") : L10n.tr("Pause recording"))
                .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Resume recording") : L10n.tr("Pause recording"))
            } else {
                Button {
                    state.prepareScreenRecording()
                } label: {
                    HStack(spacing: 6) {
                        ToolIcon(symbol: "display")
                        Text(LabelCase.text(L10n.tr("Record Screen…")))
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(isBusy)
                .accessibilityHint(L10n.tr("Opens screen recording choices"))
            }

            Button(isRecording ? L10n.tr("Stop") : L10n.tr("Record")) {
                if isRecording {
                    state.stopRecording()
                } else {
                    state.startRecording()
                }
            }
            .buttonStyle(RecordButtonStyle(isOn: isRecording))
            .disabled(isBusy)
            .help(isRecording ? L10n.tr("Stop recording") : L10n.tr("Record"))
            .accessibilityLabel(isRecording ? L10n.tr("Stop recording") : L10n.tr("Record"))
            .accessibilityHint(isRecording ? L10n.tr("Ends the recording and keeps it") : line)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minHeight: Bauspiel.Size.capsuleHeight)
        .fixedSize(horizontal: !isRecording, vertical: true)
        .glassBlock(.capsule)
        .shadow(color: Color.black.opacity(0.16), radius: 12, y: 8)
        .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: isRecording)
    }

    private static let ellipsis = CharacterSet(charactersIn: "….")

    private var line: String {
        switch state.meetingState {
        case .idle:
            return state.systemAudioMode == .enabled ? L10n.tr("Records you and the other side") : L10n.tr("Records your voice")
        // A state, so no ellipsis: the sign beside it says it is moving.
        case .starting: return L10n.tr("Starting…").trimmingCharacters(in: Self.ellipsis)
        case .recording: return L10n.tr("Recording — %@", String(describing: RecordingTime.clock(state.liveDuration)))
        case .paused: return L10n.tr("Paused — %@", String(describing: RecordingTime.clock(state.liveDuration)))
        case .stopping: return L10n.tr("Saving…").trimmingCharacters(in: Self.ellipsis)
        }
    }
}

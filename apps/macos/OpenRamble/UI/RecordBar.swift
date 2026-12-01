import DictationCore
import SwiftUI

/// Sculptural floating Liquid Glass recording dock.
///
/// Compact and poised at rest; morphs fluidly into a live studio strip with
/// elapsed time, dual acoustic meters, pause, and stop while recording.
struct RecordBar: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRecording: Bool {
        state.meetingState == .recording || state.meetingState == .paused
    }

    private var isBusy: Bool {
        state.meetingState == .starting || state.meetingState == .stopping
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 10) {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 20, height: 20)
                } else {
                    ZStack {
                        if state.meetingState == .recording {
                            Circle()
                                .fill(StatusColorRole.recording.color.opacity(0.22))
                                .frame(width: 22, height: 22)
                        }
                        StateGlyphView(glyph: state.meetingState == .recording ? .listening : .silent, size: 12)
                    }
                    .frame(width: 22, height: 22)
                }

                if isRecording {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.meetingState == .paused ? L10n.tr("Paused") : L10n.tr("Recording"))
                            .font(.small.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(RecordingTime.clock(state.liveDuration))
                            .font(.system(size: 17, weight: .semibold))
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                    }
                    .frame(minWidth: 74, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Paused") : L10n.tr("Recording"))
                    .accessibilityValue(RecordingTime.spoken(state.liveDuration))
                } else {
                    Text(line)
                        .font(.detail.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Crisp hairline separator dividing status from interactive controls.
            Rectangle()
                .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                .frame(width: 0.75, height: 20)
                .padding(.horizontal, 2)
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
                    Image(systemName: state.meetingState == .paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(TactilePillButtonStyle(horizontalPadding: 0, height: 36, isCircular: true))
                .help(state.meetingState == .paused ? L10n.tr("Resume recording") : L10n.tr("Pause recording"))
                .accessibilityLabel(state.meetingState == .paused ? L10n.tr("Resume recording") : L10n.tr("Pause recording"))
            } else {
                Button {
                    state.prepareScreenRecording()
                } label: {
                    Label(L10n.tr("Record Screen…"), systemImage: "rectangle.inset.filled")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.82))
                }
                .buttonStyle(TactilePillButtonStyle(horizontalPadding: 12, height: 36))
                .disabled(isBusy)
                .accessibilityHint(L10n.tr("Opens screen recording choices"))
            }

            Button {
                if isRecording {
                    state.stopRecording()
                } else {
                    state.startRecording()
                }
            } label: {
                Label(
                    isRecording ? L10n.tr("Stop") : L10n.tr("Record"),
                    systemImage: isRecording ? "stop.fill" : "record.circle"
                )
                .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(RecordingPillButtonStyle(height: 36, horizontalPadding: 15))
            .disabled(isBusy)
            .accessibilityLabel(isRecording ? L10n.tr("Stop recording") : L10n.tr("Record"))
            .accessibilityHint(isRecording ? L10n.tr("Ends the recording and keeps it") : line)
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .frame(minHeight: 50)
        .fixedSize(horizontal: !isRecording, vertical: true)
        .glassBlock(.capsule)
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.08),
            radius: 12,
            y: 4
        )
        .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.12), value: isRecording)
    }

    private var line: String {
        switch state.meetingState {
        case .idle:
            return state.systemAudioMode == .enabled ? L10n.tr("Records you and the other side") : L10n.tr("Records your voice")
        case .starting: return L10n.tr("Starting…")
        case .recording: return L10n.tr("Recording — %@", String(describing: RecordingTime.clock(state.liveDuration)))
        case .paused: return L10n.tr("Paused — %@", String(describing: RecordingTime.clock(state.liveDuration)))
        case .stopping: return L10n.tr("Saving…")
        }
    }
}

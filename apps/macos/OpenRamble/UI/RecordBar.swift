import DictationCore
import SwiftUI

/// The toolbar starts a recording. This transport appears only while
/// capturing or saving, with a second line for meters in narrow windows.
struct RecordBar: View {
    @ObservedObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var paused: Bool { state.meetingState == .paused }
    private var pauseLabel: String { paused ? L10n.tr("Resume recording") : L10n.tr("Pause recording") }

    var body: some View {
        switch state.meetingState {
        case .idle:
            EmptyView()
        case .starting, .stopping:
            HStack(spacing: 8) {
                if state.meetingState == .stopping { WritingSign(size: 20) } else { BrandMarkGlyph(size: 20) }
                LabelText(state.meetingState == .stopping ? L10n.tr("Saving") : L10n.tr("Starting"))
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
            .glassBlock()
        case .recording, .paused:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    status
                    meters
                    controls
                }
                .padding(.horizontal, 12)
                .frame(minHeight: Bauspiel.Size.capsuleHeight)
                .glassBlock()
                .fixedSize()

                VStack(spacing: 8) {
                    HStack(spacing: 16) {
                        status
                        controls
                    }
                    meters
                }
                .padding(12)
                .glassBlock(.panel)
            }
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            StateGlyphView(glyph: paused ? .silent : .listening, size: 20)
            LabelText(paused ? L10n.tr("Paused") : L10n.tr("Recording"))
            Text(RecordingTime.clock(state.liveDuration))
                .bauspiel(Bauspiel.Typography.timer)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .fixedSize()
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(paused ? L10n.tr("Paused") : L10n.tr("Recording"))
        .accessibilityValue(RecordingTime.spoken(state.liveDuration))
    }

    private var meters: some View {
        LiveLevelMeters(
            levels: { [state] in state.liveLevels },
            isPaused: paused,
            showsOthers: state.liveRecording?.isMeeting ?? false,
            othersDegraded: state.liveCaptureHealth.marksRecordingDegraded,
            youDegraded: state.liveMicrophoneHealth.marksRecordingDegraded
        )
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                if paused { state.resumeRecording() } else { state.pauseRecording() }
            } label: {
                ToolIcon(symbol: paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(IconBlockButtonStyle())
            .help(pauseLabel)
            .accessibilityLabel(pauseLabel)

            Button(L10n.tr("Stop")) { state.stopRecording() }
                .buttonStyle(RecordButtonStyle(isOn: true))
                .help(L10n.tr("Stop recording"))
                .accessibilityLabel(L10n.tr("Stop recording"))
                .accessibilityHint(L10n.tr("Ends the recording and keeps it"))
        }
    }
}

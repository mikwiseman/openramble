import SwiftUI

/// The honesty strip: shown only while a capture source isn't arriving, with
/// crisp warm-amber styling and actionable recovery buttons.
struct CaptureHealthStrip: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let microphoneTitle = state.liveMicrophoneHealth.title
        let systemTitle = state.liveCaptureHealth.title
        if microphoneTitle != nil || systemTitle != nil {
            VStack(alignment: .leading, spacing: 10) {
                if let title = microphoneTitle {
                    card(
                        title: title,
                        detail: state.liveMicrophoneHealth.detail,
                        systemUnheardActions: false
                    )
                }
                if let title = systemTitle {
                    card(
                        title: title,
                        detail: state.liveCaptureHealth.detail,
                        systemUnheardActions: {
                            if case .unheard = state.liveCaptureHealth { return true }
                            return false
                        }()
                    )
                }
            }
            .frame(maxWidth: 560)
        }
    }

    @ViewBuilder
    private func card(title: String, detail: String?, systemUnheardActions: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                SetupStateBadge(glyph: .attention)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    if let detail {
                        Text(detail)
                            .font(.detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if systemUnheardActions {
                HStack(spacing: 8) {
                    Button(L10n.tr("Open System Settings")) { state.openSystemAudioSettings() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    Button(L10n.tr("Relaunch OpenRamble")) { state.relaunchForSystemAudio() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .disabled(state.isRecordingInProgress)
                        .help(state.isRecordingInProgress
                            ? L10n.tr("Finish the current recording first — relaunching now would end it.")
                            : L10n.tr("Relaunch so macOS applies the permission to the new process"))
                }
                .controlSize(.small)
                .padding(.leading, 38)
                if state.isRecordingInProgress {
                    Text(L10n.tr("Finish the current recording first — relaunching now would end it."))
                        .font(.detail)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 38)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(.attention, padding: 14)
        .background(
            SurfacePalette.paper(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .accessibilityElement(children: .contain)
    }
}

/// The one-time explanation before the first recording that captures the
/// other side of a call.
struct SystemAudioIntroSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    RowIconBadge(symbol: "waveform.badge.mic", tint: .accentColor, prominent: true)
                    Text(L10n.tr("Ready to record"))
                        .displayHeading(24)
                }

                Text(L10n.tr("OpenRamble records your voice and, when available, what this Mac plays — the other people in a call or anything playing on the Mac. macOS will ask for permission the first time."))
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("Everything stays on this Mac. Nothing is uploaded, and no other app is told you are recording. In many places recording a conversation without everyone's consent is illegal; asking is your responsibility."))
                        .font(.detail)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)

                    BlockDivider(inset: 0)

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "headphones")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.top, 1)
                            .accessibilityHidden(true)
                        Text(L10n.tr("Headphones keep the Mac’s audio out of your microphone and help keep the two sides apart."))
                            .font(.detail)
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .groupedCardSurface(cornerRadius: 14)
            }
            .padding(26)

            Rectangle()
                .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                .frame(height: GlassTokens.Stroke.hairline)
                .accessibilityHidden(true)

            HStack {
                Button(L10n.tr("Cancel")) { state.dismissSystemAudioIntro() }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("Continue")) { state.confirmSystemAudioIntro(includeSystemAudio: true) }
                    .prominentActionButtonStyle()
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
        }
        .frame(width: 468)
        .background(SurfacePalette.canvas(for: colorScheme))
    }
}

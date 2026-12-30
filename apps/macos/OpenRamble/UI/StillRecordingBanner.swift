import AppKit
import SwiftUI

/// The glass a long recording uses to ask whether anyone is still
/// there, and, after it stopped itself, to offer one tap to go on.
///
/// Built like the call offer: non-activating, so the person's call or
/// document keeps the keyboard, and hidden from screen sharing.
@MainActor
final class StillRecordingBanner {
    enum Content {
        /// "Still recording?" with Keep going and Stop.
        case question(callEnded: Bool, onKeepGoing: () -> Void, onStop: () -> Void)
        /// The recording stopped itself; Continue starts recording again.
        case stopped(onContinue: () -> Void, onDismiss: () -> Void)
    }

    private var panel: NSPanel?

    var isShown: Bool { panel?.isVisible ?? false }

    func show(_ content: Content) {
        let panel = panel ?? makePanel()
        self.panel = panel
        FloatingPanel.fill(panel, with: StillRecordingBannerView(content: content))
        FloatingPanel.moveToCorner(panel)
        panel.orderFrontRegardless()
        // The question is not said aloud: the microphone is open, would hear it
        // as a voice, and the question would take itself back.
        if case .stopped = content {
            SystemAccessibilityAnnouncer().announce(L10n.tr("Recording stopped after a quiet stretch"), urgent: true)
        }
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = FloatingPanel.make(hasButtons: true)
        panel.sharingType = .none
        return panel
    }
}

struct StillRecordingBannerView: View {
    let content: StillRecordingBanner.Content

    static let width: CGFloat = 400

    var body: some View {
        HStack(spacing: 4) {
            switch content {
            case let .question(callEnded, onKeepGoing, onStop):
                ToolIcon(symbol: callEnded ? "phone.badge.waveform" : "waveform", size: 18)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .padding(.trailing, 8)
                sentence(L10n.tr("Still recording?"))
                Spacer(minLength: 8)
                Button(L10n.tr("Keep going"), action: onKeepGoing)
                    .buttonStyle(.pill(.quiet, height: 32))
                Button(L10n.tr("Stop"), action: onStop)
                    .buttonStyle(.pill(.ink, height: 32))
            case let .stopped(onContinue, onDismiss):
                sentence(L10n.tr("Recording stopped after a quiet stretch"))
                Spacer(minLength: 8)
                Button(L10n.tr("Continue"), action: onContinue)
                    .buttonStyle(.pill(.ink, height: 32))
                    .help(L10n.tr("Start recording again"))
                Button(action: onDismiss) {
                    ToolIcon(symbol: "xmark")
                }
                .buttonStyle(.pill(.quiet, height: 32, round: true))
                .help(L10n.tr("Dismiss"))
                .accessibilityLabel(L10n.tr("Dismiss"))
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(width: Self.width)
        .frame(minHeight: Bauspiel.Size.capsuleHeight)
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
    }

    private func sentence(_ text: String) -> some View {
        Text(text)
            .bauspiel(Bauspiel.Typography.body)
            .foregroundStyle(Bauspiel.Palette.ink)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

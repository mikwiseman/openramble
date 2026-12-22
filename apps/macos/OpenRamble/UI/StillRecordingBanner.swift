import AppKit
import SwiftUI

/// The glass capsule a long recording uses to ask whether anyone is still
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
        let view = StillRecordingBannerView(content: content).followingInterfaceLanguage()
        let panel = panel ?? makePanel()
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        // A sentence that wraps in a longer language makes the capsule taller.
        panel.setContentSize(host.fittingSize)
        self.panel = panel
        position(panel)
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
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: StillRecordingBannerView.width, height: Bauspiel.Size.capsuleHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(
            NSPoint(
                x: frame.maxX - panel.frame.width - 18,
                y: frame.maxY - panel.frame.height - 16
            )
        )
    }
}

struct StillRecordingBannerView: View {
    let content: StillRecordingBanner.Content

    static let width: CGFloat = 420

    var body: some View {
        HStack(spacing: 10) {
            switch content {
            case let .question(callEnded, onKeepGoing, onStop):
                ToolIcon(symbol: callEnded ? "phone.down" : "waveform")
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(L10n.tr("Still recording?"))
                    .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(L10n.tr("Keep going"), action: onKeepGoing)
                    .buttonStyle(SoftButtonStyle())
                    .fixedSize()
                    .accessibilityLabel(L10n.tr("Keep going"))
                Button(L10n.tr("Stop"), action: onStop)
                    .buttonStyle(InkButtonStyle())
                    .fixedSize()
                    .accessibilityLabel(L10n.tr("Stop"))
            case let .stopped(onContinue, onDismiss):
                ToolIcon(symbol: "stop.circle")
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(L10n.tr("Recording stopped after a quiet stretch"))
                    .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(L10n.tr("Continue"), action: onContinue)
                    .buttonStyle(RecordButtonStyle())
                    .help(L10n.tr("Start recording again"))
                    .accessibilityLabel(L10n.tr("Continue"))
                Button(action: onDismiss) {
                    ToolIcon(symbol: "xmark")
                }
                .buttonStyle(IconBlockButtonStyle())
                .help(L10n.tr("Dismiss"))
                .accessibilityLabel(L10n.tr("Dismiss"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(width: Self.width)
        .frame(minHeight: Bauspiel.Size.capsuleHeight)
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
    }
}

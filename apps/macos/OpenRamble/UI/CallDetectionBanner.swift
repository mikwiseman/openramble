import AppKit
import SwiftUI

/// The glass capsule offered when an active call is detected.
///
/// Non-activating (never steals keyboard focus from the call), hidden from
/// screen sharing (`sharingType = .none`), and dismissed with one click or
/// automatically after 20 seconds.
@MainActor
final class CallDetectionBanner {
    private var panel: NSPanel?

    func show(appName: String?, onRecord: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        let view = CallDetectionBannerView(appName: appName, onRecord: onRecord, onDismiss: onDismiss)
        let panel = panel ?? makePanel()
        let host = NSHostingView(rootView: view.followingInterfaceLanguage())
        panel.contentView = host
        // An app's long name takes a second line rather than losing its end.
        panel.setContentSize(host.fittingSize)
        self.panel = panel
        position(panel)
        panel.orderFrontRegardless()
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: CallDetectionBannerView.width, height: Bauspiel.Size.capsuleHeight),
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

struct CallDetectionBannerView: View {
    let appName: String?
    let onRecord: () -> Void
    let onDismiss: () -> Void

    static let width: CGFloat = 336

    private var title: String {
        if let appName, !appName.isEmpty {
            return L10n.tr("%@ call detected", appName)
        }
        return L10n.tr("Call in progress")
    }

    var body: some View {
        HStack(spacing: 12) {
            ToolIcon(symbol: "person.2")
                .foregroundStyle(Bauspiel.Palette.ink)

            Text(title)
                .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button(L10n.tr("Record"), action: onRecord)
                .buttonStyle(RecordButtonStyle())
                .help(L10n.tr("Record this call locally on your Mac"))
                .accessibilityLabel(L10n.tr("Record"))

            Button(action: onDismiss) {
                ToolIcon(symbol: "xmark")
            }
            .buttonStyle(IconBlockButtonStyle())
            .help(L10n.tr("Dismiss"))
            .accessibilityLabel(L10n.tr("Dismiss"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(width: Self.width)
        .frame(minHeight: Bauspiel.Size.capsuleHeight)
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
        .onAppear { SystemAccessibilityAnnouncer().announce(title, urgent: false) }
    }
}

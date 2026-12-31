import AppKit
import SwiftUI

/// The glass offered when an active call is detected.
///
/// Non-activating (never steals keyboard focus from the call), hidden from
/// screen sharing (`sharingType = .none`), and dismissed with one click or
/// automatically after 20 seconds.
@MainActor
final class CallDetectionBanner {
    private var panel: NSPanel?

    func show(appName: String?, onRecord: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        let panel = panel ?? makePanel()
        self.panel = panel
        FloatingPanel.fill(panel, with: CallDetectionBannerView(appName: appName, onRecord: onRecord, onDismiss: onDismiss))
        FloatingPanel.moveToCorner(panel)
        panel.orderFrontRegardless()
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

struct CallDetectionBannerView: View {
    let appName: String?
    let onRecord: () -> Void
    let onDismiss: () -> Void

    static let width: CGFloat = 360

    private var title: String {
        if let appName, !appName.isEmpty {
            return L10n.tr("%@ call detected", appName)
        }
        return L10n.tr("Call in progress")
    }

    var body: some View {
        HStack(spacing: 4) {
            ToolIcon(symbol: "person.2", size: 18)
                .foregroundStyle(Bauspiel.Palette.ink)
                .padding(.trailing, 8)

            Text(title)
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            Button(L10n.tr("Record"), action: onRecord)
                .buttonStyle(.pill(.ink, height: 32))
                .help(L10n.tr("Record this call, only on this Mac"))

            Button(action: onDismiss) {
                ToolIcon(symbol: "xmark")
            }
            .buttonStyle(.pill(.quiet, height: 32, round: true))
            .help(L10n.tr("Dismiss"))
            .accessibilityLabel(L10n.tr("Dismiss"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(width: Self.width)
        .frame(minHeight: Bauspiel.Size.capsuleHeight)
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
        .onAppear { SystemAccessibilityAnnouncer().announce(title, urgent: false) }
    }
}

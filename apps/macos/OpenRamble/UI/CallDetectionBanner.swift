import AppKit
import SwiftUI

/// Quiet floating Liquid Glass capsule offered when an active call is detected.
///
/// Non-activating (never steals keyboard focus from the call), hidden from
/// screen sharing (`sharingType = .none`), and dismissed with one click or
/// automatically after 20 seconds.
@MainActor
final class CallDetectionBanner {
    private var panel: NSPanel?

    func show(appName: String?, onRecord: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        let view = CallDetectionBannerView(appName: appName, onRecord: onRecord, onDismiss: onDismiss)
        if let panel {
            panel.contentView = NSHostingView(rootView: view)
            position(panel)
            panel.orderFrontRegardless()
            return
        }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: CallDetectionBannerView.width, height: GlassTokens.Block.unit),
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
        panel.contentView = NSHostingView(rootView: view)
        self.panel = panel
        position(panel)
        panel.orderFrontRegardless()
    }

    func close() {
        panel?.orderOut(nil)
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
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(StatusColorRole.recording.color.opacity(0.22))
                    .frame(width: 20, height: 20)
                Circle()
                    .fill(StatusColorRole.recording.color)
                    .frame(width: 8, height: 8)
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button(action: onRecord) {
                Text(L10n.tr("Record"))
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(RecordingPillButtonStyle(height: 28, horizontalPadding: 12))
            .help(L10n.tr("Record this call locally on your Mac"))

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(TactilePillButtonStyle(horizontalPadding: 0, height: 28, isCircular: true))
            .help(L10n.tr("Dismiss"))
            .accessibilityLabel(L10n.tr("Dismiss"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(width: Self.width, height: GlassTokens.Block.unit)
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
    }
}

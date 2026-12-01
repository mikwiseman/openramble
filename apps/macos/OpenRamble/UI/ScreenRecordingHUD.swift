import AppKit
import SwiftUI

/// A non-activating transport that stays reachable while another app is in
/// front. Separate from the camera bubble so controls and face stay distinct.
@MainActor
final class ScreenRecordingHUD {
    private var panel: NSPanel?
    private weak var state: AppState?

    func show(state: AppState, displayID: UInt32?) {
        self.state = state
        if panel == nil { panel = makePanel() }
        position(displayID: displayID)
        panel?.orderFrontRegardless()
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: ScreenRecordingHUDView.width, height: GlassTokens.Block.unit),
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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: ScreenRecordingHUDView(state: state!))
        return panel
    }

    private func position(displayID: UInt32?) {
        guard let panel else { return }
        let screen = NSScreen.screens.first { screen in
            guard let displayID else { return screen == NSScreen.main }
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return number?.uint32Value == displayID
        } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrameOrigin(
            NSPoint(
                x: frame.midX - panel.frame.width / 2,
                y: frame.minY + 28
            )
        )
    }
}

/// Concentric Liquid Glass capsule: 44pt height with 7pt trailing inset around
/// the 30pt red Stop circle (`22 - 15 = 7pt`) for exact Apple concentricity.
struct ScreenRecordingHUDView: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 356

    private var isPaused: Bool { state.meetingState == .paused }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if !isPaused {
                    Circle()
                        .fill(StatusColorRole.recording.color.opacity(0.22))
                        .frame(width: 20, height: 20)
                }
                StateGlyphView(glyph: isPaused ? .silent : .listening, size: 11)
            }
            .frame(width: 20, height: 20)

            Text(isPaused ? L10n.tr("Paused") : L10n.tr("Recording screen"))
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(1)
                .fixedSize()

            Text(RecordingTime.clock(state.liveDuration))
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(reduceMotion ? .identity : .numericText())

            Spacer(minLength: 4)

            Rectangle()
                .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                .frame(width: 0.75, height: 18)
                .accessibilityHidden(true)

            HStack(spacing: 4) {
                if state.screenRecordingOptions.cameraEnabled {
                    control("video.fill", L10n.tr("Hide camera bubble")) {
                        state.setRecordingCameraEnabled(false)
                    }
                    .disabled(state.isCameraChanging)
                } else {
                    control("video.slash", L10n.tr("Show camera bubble")) {
                        state.setRecordingCameraEnabled(true)
                    }
                    .disabled(state.isCameraChanging)
                }
                control(
                    isPaused ? "play.fill" : "pause.fill",
                    isPaused ? L10n.tr("Resume recording") : L10n.tr("Pause recording")
                ) {
                    if isPaused { state.resumeRecording() } else { state.pauseRecording() }
                }

                Button {
                    state.stopRecording()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .buttonStyle(RecordingPillButtonStyle(height: 30, horizontalPadding: 0, isCircular: true))
                .help(L10n.tr("Stop recording"))
                .accessibilityLabel(L10n.tr("Stop recording"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(width: Self.width, height: GlassTokens.Block.unit)
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.75))
        }
        .buttonStyle(TactilePillButtonStyle(horizontalPadding: 0, height: 30, isCircular: true))
        .help(label)
        .accessibilityLabel(label)
    }
}

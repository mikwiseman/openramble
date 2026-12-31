import AppKit
import SwiftUI

/// A non-activating transport that stays reachable while another app is in
/// front. Separate from the camera bubble so controls and face stay distinct.
@MainActor
final class ScreenRecordingHUD {
    private var panel: NSPanel?

    func show(state: AppState, displayID: UInt32?) {
        if panel == nil {
            let made = FloatingPanel.make(hasButtons: true)
            FloatingPanel.fill(made, with: ScreenRecordingHUDView(state: state))
            panel = made
        }
        position(displayID: displayID)
        panel?.orderFrontRegardless()
    }

    func close() {
        panel?.orderOut(nil)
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
                y: frame.minY + 28 - FloatingPanel.margin
            )
        )
    }
}

/// A screen recording in one line: the red dot, how long it is, and what can be done to it.
struct ScreenRecordingHUDView: View {
    var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPaused: Bool { state.meetingState == .paused }

    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                if isPaused { PauseBars(height: 12) } else { LiveDot(isOn: true, size: 10) }
            }
            .frame(width: 12)

            // The window is measured once, when it opens, so a clock with hours has its place from
            // the start.
            ZStack(alignment: .leading) {
                clock(36_000).hidden()
                clock(state.liveDuration)
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isPaused ? L10n.tr("Paused") : L10n.tr("Recording screen"))
            .accessibilityValue(RecordingTime.spoken(state.liveDuration))

            camera
            control(
                isPaused ? "play.fill" : "pause.fill",
                isPaused ? L10n.tr("Resume recording") : L10n.tr("Pause recording")
            ) {
                if isPaused { state.resumeRecording() } else { state.pauseRecording() }
            }
            Button(L10n.tr("Stop")) { state.stopRecording() }
                .buttonStyle(.pill(.ink, height: 32))
                .help(L10n.tr("Stop recording"))
                .accessibilityLabel(L10n.tr("Stop recording"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: Bauspiel.Size.capsuleHeight)
        .fixedSize()
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
    }

    /// The only place that takes the camera away while the recording runs, and brings it back.
    private var camera: some View {
        let isOn = state.screenRecordingOptions.cameraEnabled
        return control(
            isOn ? "video.fill" : "video.slash",
            isOn ? L10n.tr("Hide camera bubble") : L10n.tr("Show camera bubble")
        ) {
            state.setRecordingCameraEnabled(!isOn)
        }
        .disabled(state.isCameraChanging)
    }

    private func clock(_ seconds: TimeInterval) -> some View {
        Text(RecordingTime.clock(seconds))
            .bauspiel(Bauspiel.Typography.timer)
            .foregroundStyle(Bauspiel.Palette.ink)
            .fixedSize()
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ToolIcon(symbol: symbol)
        }
        .buttonStyle(.pill(.quiet, height: 32, round: true))
        .help(label)
        .accessibilityLabel(label)
    }
}

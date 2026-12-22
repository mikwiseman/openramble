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
            contentRect: NSRect(x: 0, y: 0, width: ScreenRecordingHUDView.width, height: Bauspiel.Size.capsuleHeight),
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
        let host = NSHostingView(rootView: ScreenRecordingHUDView(state: state!).followingInterfaceLanguage())
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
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

/// The glass capsule of a screen recording: the voice sign, what it is doing,
/// the clock, and its transport. Stop is the stop block, on its rim.
struct ScreenRecordingHUDView: View {
    @ObservedObject var state: AppState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 356

    private var isPaused: Bool { state.meetingState == .paused }

    var body: some View {
        HStack(spacing: 12) {
            StateGlyphView(glyph: isPaused ? .silent : .listening, size: 20)

            // The capsule is measured once, when it opens: the longer of both
            // words and a clock with hours have their place from the start.
            ZStack(alignment: .leading) {
                word(L10n.tr("Paused")).opacity(isPaused ? 1 : 0).accessibilityHidden(!isPaused)
                word(L10n.tr("Recording screen")).opacity(isPaused ? 0 : 1).accessibilityHidden(isPaused)
            }

            ZStack(alignment: .leading) {
                clock(36_000).hidden()
                clock(state.liveDuration)
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }

            Spacer(minLength: 4)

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

                Button(L10n.tr("Stop recording")) {
                    state.stopRecording()
                }
                .buttonStyle(RecordButtonStyle(isOn: true))
                .help(L10n.tr("Stop recording"))
                .accessibilityLabel(L10n.tr("Stop recording"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minWidth: Self.width)
        .frame(height: Bauspiel.Size.capsuleHeight)
        .fixedSize()
        .glassBlock(.capsule)
        .accessibilityElement(children: .contain)
    }

    private func word(_ text: String) -> some View {
        LabelText(LabelCase.text(text), role: Bauspiel.Typography.heading)
            .foregroundStyle(Bauspiel.Palette.ink)
            .fixedSize()
    }

    private func clock(_ seconds: TimeInterval) -> some View {
        Text(RecordingTime.clock(seconds))
            .bauspiel(Bauspiel.Typography.heading)
            .monospacedDigit()
            .foregroundStyle(Bauspiel.Palette.ink)
            .fixedSize()
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ToolIcon(symbol: symbol)
        }
        .buttonStyle(IconBlockButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

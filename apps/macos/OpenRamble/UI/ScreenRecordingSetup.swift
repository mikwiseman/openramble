import AppKit
import SwiftUI

/// The concise, tactile preflight sheet for screen recording.
struct ScreenRecordingSetup: View {
    static let windowID = "screen-recording-setup"
    @ObservedObject var state: AppState
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if let issue = permissionIssue {
                        permissionRow(issue)
                    }
                    if !state.screenDisplays.isEmpty || state.isLoadingScreenDisplays {
                        displaySelection
                    }
                    captureControls
                }
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .padding(.bottom, 22)
            }

            Rectangle()
                .fill(SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                .frame(height: Bauspiel.Line.field)
                .accessibilityHidden(true)

            footer
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
        }
        .frame(width: 500, height: height)
        .background(SurfacePalette.canvas(for: colorScheme))
        .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: state.screenRecordingOptions.cameraEnabled)
        .task {
            state.refreshScreenRecordingPermissions()
            await state.refreshScreenDisplays()
        }
        .onChange(of: state.isScreenRecordingSetupPresented) { _, presented in
            if !presented { dismissWindow(id: Self.windowID) }
        }
        .onDisappear {
            if state.isScreenRecordingSetupPresented {
                state.dismissScreenRecordingSetup()
            }
        }
    }

    /// Every row in view, whatever is asked first; the picture of the camera
    /// only where there is one.
    private var height: CGFloat {
        480 + (permissionIssue == nil ? 0 : 128) + (showsCamera ? 160 : 0)
            - (state.screenDisplays.isEmpty && !state.isLoadingScreenDisplays ? 84 : 0)
    }

    private var showsCamera: Bool {
        guard state.screenRecordingOptions.cameraEnabled else { return false }
        return state.screenCameraPermission == .granted || state.screenCameraPermission == .notDetermined
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabelText(L10n.tr("Screen recording"), role: Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.tr("Choose what to include."))
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.grey)
        }
    }

    private var displaySelection: some View {
        HStack(spacing: 14) {
            RowIconBadge(symbol: "display")

            VStack(alignment: .leading, spacing: 2) {
                LabelText(L10n.tr("Display"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.grey)
                Text(selectedDisplayName)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if state.screenDisplays.count > 1 {
                Menu {
                    ForEach(state.screenDisplays) { display in
                        Button {
                            state.screenRecordingOptions.displayID = display.id
                        } label: {
                            if display.id == state.screenRecordingOptions.displayID {
                                MenuLabel(display.name, symbol: "checkmark")
                            } else {
                                Text(display.name)
                            }
                        }
                    }
                } label: {
                    MenuLabel(L10n.tr("Change"), symbol: "chevron.up.chevron.down")
                        .font(.detail.weight(.medium))
                }
                .menuStyle(.borderedButton)
                .controlSize(.regular)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .groupedCardSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("Display: %@", String(describing: selectedDisplayName)))
    }

    private var captureControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabelText(L10n.tr("Include"), role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.grey)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                CaptureOptionRow(
                    title: L10n.tr("Camera"),
                    subtitle: cameraSubtitle,
                    symbol: "video.fill",
                    isOn: cameraBinding,
                    isDisabled: false
                ) {
                    state.refreshScreenRecordingPermissions()
                }
                BlockDivider(inset: 54)
                CaptureOptionRow(
                    title: L10n.tr("Microphone"),
                    subtitle: microphoneSubtitle,
                    symbol: "mic.fill",
                    isOn: $state.screenRecordingOptions.microphoneEnabled,
                    isDisabled: false
                ) {
                    state.refreshScreenRecordingPermissions()
                }
                BlockDivider(inset: 54)
                CaptureOptionRow(
                    title: L10n.tr("Mac audio"),
                    subtitle: state.systemAudioMode == .unsupported ? L10n.tr("Unavailable on this Mac") : L10n.tr("System sound"),
                    symbol: "speaker.wave.2.fill",
                    isOn: $state.screenRecordingOptions.systemAudioEnabled,
                    isDisabled: state.systemAudioMode == .unsupported
                )
            }
            .groupedCardSurface()

            if showsCamera {
                ScreenCameraPreview(
                    cameraAvailable: state.screenCameraPermission == .granted,
                    bubbleScale: state.screenRecordingOptions.bubbleScale,
                    bubblePosition: state.screenRecordingOptions.bubblePosition,
                    onPositionChanged: state.setRecordingBubblePosition
                )
                .frame(maxWidth: .infinity)
                .frame(height: 190)
                .padding(.top, 4)
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: Bauspiel.Motion.Seconds.capsuleIn), value: state.screenRecordingOptions.cameraEnabled)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(L10n.tr("Cancel")) { state.dismissScreenRecordingSetup() }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut(.cancelAction)

            Spacer()

            Button {
                state.startScreenRecording()
            } label: {
                HStack(spacing: 8) {
                    ToolIcon(symbol: "record.circle", size: 16)
                    Text(L10n.tr("Start recording"))
                }
            }
            .prominentActionButtonStyle()
            .controlSize(.large)
            .disabled(!canStart)
            .keyboardShortcut(.defaultAction)
            .help(L10n.tr("Start recording"))
            .accessibilityLabel(L10n.tr("Start recording"))
        }
    }

    private func permissionMessage(for issue: ScreenRecordingSetupIssue) -> String {
        if issue == .screenPermission && state.screenRecordingRestartRequired {
            return L10n.tr("If access is enabled in Settings and Retry still fails, quit and reopen Ramble once.")
        }
        return issue.message
    }

    private var selectedDisplayName: String {
        state.screenDisplays.first(where: { $0.id == state.screenRecordingOptions.displayID })?.name
            ?? state.screenDisplays.first?.name
            ?? L10n.tr("Choose a display")
    }

    private var cameraSubtitle: String {
        guard state.screenRecordingOptions.cameraEnabled else { return L10n.tr("Bubble off") }
        switch state.screenCameraPermission {
        case .granted: return L10n.tr("Bubble on")
        case .notDetermined: return L10n.tr("Ask on start")
        case .denied: return L10n.tr("Allow in Settings")
        case .restricted: return L10n.tr("Restricted")
        }
    }

    private var microphoneSubtitle: String {
        guard state.screenRecordingOptions.microphoneEnabled else { return L10n.tr("Voice off") }
        switch state.screenMicrophonePermission {
        case .granted: return L10n.tr("Your voice")
        case .notDetermined: return L10n.tr("Ask on start")
        case .denied: return L10n.tr("Allow in Settings")
        case .restricted: return L10n.tr("Restricted")
        }
    }

    private var permissionIssue: ScreenRecordingSetupIssue? {
        guard !state.isLoadingScreenDisplays else { return nil }
        if state.screenDisplays.isEmpty {
            return state.screenSetupIssue ?? .noDisplay
        }
        if state.screenRecordingOptions.cameraEnabled {
            switch state.screenCameraPermission {
            case .denied: return .cameraPermission
            case .restricted: return .cameraRestricted
            case .granted, .notDetermined: break
            }
        }
        if state.screenRecordingOptions.microphoneEnabled {
            switch state.screenMicrophonePermission {
            case .denied, .restricted: return .microphonePermission
            case .granted, .notDetermined: break
            }
        }
        return nil
    }

    private var canStart: Bool {
        guard !state.isLoadingScreenDisplays, !state.screenDisplays.isEmpty else { return false }
        if state.screenRecordingOptions.cameraEnabled,
           state.screenCameraPermission == .denied || state.screenCameraPermission == .restricted {
            return false
        }
        if state.screenRecordingOptions.microphoneEnabled,
           state.screenMicrophonePermission == .denied || state.screenMicrophonePermission == .restricted {
            return false
        }
        return true
    }

    private func permissionRow(_ issue: ScreenRecordingSetupIssue) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                SetupStateBadge(glyph: .attention)
                VStack(alignment: .leading, spacing: 2) {
                    Text(issue.title)
                        .font(.detail.weight(.semibold))
                    Text(permissionMessage(for: issue))
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
            }
            HStack(spacing: 8) {
                if issue.settingsTitle != nil {
                    Button(L10n.tr("Settings")) { openSettings(for: issue) }
                        .buttonStyle(SoftButtonStyle())
                }
                if issue == .screenPermission && state.screenRecordingRestartRequired {
                    Button(L10n.tr("Restart")) { state.relaunchForScreenRecording() }
                        .buttonStyle(SoftButtonStyle())
                }
                Button(L10n.tr("Retry")) { state.retryScreenRecordingSetup() }
                    .buttonStyle(SoftButtonStyle())
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(padding: 14)
        .accessibilityElement(children: .contain)
    }

    private func openSettings(for issue: ScreenRecordingSetupIssue) {
        switch issue {
        case .screenPermission: state.openScreenRecordingSettings()
        case .cameraPermission, .cameraRestricted: state.openCameraSettings()
        case .microphonePermission: state.openMicrophoneSettings()
        case .noDisplay, .captureFailed: break
        }
    }

    private var cameraBinding: Binding<Bool> {
        Binding(
            get: { state.screenRecordingOptions.cameraEnabled },
            set: { enabled in
                state.screenRecordingOptions.cameraEnabled = enabled
                if enabled { state.requestScreenCameraAccessForPreview() }
                state.refreshScreenRecordingPermissions()
            }
        )
    }
}

private struct CaptureOptionRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    @Binding var isOn: Bool
    var isDisabled = false
    var onChange: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            RowIconBadge(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                LabelText(title)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(subtitle)
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(BlockSwitchStyle())
                .onChange(of: isOn) { _, _ in onChange?() }
                .disabled(isDisabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
        .opacity(isDisabled ? 0.45 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(isDisabled ? L10n.tr("Unavailable") : (isOn ? L10n.tr("On") : L10n.tr("Off")))
    }
}

/// A compatibility spelling for call sites that prefer the explicit suffix.
typealias ScreenRecordingSetupView = ScreenRecordingSetup

import AppKit
import DictationCore
import SwiftUI

/// What to record from the screen, before it starts: one sentence whose words
/// are the choices, and Start. With the camera there is a picture of the display
/// too, on which it is put in its place. The choices stay for the next time.
struct ScreenPage: View {
    var state: AppState
    let window: WindowModel
    /// The display this window is on.
    @State private var here: UInt32?
    @Environment(\.windowShape) private var shape
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let options = state.screenRecordingOptions
        let ready = ScreenReadiness(
            isLoading: state.isLoadingScreenDisplays,
            hasDisplay: !state.screenDisplays.isEmpty,
            found: state.screenSetupIssue,
            options: options,
            camera: state.screenCameraPermission,
            microphone: state.screenMicrophonePermission
        )
        GeometryReader { sheet in
            let picture = ScreenPicture(
                display: Self.size(of: options.displayID),
                sheet: sheet.size.height, hasIssue: ready.issue != nil, lift: shape.lift
            )
            PageScroll(spacing: 32) {
                ScreenSentence(state: state, here: here)
                if let issue = ready.issue { ScreenNeed(state: state, issue: issue) }
                buttons(canStart: ready.canStart && state.meetingState == .idle)
                if showsCamera { DisplayPicture(state: state, picture: picture).transition(.opacity) }
            }
            .animation(Bauspiel.Motion.quick, value: showsCamera)
        }
        .onAppear(perform: arrive)
        .onDisappear {
            // A start has said this by itself, and the recording goes on.
            if state.isScreenRecordingSetupPresented { state.dismissScreenRecordingSetup() }
        }
        .onChange(of: state.meetingState) { _, now in
            // A start that failed, or another recording that ended: the page is
            // asked for again.
            if now == .idle { arrive() }
        }
        // The answer to a question that Start asked.
        .onChange(of: state.microphoneGranted) { _ = state.refreshScreenRecordingPermissions() }
    }

    private var showsCamera: Bool {
        state.screenRecordingOptions.cameraEnabled && !state.screenCameraPermission.needsSettings
    }

    private func buttons(canStart: Bool) -> some View {
        HStack(spacing: 8) {
            Button(L10n.tr("Start recording"), action: start)
                .buttonStyle(.pill(.ink, height: WindowSize.pillLarge))
                .keyboardShortcut(window.key(.defaultAction))
                .disabled(!canStart)
            Button(L10n.tr("Cancel"), action: cancel)
                .buttonStyle(.pill(.quiet, height: WindowSize.pillLarge))
                .keyboardShortcut(window.key(.cancelAction))
        }
    }

    /// A window that came forward over the app to be recorded goes before the
    /// first picture is taken.
    private func start() {
        state.startScreenRecording()
        if state.meetingState == .starting { window.visit?.end(dismissWindow) }
    }

    private func cancel() {
        state.cancelScreenRecordingSetup()
        let visit = window.visit
        window.leave()
        visit?.end(dismissWindow)
    }

    /// The keys and the menu have prepared the page already. Whoever only came
    /// here has not.
    private func arrive() {
        here = (NSApp.keyWindow?.screen ?? NSScreen.main).flatMap(Self.number)
        if !state.isScreenRecordingSetupPresented { state.prepareScreenRecording() }
    }

    private static func number(of screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func size(of display: UInt32?) -> CGSize? {
        guard let display else { return nil }
        return NSScreen.screens.first { number(of: $0) == display }?.frame.size
    }
}

// MARK: - The sentence

/// "Record this display with my voice, the Mac's sound and no camera."
private struct ScreenSentence: View {
    var state: AppState
    let here: UInt32?
    @Environment(\.windowShape) private var shape

    var body: some View {
        let options = state.screenRecordingOptions
        let values = [
            ScreenWords.display(options.displayID, of: state.screenDisplays, here: here),
            ScreenWords.voice(options.microphoneEnabled),
            ScreenWords.sound(options.systemAudioEnabled && hasSound),
            ScreenWords.camera(options.cameraEnabled),
        ]
        let sentence = Sentence(L10n.mac("Record %@ with %@, %@ and %@."))
        SentenceLine(sentence: sentence, role: role, spoken: sentence.spoken(values)) { slot in
            word(slot, value: values[min(slot, values.count - 1)])
        }
        .disabled(state.meetingState != .idle)
    }

    private var role: WindowType.Role { shape.isNarrow ? WindowType.sentenceNarrow : WindowType.sentence }
    /// macOS lets no app hear another before 14.2.
    private var hasSound: Bool { state.systemAudioMode != .unsupported }

    @ViewBuilder
    private func word(_ slot: Int, value: String) -> some View {
        switch slot {
        case 0:
            SentenceWord(value: value, name: L10n.tr("Display"), role: role) {
                Picker(L10n.tr("Display"), selection: state.binding(\.screenRecordingOptions.displayID)) {
                    ForEach(state.screenDisplays) { display in
                        Text(verbatim: ScreenWords.display(display.id, of: state.screenDisplays, here: here))
                            .tag(UInt32?.some(display.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        case 1:
            YesOrNo(value: value, name: L10n.tr("Microphone"), role: role, isOn: voice, title: ScreenWords.voice)
        case 2:
            YesOrNo(
                value: value, name: L10n.tr("Mac audio"), role: role,
                isOn: state.binding(\.screenRecordingOptions.systemAudioEnabled), title: ScreenWords.sound
            )
            .disabled(!hasSound)
            .help(hasSound ? "" : L10n.tr("Unavailable on this Mac"))
        default:
            YesOrNo(value: value, name: L10n.tr("Camera"), role: role, isOn: camera, title: ScreenWords.camera)
        }
    }

    /// A permission may have changed since it was looked at.
    private var voice: Binding<Bool> {
        Binding(
            get: { state.screenRecordingOptions.microphoneEnabled },
            set: { isOn in
                state.screenRecordingOptions.microphoneEnabled = isOn
                _ = state.refreshScreenRecordingPermissions()
            }
        )
    }

    /// Whoever turns the camera on expects to see themself, so this is when
    /// macOS asks for it.
    private var camera: Binding<Bool> {
        Binding(
            get: { state.screenRecordingOptions.cameraEnabled },
            set: { isOn in
                state.screenRecordingOptions.cameraEnabled = isOn
                if isOn { state.requestScreenCameraAccessForPreview() }
                _ = state.refreshScreenRecordingPermissions()
            }
        )
    }
}

/// "my voice" or "no voice".
private struct YesOrNo: View {
    let value: String
    /// What the word stands for, for a screen reader.
    let name: String
    let role: WindowType.Role
    @Binding var isOn: Bool
    let title: (Bool) -> String

    var body: some View {
        SentenceWord(value: value, name: name, role: role) {
            Picker(name, selection: $isOn) {
                Text(verbatim: title(true)).tag(true)
                Text(verbatim: title(false)).tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}

// MARK: - What is in the way

/// A permission that is missing, a display that is not there, a start that
/// failed: each with its way on.
private struct ScreenNeed: View {
    var state: AppState
    let issue: ScreenRecordingSetupIssue

    var body: some View {
        // macOS can keep the old answer for a program that runs. Then only a new
        // start of Ramble helps.
        let needsRestart = issue == .screenPermission && state.screenRecordingRestartRequired
        NeedBlock(
            title: issue.title,
            detail: needsRestart
                ? L10n.tr("If access is enabled in Settings and Retry still fails, quit and reopen Ramble once.")
                : issue.message
        ) {
            FlowRow(spacing: 8, lineSpacing: 8) {
                if issue.settingsTitle != nil {
                    Button(L10n.tr("Open System Settings"), action: openSettings).buttonStyle(.pill)
                }
                if needsRestart {
                    Button(L10n.tr("Restart")) { state.relaunchForScreenRecording() }.buttonStyle(.pill)
                }
                Button(L10n.tr("Retry")) { state.retryScreenRecordingSetup() }.buttonStyle(.pill)
            }
        }
    }

    private func openSettings() {
        switch issue {
        case .screenPermission: state.openScreenRecordingSettings()
        case .cameraPermission, .cameraRestricted: state.openCameraSettings()
        case .microphonePermission: state.openMicrophoneSettings()
        case .noDisplay, .captureFailed: break
        }
    }
}

// MARK: - The picture

/// The display with the camera on it, to put it in its place. Its windows are drawn: nothing of
/// the real screen is read before Start.
private struct DisplayPicture: View {
    var state: AppState
    let picture: ScreenPicture
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ground = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ground
            .fill(Bauspiel.Palette.wellHi)
            .aspectRatio(picture.shape, contentMode: .fit)
            .overlay {
                GeometryReader { place in
                    DrawnWindows(size: place.size)
                    CameraBubble(state: state, size: place.size)
                }
            }
            .clipShape(ground)
            .overlay {
                if contrast == .increased {
                    ground.strokeBorder(Bauspiel.Palette.edge, lineWidth: Bauspiel.Line.contrastEdge)
                }
            }
            // Left is left on a display, in every language.
            .environment(\.layoutDirection, .leftToRight)
            .frame(maxWidth: picture.widest)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.tr("Your display"))
    }
}

private struct DrawnWindows: View {
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            sheet(CGRect(x: 0.10, y: 0.14, width: 0.56, height: 0.66), Bauspiel.Palette.sheet)
            VStack(alignment: .leading, spacing: size.height * 0.023) {
                line(0.22, isTitle: true)
                line(0.37)
                line(0.335)
                line(0.35)
                line(0.16)
            }
            .offset(x: size.width * 0.18, y: size.height * 0.25)
            // Two dark windows would run together: the one in front is lighter.
            sheet(CGRect(x: 0.58, y: 0.30, width: 0.34, height: 0.42), Bauspiel.Palette.raised)
        }
        .accessibilityHidden(true)
    }

    private func sheet(_ share: CGRect, _ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(color)
            .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            .frame(width: size.width * share.width, height: size.height * share.height)
            .offset(x: size.width * share.minX, y: size.height * share.minY)
    }

    private func line(_ share: CGFloat, isTitle: Bool = false) -> some View {
        Capsule()
            .fill(isTitle ? Bauspiel.Palette.secondary : Bauspiel.Palette.wellHi)
            .frame(width: size.width * share, height: isTitle ? 9 : 6)
    }
}

/// The camera on the display: dragged to its place, or moved with the arrow
/// keys. The recording begins with it there.
private struct CameraBubble: View {
    var state: AppState
    let size: CGSize
    @State private var start: NormalizedPoint?
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private static let space = "the picture of the display"

    var body: some View {
        let options = state.screenRecordingOptions
        let diameter = min(size.width, size.height) * ScreenBubbleGeometry.clampedScale(options.bubbleScale)
        let place = ScreenBubbleGeometry.clampedPosition(options.bubblePosition, scale: options.bubbleScale, in: size)
        let isLive = state.screenCameraPermission == .granted
        ZStack {
            face(isLive: isLive, diameter: diameter)
                .frame(width: diameter, height: diameter)
                .clipShape(.circle)
                .overlay { Circle().strokeBorder(Bauspiel.Palette.sheet, lineWidth: 3) }
                .shadow(color: .black.opacity(0.18), radius: start == nil ? 6 : 12, y: 2)
                .scaleEffect(start != nil && !still ? 1.04 : 1)
                .animation(still ? nil : Bauspiel.Motion.release, value: start == nil)
                .contentShape(.circle)
                .focusable(interactions: .activate)
                .focused($isFocused)
                .modifier(FocusRing(shape: .circle, isShown: isFocused))
                .onMoveCommand(perform: step)
                .gesture(drag(from: place, scale: options.bubbleScale))
                .help(L10n.tr("Drag to move the camera bubble"))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    isLive ? L10n.tr("Live camera bubble preview") : L10n.tr("Camera preview unavailable")
                )
                .accessibilityHint(L10n.tr("Drag to move the camera bubble"))
                .position(x: place.x * size.width, y: place.y * size.height)
        }
        .coordinateSpace(name: Self.space)
    }

    @ViewBuilder
    private func face(isLive: Bool, diameter: CGFloat) -> some View {
        if isLive { CameraPicture() } else { DrawnPerson(diameter: diameter) }
    }

    private func drag(from place: NormalizedPoint, scale: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { hand in
                let from = start ?? place
                if start == nil { start = from }
                state.setRecordingBubblePosition(
                    ScreenPicture.moved(from, by: hand.translation, scale: scale, in: size)
                )
            }
            .onEnded { _ in start = nil }
    }

    private func step(_ direction: MoveCommandDirection) {
        let way: CGSize = switch direction {
        case .up: CGSize(width: 0, height: -12)
        case .down: CGSize(width: 0, height: 12)
        case .left: CGSize(width: -12, height: 0)
        case .right: CGSize(width: 12, height: 0)
        @unknown default: .zero
        }
        let options = state.screenRecordingOptions
        state.setRecordingBubblePosition(
            ScreenPicture.moved(options.bubblePosition, by: way, scale: options.bubbleScale, in: size)
        )
    }
}

/// Where a person will be, as long as the camera may not be used yet.
private struct DrawnPerson: View {
    let diameter: CGFloat

    var body: some View {
        ZStack {
            Bauspiel.Palette.ink
            Circle()
                .fill(Bauspiel.Palette.sheet)
                .frame(width: diameter * 0.36, height: diameter * 0.36)
                .offset(y: diameter * -0.10)
            Circle()
                .fill(Bauspiel.Palette.sheet)
                .frame(width: diameter * 0.68, height: diameter * 0.68)
                .offset(y: diameter * 0.50)
        }
    }
}

import AppKit
import DictationCore
import SwiftUI

/// Starts a recording, and pauses and stops it in the same place.
struct RecordPill: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        HStack(spacing: 0) {
            // One view from rest to the end of a recording: a finger that is
            // held on it must not lose it when the recording starts.
            RecordPress(state: state)
            switch state.meetingState {
            case .idle:
                RecordMenuButton(state: state, window: window)
            case .recording, .paused:
                LiveButtons(state: state)
                    .padding(.trailing, 6)
                    // The word on Stop has all the room that the time leaves.
                    .layoutPriority(1)
            case .starting, .stopping:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PillGround())
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                DeletedNote(state: state, window: window)
                SoundNote(state: state, window: window)
            }
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.top) { $0[.bottom] + 12 }
        }
        .popover(isPresented: Binding(
            get: { state.isSystemAudioIntroPresented },
            set: { if !$0, state.isSystemAudioIntroPresented { state.dismissSystemAudioIntro() } }
        ), arrowEdge: .top) {
            SoundQuestion(state: state).followingInterfaceLanguage()
        }
        .modifier(WorksWithoutTheList(state: state, window: window))
    }
}

// MARK: - The dot

/// The dot, and beside it Record or the time. A press starts a recording. Held
/// down, it records until it is let go and then waits: a second press goes on.
private struct RecordPress: View {
    var state: AppState
    @GestureState private var isTracked = false
    @State private var isDown = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private static let clock = WindowType.Role(face: .label, size: 15, lineHeight: 21, tracking: 0, tabular: true)

    var body: some View {
        let phase = state.meetingState
        let isPaused = phase == .paused
        // Stop has a button of its own, so the time cannot be hit by mistake.
        let isPressable = phase == .idle || phase == .starting || isPaused
        let isButton = phase == .idle || phase == .starting
        HStack(spacing: 12) {
            LiveDot(isOn: phase != .paused && phase != .stopping, size: 16)
                .spot(.record)
            switch phase {
            case .idle:
                Text(L10n.tr("Record")).written(WindowType.textStrong).lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: "⌘N").written(WindowType.tiny, Bauspiel.Palette.caption).fixedSize()
            case .starting:
                Text(L10n.tr("Starting")).written(WindowType.textStrong).lineLimit(1)
            case .stopping:
                Text(L10n.tr("Saving")).written(WindowType.textStrong).lineLimit(1)
            case .recording, .paused:
                Text(RecordingTime.clock(state.liveDuration)).written(Self.clock).fixedSize()
            }
        }
        .padding(.leading, 17)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
        .offset(y: isTracked && isPressable && !still ? Bauspiel.Motion.flatTravel : 0)
        .animation(isTracked ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: isTracked)
        .gesture(DragGesture(minimumDistance: 0)
            .updating($isTracked) { _, value, _ in value = true }
            .onChanged { _ in
                guard !isDown, isPressable else { return }
                isDown = true
                state.pressRecorder()
            }
            .onEnded { _ in
                guard isDown else { return }
                isDown = false
                state.releaseRecorder()
            })
        // The press was taken away: a menu came up, or the window went.
        .onChange(of: isTracked) { _, isHeld in if !isHeld { letGo() } }
        .onDisappear { letGo() }
        .focusable(isButton, interactions: .activate)
        .focused($isFocused)
        .modifier(FocusRing(shape: .capsule, isShown: isFocused && isButton))
        .onKeyPress(keys: [.space, .return], phases: .down) { _ in
            guard isButton else { return .ignored }
            tap()
            return .handled
        }
        .help(phase == .idle ? L10n.tr("Start recording") : isPaused ? L10n.tr("Resume recording") : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name(of: phase))
        .accessibilityValue(phase == .recording || isPaused ? RecordingTime.spoken(state.liveDuration) : "")
        .accessibilityAddTraits(isButton ? .isButton : [])
        .accessibilityAction { if isButton { tap() } }
    }

    private func name(of phase: AppState.MeetingState) -> String {
        switch phase {
        case .idle: L10n.tr("Record")
        case .starting: L10n.tr("Starting")
        case .recording: L10n.tr("Recording")
        case .paused: L10n.tr("Recording, paused")
        case .stopping: L10n.tr("Saving")
        }
    }

    /// A key and a screen reader press and let go at once.
    private func tap() {
        let now = ContinuousClock.now
        state.pressRecorder(at: now)
        state.releaseRecorder(at: now)
    }

    private func letGo() {
        guard isDown else { return }
        isDown = false
        state.releaseRecorder(cancelled: true)
    }
}

// MARK: - While it records

private struct LiveButtons: View {
    var state: AppState

    var body: some View {
        let isPaused = state.meetingState == .paused
        let pause = isPaused ? L10n.tr("Resume recording") : L10n.tr("Pause recording")
        HStack(spacing: 4) {
            FlagButton(state: state)
            Button {
                if isPaused { state.resumeRecording() } else { state.pauseRecording() }
            } label: {
                ToolIcon(symbol: isPaused ? "play.fill" : "pause.fill", size: 18, solid: true)
            }
            .buttonStyle(.pill(.quiet, round: true))
            .help(pause)
            .accessibilityLabel(pause)
            // Where the word is too long for the pill, the sign says it.
            ViewThatFits(in: .horizontal) {
                stop { Text(L10n.tr("Stop")) }.buttonStyle(.pill(.ink))
                stop { RoundedRectangle(cornerRadius: 2, style: .continuous).frame(width: 11, height: 11) }
                    .buttonStyle(.pill(.ink, round: true))
            }
        }
    }

    private func stop<Face: View>(@ViewBuilder _ face: () -> Face) -> some View {
        Button(action: { state.stopRecording() }, label: face)
            .help(L10n.tr("Stop recording"))
            .accessibilityLabel(L10n.tr("Stop recording"))
            .accessibilityHint(L10n.tr("Ends the recording and keeps it"))
    }
}

/// What the flag does, and the keys that do it.
enum FlagHint {
    static func text(_ shortcut: KeyCombination?) -> String {
        let name = L10n.mac("Bookmark this moment")
        guard let keys = shortcut?.displayString else { return name }
        // Keys read from left to right in Hebrew too.
        return L10n.shared.language.isRightToLeft ? "\(name) (\u{2066}\(keys)\u{2069})" : "\(name) (\(keys))"
    }
}

/// Marks this moment, and is full for as long as it takes to see it.
private struct FlagButton: View {
    var state: AppState
    @State private var isFull = false
    /// Counts the marks that were seen here: a new one starts the wait anew.
    @State private var marks = 0

    var body: some View {
        let title = L10n.mac("Bookmark this moment")
        let live = state.liveRecording?.id
        Button(action: mark) { FlagSign(isFull: isFull) }
            .buttonStyle(.pill(.quiet, round: true))
            // These keys work from any app. ⌘M stays Minimize.
            .help(FlagHint.text(state.momentFlagShortcut))
            .accessibilityLabel(title)
            // A mark that was made with the keys fills the flag as well.
            .onChange(of: live.map { state.momentFlags(for: $0).count } ?? 0) { before, now in
                if now > before { marks += 1 }
            }
            .task(id: marks) {
                guard marks > 0 else { return }
                isFull = true
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { isFull = false }
            }
    }

    private func mark() {
        // With its recording named, it is silent: the flag here is the answer.
        guard let live = state.liveRecording, let flag = state.dropMomentFlag(itemID: live.id) else { return }
        AccessibilityNotification.Announcement(L10n.tr("Bookmark added at %@.", flag.formattedTimestamp)).post()
    }
}

/// A flag in the line of the other signs. The family has none.
private struct FlagSign: View {
    let isFull: Bool

    var body: some View {
        ZStack {
            if isFull { Flag().fill() }
            Flag().stroke(style: StrokeStyle(lineWidth: 1.75 * 18 / 24, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    private struct Flag: Shape {
        func path(in rect: CGRect) -> Path {
            var flag = Path()
            flag.move(to: CGPoint(x: 5.5, y: 21))
            flag.addLine(to: CGPoint(x: 5.5, y: 4.5))
            flag.addCurve(
                to: CGPoint(x: 18.5, y: 4.5), control1: CGPoint(x: 10, y: 2.5), control2: CGPoint(x: 14, y: 6.5)
            )
            flag.addLine(to: CGPoint(x: 18.5, y: 14))
            flag.addCurve(
                to: CGPoint(x: 5.5, y: 14), control1: CGPoint(x: 14, y: 16), control2: CGPoint(x: 10, y: 12)
            )
            let unit = rect.width / 24
            return flag.applying(CGAffineTransform(scaleX: unit, y: unit)).offsetBy(dx: rect.minX, dy: rect.minY)
        }
    }
}

// MARK: - What to record

/// The arrow at the end of the pill: something else to record than sound.
private struct RecordMenuButton: View {
    var state: AppState
    let window: WindowModel
    @State private var menu = UpwardMenu()
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let title = L10n.mac("What to record")
        Button { menu.open(items) } label: {
            Group {
                if state.importActivity.copying > 0 {
                    // A file that was chosen is being read.
                    ProgressView().controlSize(.small)
                } else {
                    ToolIcon(symbol: "chevron.down", size: 16)
                        .rotationEffect(.degrees(180))
                        .foregroundStyle(isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                }
            }
            .frame(width: 48, height: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background { UpwardMenu.Place(menu: menu) }
        .focused($isFocused)
        .modifier(FocusRing(shape: Circle().inset(by: 6), isShown: isFocused))
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }

    private var items: [UpwardMenu.Item] {
        var items = [
            UpwardMenu.Item(title: L10n.mac("Sound"), key: "n", modifiers: .command) {
                state.startNewRecording()
            },
        ]
        // Both sides of a call. The first time, it asks before it starts.
        if state.systemAudioMode == .enabled {
            items.append(UpwardMenu.Item(title: L10n.mac("With this Mac’s sound"), keys: state.recordingShortcut) {
                state.startRecording()
            })
        }
        items.append(UpwardMenu.Item(title: L10n.mac("The screen…"), keys: state.screenRecordingShortcut) {
            state.prepareScreenRecording()
            window.go(to: .recordScreen)
        })
        items.append(UpwardMenu.Item(title: L10n.mac("From a file…"), key: "o", modifiers: .command) {
            window.isChoosingFiles = true
        })
        return items
    }
}

/// A real menu that opens over its button. SwiftUI opens one downwards, and
/// under this button the window ends.
@MainActor
private final class UpwardMenu {
    struct Item {
        let title: String
        let key: String
        let modifiers: NSEvent.ModifierFlags
        let act: @MainActor () -> Void

        init(
            title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [],
            act: @escaping @MainActor () -> Void
        ) {
            self.title = title
            self.key = key
            self.modifiers = modifiers
            self.act = act
        }

        /// The keys that were chosen in Settings, where a menu can print them.
        init(title: String, keys: KeyCombination?, act: @escaping @MainActor () -> Void) {
            let key = keys.flatMap { KeyCombination.menuKey(for: $0.keyCode) }
            self.init(
                title: title, key: key.map { String($0.character) } ?? "",
                modifiers: key == nil ? [] : keys?.modifierFlags ?? [], act: act
            )
        }
    }

    private weak var view: NSView?

    func open(_ items: [Item]) {
        guard let view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let isMirrored = L10n.shared.language.isRightToLeft
        menu.userInterfaceLayoutDirection = isMirrored ? .rightToLeft : .leftToRight
        for item in items {
            let choice = Choice(item.act)
            let row = NSMenuItem(title: item.title, action: #selector(Choice.choose), keyEquivalent: item.key)
            row.keyEquivalentModifierMask = item.modifiers
            row.target = choice
            // The row holds its target weakly, and this keeps it.
            row.representedObject = choice
            menu.addItem(row)
        }
        // A menu hangs from its top corner, so the corner goes up by its height.
        let size = menu.size
        let edge = isMirrored ? view.bounds.maxX + 12 - size.width : view.bounds.minX - 12
        let top = view.isFlipped ? view.bounds.minY - 8 - size.height : view.bounds.maxY + 8 + size.height
        menu.popUp(positioning: nil, at: NSPoint(x: edge, y: top), in: view)
    }

    /// Where the button is, in terms a menu understands.
    struct Place: NSViewRepresentable {
        let menu: UpwardMenu

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            menu.view = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { menu.view = view }
    }

    @MainActor
    private final class Choice: NSObject {
        private let act: @MainActor () -> Void

        init(_ act: @escaping @MainActor () -> Void) { self.act = act }

        @objc func choose() { act() }
    }
}

// MARK: - Over the pill

/// A sound does not arrive while something else is open. The page of the
/// recording says it at length; here it is one sentence and what helps.
private struct SoundNote: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        if state.isRecordingInProgress, window.page.open != state.liveRecording?.id {
            let troubles = LiveTrouble.all(microphone: state.liveMicrophoneHealth, mac: state.liveCaptureHealth)
            if !troubles.isEmpty { note(troubles) }
        }
    }

    private func note(_ troubles: [LiveTrouble]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(troubles) { trouble in
                HStack(alignment: .top, spacing: 8) {
                    SignView(sign: .need, size: 16).padding(.top, 1)
                    Text(trouble.title).written(WindowType.small)
                }
                .help(trouble.detail ?? "")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(trouble.title)
                .accessibilityValue(trouble.detail ?? "")
            }
            if troubles.contains(where: \.isPermission) {
                Button(L10n.tr("Open System Settings")) { state.openSystemAudioSettings() }
                    .buttonStyle(.pill(.soft, height: 30))
                Text(L10n.tr("Finish the current recording first. Relaunching now would end it."))
                    .written(WindowType.tiny, Bauspiel.Palette.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RaisedGround(isChosen: true, isHovered: false) }
        .accessibilityElement(children: .contain)
    }
}

/// Asked once, before the first recording that hears this Mac as well.
private struct SoundQuestion: View {
    var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Ready to record"))
                .written(WindowType.textStrong)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.mac("Ramble records your voice and what this Mac plays, such as the others in a call. macOS asks you to allow it the first time."))
                .written(WindowType.small)
            Text(L10n.mac("Everything stays on this Mac. Ask the others before you record them: in many places the law requires it."))
                .written(WindowType.small, Bauspiel.Palette.secondary)
            Text(L10n.tr("With headphones, your microphone doesn’t pick up the others. That helps Ramble tell you apart from them."))
                .written(WindowType.small, Bauspiel.Palette.secondary)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.tr("Cancel")) { state.dismissSystemAudioIntro() }
                    .buttonStyle(.pill(.quiet))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("Continue")) { state.confirmSystemAudioIntro(includeSystemAudio: true) }
                    .buttonStyle(.pill(.ink))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 320)
        .tint(Bauspiel.Palette.ink)
    }
}

// MARK: - What lies under it

/// Glass where macOS has it. Elsewhere, and where glass is hard to see through,
/// a sheet of paper.
private struct PillGround: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !isOpaque, contrast != .increased {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            let shade = scheme == .light ? 1.0 : 0
            content.background {
                Capsule()
                    .fill(Bauspiel.Palette.raised)
                    .shadow(color: .black.opacity(0.05 * shade), radius: 1, y: 1)
                    .shadow(color: .black.opacity(0.06 * shade), radius: 10, y: 6)
                    .overlay {
                        Capsule().strokeBorder(
                            contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.hairline,
                            lineWidth: Bauspiel.Line.contrastEdge
                        )
                    }
            }
        }
    }
}

/// The pill is there when the list is folded away, so what must work then as
/// well is done here.
private struct WorksWithoutTheList: ViewModifier {
    var state: AppState
    let window: WindowModel

    func body(content: Content) -> some View {
        content
            // It may have gone while the voice was being taught.
            .onAppear { window.forgetWhatIsGone(from: state, order: []) }
            // Something was deleted elsewhere, or its time to be kept is over.
            .onChange(of: state.history) { old, _ in
                window.forgetWhatIsGone(from: state, order: window.listContents(of: old, state.recordings).order)
            }
            .onChange(of: state.recordings) { old, _ in
                window.forgetWhatIsGone(from: state, order: window.listContents(of: state.history, old).order)
            }
            .background {
                // The menu prints ⌘F. ⌘K, the older way, stays.
                Button("") { window.openSearch() }
                    .keyboardShortcut("k", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }
}

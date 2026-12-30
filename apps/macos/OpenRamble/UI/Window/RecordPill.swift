import AppKit
import CoreText
import DictationCore
import SwiftUI

/// Starts a recording, and pauses and stops it in the same place. On the page of the recording
/// that runs, that place is the dock of the page.
struct RecordPill: View {
    var state: AppState
    let window: WindowModel
    let spot: RecordPlace.Spot
    let hasArrow: Bool
    @State private var isHovered = false
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var still

    /// The list is glass, and Record lies on it as paper. Over the page it is glass itself.
    private var isOnGlass: Bool { spot == .list }
    /// While it records it only holds buttons.
    private var isButton: Bool { state.meetingState == .idle || state.meetingState == .starting }
    /// Glass answers the pointer by itself, and paper is told to.
    private var isLit: Bool { isHovered && isButton && (isOnGlass || !Floating.answersPointer) }

    /// What Ramble says to the last click.
    private var answer: WindowNotices.Item? { state.windowNotices.overRecord(on: window.page) }

    var body: some View {
        FloatingGroup(spacing: DockSize.gap) { pill }
            // What is said over it flows out of it and back.
            .animation(still ? nil : Bauspiel.Motion.move, value: state.justDeleted?.entries.count)
            .animation(still ? nil : Bauspiel.Motion.move, value: answer?.id)
            .popover(isPresented: Binding(
                get: { state.isSystemAudioIntroPresented },
                set: { if !$0, state.isSystemAudioIntroPresented { state.dismissSystemAudioIntro() } }
            ), arrowEdge: .top) {
                SoundQuestion(state: state).followingInterfaceLanguage()
            }
            .modifier(WorksWithoutTheList(state: state, window: window))
    }

    private var pill: some View {
        HStack(spacing: 0) {
            // One view from rest to the end of a recording: a finger that is
            // held on it must not lose it when the recording starts.
            RecordPress(state: state, isShort: spot == .besideDock)
            switch state.meetingState {
            case .idle:
                if hasArrow { RecordMenuButton(state: state, window: window) }
            case .recording, .paused:
                LiveButtons(state: state, hasWords: spot == .dock)
                    .padding(.trailing, 8)
                    // The word on Stop has all the room that the time leaves.
                    .layoutPriority(1)
            case .starting, .stopping:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Only the light has this pace. What lies in the pill moves with the pill.
            Capsule(style: .circular).fill(Bauspiel.Palette.well)
                .animation(Bauspiel.Motion.quick) { $0.opacity(isLit ? 1 : 0) }
        }
        .floats(paper: isOnGlass ? Self.paper : nil, isOnGlass: isOnGlass, answersPress: isButton)
        .piece("Record", of: glass)
        .onHover { isHovered = $0 }
        .overlay(alignment: spot == .besideDock ? .topTrailing : .top) {
            VStack(spacing: DockSize.gap) {
                if let answer {
                    AnswerNote(state: state, answer: answer, isOnGlass: isOnGlass, group: glass)
                        .id(answer.id)
                        .transition(.opacity)
                }
                DeletedNote(state: state, window: window, isOnGlass: isOnGlass, group: glass)
                SoundNote(state: state, window: window, isOnGlass: isOnGlass, group: glass)
            }
            .frame(width: WindowSize.recordWidth)
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.top) { $0[.bottom] + DockSize.gap }
        }
    }

    /// A little of the desk still comes through. No words lie behind it: the rows end before it.
    private static let paper = Bauspiel.Palette.raised.opacity(0.7)

    /// How wide the dot and the word are, with the room round them.
    static var shortWidth: CGFloat {
        let letters: [NSAttributedString.Key: Any] = [
            .font: OnestCascade.ctFont(Bauspiel.Typography.labelFace, size: WindowType.textStrong.size),
        ]
        let word = CTLineCreateWithAttributedString(NSAttributedString(string: L10n.tr("Record"), attributes: letters))
        let long = CGFloat(CTLineGetTypographicBounds(word, nil, nil, nil)).rounded(.up)
        return RecordPress.side + RecordPress.dot + RecordPress.gap + long + RecordPress.side + 2
    }

    /// And how much more with the arrow, which brings the room at the end with it.
    static let arrowWidth = RecordMenuButton.side - RecordPress.side
}

// MARK: - The dot

/// The dot, and beside it Record or the time. A press starts a recording. Held
/// down, it records until it is let go and then waits: a second press goes on.
private struct RecordPress: View {
    static let side: CGFloat = 18
    static let dot: CGFloat = 16
    static let gap: CGFloat = 12
    /// At rest the dot is a quiet mark in the same place. It is whole when the microphone opens.
    private static let rest: CGFloat = 11

    var state: AppState
    /// Only the dot and the word have room.
    let isShort: Bool
    @GestureState private var isTracked = false
    @State private var isDown = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    /// Not tabular: Onest sets its narrow 1 in a gap then.
    private static let clock = WindowType.Role(face: .label, size: 15, lineHeight: 21, tracking: 0, tabular: false)

    var body: some View {
        let phase = state.meetingState
        let isPaused = phase == .paused
        // Stop has a button of its own, so the time cannot be hit by mistake.
        let isPressable = phase == .idle || phase == .starting || isPaused
        let isButton = phase == .idle || phase == .starting
        HStack(spacing: Self.gap) {
            LiveDot(isOn: phase != .paused && phase != .stopping, size: Self.dot)
                .animation(still ? nil : Bauspiel.Motion.move) { $0.scaleEffect(isButton ? Self.rest / Self.dot : 1) }
                .background {
                    VoiceGlow(isOn: phase == .recording) { max(state.liveLevels.microphone, state.liveLevels.system) }
                        .frame(width: GlowMotion.size, height: GlowMotion.size)
                }
            switch phase {
            case .idle:
                word(L10n.tr("Record"))
            case .starting:
                // A longer word would not fit there, and in a moment it stands elsewhere.
                word(isShort ? L10n.tr("Record") : L10n.tr("Starting"))
            case .stopping:
                word(L10n.tr("Saving"))
            case .recording, .paused:
                Text(RecordingTime.clock(state.liveDuration)).written(Self.clock).fixedSize()
            }
        }
        .padding(.leading, Self.side)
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
        // It is no key for dictating, and says so.
        .help(
            phase == .idle ? ShortcutHint.text(L10n.tr("Start recording"), "⌘N") + "\n" + Self.purpose
                : isPaused ? L10n.tr("Resume recording") : ""
        )
        .accessibilityRepresentation {
            // A running time is something to read. An action alone would make it a button.
            if isButton {
                Button(name(of: phase), action: tap)
                    .accessibilityHint(phase == .idle ? Self.purpose : "")
            } else {
                // Of plain words a screen reader reads the label and never the value.
                Text(phase == .stopping ? name(of: phase) : name(of: phase) + ", " + RecordingTime.spoken(state.liveDuration))
            }
        }
    }

    private static var purpose: String { L10n.mac("Voice note or meeting") }

    private func word(_ text: String) -> some View {
        Text(text).written(WindowType.textStrong).lineLimit(1).minimumScaleFactor(0.8)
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
    /// On its own page there is room to say what each sign does.
    let hasWords: Bool

    var body: some View {
        if hasWords {
            ViewThatFits(in: .horizontal) {
                buttons(hasWords: true)
                buttons(hasWords: false)
            }
        } else {
            buttons(hasWords: false)
        }
    }

    private func buttons(hasWords: Bool) -> some View {
        let isPaused = state.meetingState == .paused
        let pause = isPaused ? L10n.tr("Resume recording") : L10n.tr("Pause recording")
        return HStack(spacing: 4) {
            FlagButton(state: state, hasWord: hasWords)
            Button {
                if isPaused { state.resumeRecording() } else { state.pauseRecording() }
            } label: {
                SignAndWord(word: hasWords ? (isPaused ? L10n.tr("Continue") : L10n.tr("Pause")) : nil) {
                    ToolIcon(symbol: isPaused ? "play.fill" : "pause.fill", size: 18, solid: true)
                }
            }
            .buttonStyle(.pill(.quiet, round: !hasWords))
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

/// The face of a button: its sign, and the word where there is room for it.
private struct SignAndWord<Drawing: View>: View {
    let word: String?
    @ViewBuilder let sign: () -> Drawing

    var body: some View {
        HStack(spacing: 6) {
            sign()
            if let word { Text(word) }
        }
    }
}

/// A name with the keys that do the same, for a hint.
enum ShortcutHint {
    static func text(_ name: String, _ keys: String) -> String {
        // Keys read from left to right in Hebrew too.
        L10n.shared.language.isRightToLeft ? "\(name) (\u{2066}\(keys)\u{2069})" : "\(name) (\(keys))"
    }
}

/// What the flag does, and the keys that do it.
enum FlagHint {
    static func text(_ shortcut: KeyCombination?) -> String {
        let name = L10n.mac("Bookmark this moment")
        guard let keys = shortcut?.displayString else { return name }
        return ShortcutHint.text(name, keys)
    }
}

/// Marks this moment, and is full for as long as it takes to see it.
private struct FlagButton: View {
    var state: AppState
    let hasWord: Bool
    @State private var isFull = false
    /// Counts the marks that were seen here: a new one starts the wait anew.
    @State private var marks = 0

    var body: some View {
        let title = L10n.mac("Bookmark this moment")
        let live = state.liveRecording?.id
        Button(action: mark) {
            SignAndWord(word: hasWord ? L10n.mac("Bookmark") : nil) { FlagSign(isFull: isFull) }
        }
            .buttonStyle(.pill(.quiet, round: !hasWord))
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
    static let side: CGFloat = 48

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
            .frame(width: Self.side, height: Self.side)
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

/// What stands over Record in whole sentences.
private struct NoteShape: ViewModifier {
    let name: String
    /// The list lies under it.
    let isOnGlass: Bool
    /// The glass of Record, out of which it comes.
    let group: Namespace.ID

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .floats(in: .rect(cornerRadius: WindowSize.paneRadius, style: .continuous), isOnGlass: isOnGlass)
            .piece(name, of: group)
    }
}

/// The answer to a click that the page has no place for, and what went wrong meanwhile. It goes by
/// itself, but not from under the pointer, and what went wrong not behind another app either.
private struct AnswerNote: View {
    var state: AppState
    let answer: WindowNotices.Item
    let isOnGlass: Bool
    let group: Namespace.ID
    @State private var isHovered = false
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        let isProblem = answer.notice.kind != .info
        let waits = isHovered || isProblem && activeState == .inactive
        HStack(alignment: .top, spacing: 8) {
            if isProblem { SignView(sign: .need, size: 16).padding(.top, 1) }
            Text(answer.notice.message).written(WindowType.small)
        }
        .modifier(NoteShape(name: "Answer", isOnGlass: isOnGlass, group: group))
        .accessibilityElement(children: .combine)
        .onHover { isHovered = $0 }
        .task(id: waits) {
            guard !waits else { return }
            try? await Task.sleep(for: WindowNotices.lasts)
            if !Task.isCancelled { state.putAway(answer) }
        }
    }
}

/// A sound does not arrive while something else is open. The page of the
/// recording says it at length; here it is one sentence and what helps.
private struct SoundNote: View {
    var state: AppState
    let window: WindowModel
    /// The list lies under it.
    let isOnGlass: Bool
    let group: Namespace.ID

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
        .modifier(NoteShape(name: "Sound", isOnGlass: isOnGlass, group: group))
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
        // The Mac makes a popover of glass.
        .environment(\.pillsLieFlat, true)
        .tint(Bauspiel.Palette.ink)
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
                    .hidden()
            }
    }
}

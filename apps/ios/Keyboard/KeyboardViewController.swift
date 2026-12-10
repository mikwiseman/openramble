import OpenRambleKit
import SwiftUI
import UIKit

/// The dictation keyboard: the red record block and the word "speak", recent
/// takes and snippets above, soft keys below, on the page colour.
///
/// The block listens where the person is typing. Hold it and speak, and the
/// words land at the cursor when it is let go; or press it once, speak, and
/// press it again. While it listens the words stand beside it as they are
/// heard (`InPlaceDictation`). Where the keyboard cannot listen, the block
/// opens OpenRamble to listen there, and the words are put in when the person
/// comes back. Recent takes and voice snippets go in with one press.
@MainActor
@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {
    private let state = KeyboardState()
    private let dictation = InPlaceDictation()
    private var press = PressRule()
    /// Counts the times the keyboard went away, so words written after it
    /// left are not put into whatever field came next.
    private var visit = 0
    /// Where the cursor is: this showing of the keyboard, in this field.
    private var place: Place { Place(visit: visit, field: textDocumentProxy.documentIdentifier) }
    private var hostingController: UIHostingController<KeyboardBarView>?
    private var backspaceTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()

        dictation.onLost = { [weak self] in self?.finishTake() }
        let rootView = KeyboardBarView(
            state: state,
            dictation: dictation,
            onBlockPress: { [weak self] down in self?.blockPressed(down) },
            onBlockActivate: { [weak self] in self?.blockActivated() },
            onInsert: { [weak self] text in self?.insert(text) },
            onUndo: { [weak self] in self?.undoLastInsertion() },
            onSpace: { [weak self] in self?.type(" ") },
            onReturn: { [weak self] in self?.type("\n") },
            onBackspaceTap: { [weak self] in self?.deleteBackward() },
            onBackspacePressChanged: { [weak self] pressing in self?.setBackspaceRepeating(pressing) },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() }
        )

        let host = UIHostingController(rootView: rootView)
        host.view.backgroundColor = Bauspiel.UIPalette.page
        host.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let heightConstraint = host.view.heightAnchor.constraint(equalToConstant: 214)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            heightConstraint,
        ])
        hostingController = host
        refreshBridgeState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshBridgeState()
        if hasFullAccess { dictation.arrive(in: view) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setBackspaceRepeating(false)
        visit += 1
        press = PressRule()
        state.inserted = nil
        Task { [dictation] in await dictation.leave() }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        state.showsGlobe = needsInputModeSwitchKey
    }

    private func refreshBridgeState() {
        state.showsGlobe = needsInputModeSwitchKey
        state.hasFullAccess = hasFullAccess
        guard hasFullAccess else { return }
        KeyboardBridge.noteKeyboardArrived()
        refreshTakes()
        if let pending = KeyboardBridge.consumePendingInsertion() {
            insert(pending)
            say(String(localized: "Your words are in."))
        }
    }

    private func refreshTakes() {
        let snapshot = KeyboardBridge.loadSnapshot()
        // Takes spoken here that the app has not filed yet come first.
        let here = (KeyboardTakes.folder().map { KeyboardTakes.waiting(in: $0) } ?? [])
            .reversed()
            .compactMap(\.note)
            .filter { !$0.text.isEmpty }
            .map { KeyboardBridge.RecentTake(id: $0.id, text: $0.text, recordedAt: $0.recordedAt) }
        state.recentTakes = here + snapshot.recentTakes
        state.snippets = snapshot.snippets
    }

    // MARK: - The red block

    private var standing: PressRule.Standing {
        switch dictation.phase {
        case .idle: .idle
        case .starting, .listening: .listening
        case .writing: .writing
        }
    }

    /// The block went down, or came up.
    private func blockPressed(_ down: Bool) {
        carryOut(down ? press.down(while: standing, at: .now) : press.up(at: .now))
    }

    /// VoiceOver's press has no length: it starts a take, or ends one.
    private func blockActivated() {
        switch standing {
        case .idle: carryOut(.start)
        case .listening: carryOut(.finish)
        case .writing: break
        }
    }

    private func carryOut(_ order: PressRule.Order?) {
        switch order {
        case .start: startTake()
        case .finish: finishTake()
        case nil: break
        }
    }

    private func startTake() {
        guard hasFullAccess else {
            openMainAppForDictation()
            return
        }
        state.statusBanner = nil
        Task { [weak self] in
            guard let self else { return }
            if await dictation.start() { return }
            openMainAppForDictation()
        }
    }

    private func finishTake() {
        let place = place
        Task { [weak self] in
            guard let self else { return }
            switch await dictation.finish() {
            case let .words(text):
                if place == self.place {
                    insert(text)
                } else if place.visit == visit {
                    say(String(localized: "The field changed. Your words are above."))
                }
            case let .nothing(sentence):
                if let sentence { say(sentence) }
            }
            refreshTakes()
        }
    }

    private func insert(_ text: String) {
        guard !text.isEmpty else { return }
        let prefix: String
        if let before = textDocumentProxy.documentContextBeforeInput,
           let last = before.last,
           !last.isWhitespace,
           !text.hasPrefix(" "),
           !text.hasPrefix("\n") {
            prefix = " "
        } else {
            prefix = ""
        }
        let payload = prefix + text
        textDocumentProxy.insertText(payload)
        state.inserted = Insertion(text: payload, field: textDocumentProxy.documentIdentifier)
    }

    /// A key of the keyboard's own. After it, the last words are no longer
    /// the last thing put in, and the undo key goes.
    private func type(_ text: String) {
        state.inserted = nil
        textDocumentProxy.insertText(text)
    }

    private func deleteBackward() {
        state.inserted = nil
        textDocumentProxy.deleteBackward()
    }

    /// Says one sentence beside the block, for a moment.
    private func say(_ sentence: String) {
        state.statusBanner = sentence
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            if self?.state.statusBanner == sentence {
                self?.state.statusBanner = nil
            }
        }
    }

    private func undoLastInsertion() {
        guard let inserted = state.inserted else { return }
        state.inserted = nil
        state.statusBanner = nil
        guard inserted.stands(
            in: textDocumentProxy.documentIdentifier, before: textDocumentProxy.documentContextBeforeInput
        ) else { return }
        for _ in 0..<inserted.text.count {
            textDocumentProxy.deleteBackward()
        }
    }

    private func setBackspaceRepeating(_ pressing: Bool) {
        backspaceTimer?.invalidate()
        backspaceTimer = nil
        guard pressing else { return }
        backspaceTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.deleteBackward()
            }
        }
    }

    /// Listens in OpenRamble itself, where the keyboard cannot.
    private func openMainAppForDictation() {
        guard hasFullAccess else {
            state.statusBanner = String(localized: "Turn on Allow Full Access in Settings, Keyboards.")
            return
        }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(KeyboardBridge.keyboardDictateURL, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
    }

    private struct Place: Equatable {
        let visit: Int
        let field: UUID
    }
}

@MainActor
@Observable
private final class KeyboardState {
    enum StripMode: String, CaseIterable {
        case recent
        case snippets
    }

    var stripMode: StripMode = .recent
    var recentTakes: [KeyboardBridge.RecentTake] = []
    var snippets: [KeyboardBridge.Snippet] = []
    var hasFullAccess = false
    var showsGlobe = true
    var inserted: Insertion?
    var statusBanner: String?
}

private struct KeyboardBarView: View {
    @Bindable var state: KeyboardState
    let dictation: InPlaceDictation
    let onBlockPress: (Bool) -> Void
    let onBlockActivate: () -> Void
    let onInsert: (String) -> Void
    let onUndo: () -> Void
    let onSpace: () -> Void
    let onReturn: () -> Void
    let onBackspaceTap: () -> Void
    let onBackspacePressChanged: (Bool) -> Void
    let onNextKeyboard: () -> Void

    /// The block's own width and the room beside it: the one measure the
    /// strip above the block shares with it, so the signs stand over the block.
    private static let beside: CGFloat = 200
    /// The red block with its rim, and the space between it and its sign.
    private static let block = Bauspiel.Size.record + Bauspiel.Size.recordRim
    private static let gap: CGFloat = 8

    var body: some View {
        let phase = dictation.phase
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(spacing: Self.gap) {
                    sign
                        .frame(width: Bauspiel.Size.record, height: Bauspiel.Size.target)
                    RecordBlock(recording: phase == .listening, action: {}, onPress: onBlockPress)
                        .accessibilityLabel(phase == .listening ? "Stop" : "Speak with OpenRamble")
                        .accessibilityHint(
                            phase == .listening
                                ? "Stops listening and writes your words here."
                                : "Hold to speak and let go, or press once to start and again to stop."
                        )
                        .accessibilityAction { onBlockActivate() }
                }
                beside
                    .frame(maxWidth: Self.beside, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            // The chips rest over the block and give their place to the
            // skyline and the words while a take is heard.
            .overlay(alignment: .top) {
                if phase == .idle {
                    topStrip
                        .frame(height: Bauspiel.Size.target)
                        .transition(.opacity)
                }
            }

            utilityRow
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .background(Bauspiel.Palette.page)
        .animation(.linear(duration: Bauspiel.Motion.Seconds.crossFade), value: phase)
        .sensoryFeedback(trigger: phase == .listening) { _, listening in
            listening ? .start : .stop
        }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
    }

    /// What stands over the block while it works: the skyline the voice
    /// builds, soft until the microphone is open, then the dots while the
    /// last words are written.
    @ViewBuilder private var sign: some View {
        switch dictation.phase {
        case .idle:
            Color.clear
        case .starting, .listening:
            LiveSkyline(levels: dictation.levels, live: dictation.phase == .listening, unit: 10)
                .transition(.opacity)
        case .writing:
            WritingDots(dot: 6)
                .accessibilityElement()
                .accessibilityLabel("Writing your words")
                .transition(.opacity)
        }
    }

    /// Beside the block: what it does, a sentence when there is one to say,
    /// and the words of the take while it is heard, which have the height of
    /// the block and of the sign over it.
    @ViewBuilder private var beside: some View {
        if let banner = state.statusBanner {
            note(banner, in: Bauspiel.Palette.ink)
        } else if !state.hasFullAccess {
            note(String(localized: "Allow Full Access in Settings, Keyboards, to speak here."), in: Bauspiel.Palette.grey)
        } else if dictation.phase == .idle {
            Text("speak")
                .typeset(Bauspiel.Typography.heading)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityHidden(true)
                .frame(height: Self.block)
        } else {
            LiveWords(live: dictation.live, room: Bauspiel.Size.target + Self.gap + Self.block)
        }
    }

    private func note(_ sentence: String, in color: Color) -> some View {
        Text(sentence)
            .typeset(Bauspiel.Typography.note)
            .foregroundStyle(color)
            .lineLimit(3)
            .frame(height: Self.block)
    }

    private var topStrip: some View {
        HStack(spacing: 4) {
            if !state.snippets.isEmpty {
                Button {
                    state.stripMode = state.stripMode == .recent ? .snippets : .recent
                } label: {
                    Image(state.stripMode == .recent ? "ic-snippets" : "ic-history")
                        .resizable()
                        .frame(width: Bauspiel.Size.icon, height: Bauspiel.Size.icon)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
                        .background(Bauspiel.Palette.soft, in: block)
                        .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.stripMode == .recent ? "Show voice snippets" : "Show recent takes")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if state.stripMode == .recent {
                        if state.recentTakes.isEmpty {
                            Text("Your recent takes appear here, one press to insert.")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                                .padding(.horizontal, 8)
                        } else {
                            ForEach(state.recentTakes) { take in
                                chip(preview(take.text)) { onInsert(take.text) }
                            }
                        }
                    } else {
                        ForEach(state.snippets) { snippet in
                            chip(snippet.trigger) { onInsert(snippet.expansion) }
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
            // The system softens what scrolls under a keyboard's upper edge,
            // which here is the chips themselves.
            .scrollEdgeEffectHidden()
        }
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: Bauspiel.Size.iconBlock)
                .background(Bauspiel.Palette.soft, in: block)
                .frame(height: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var utilityRow: some View {
        HStack(spacing: 6) {
            if state.showsGlobe {
                key(width: 46, label: "Next keyboard", action: onNextKeyboard) {
                    Image(systemName: "globe")
                }
            }
            if state.inserted != nil {
                key(label: "Undo", action: onUndo) {
                    Text("undo")
                        .typeset(Bauspiel.Typography.labelCompact)
                        .padding(.horizontal, 12)
                }
            }
            key(width: nil, label: "Space", action: onSpace) {
                Text("space")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .frame(maxWidth: .infinity)
            }
            key(width: 54, label: "Return", action: onReturn) {
                Image(systemName: "return")
            }
            Button(action: onBackspaceTap) {
                keyFace(width: 48) { Image(systemName: "delete.left") }
            }
            .buttonStyle(.plain)
            .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                onBackspacePressChanged(pressing)
            }, perform: {})
            .accessibilityLabel("Delete")
        }
    }

    private func key(
        width: CGFloat? = nil, label: LocalizedStringKey, action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        Button(action: action) {
            keyFace(width: width, content: content)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// A soft key: no glass, no shadow, the word in ink.
    private func keyFace(width: CGFloat?, @ViewBuilder content: () -> some View) -> some View {
        content()
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(height: Bauspiel.Size.control)
            .background(Bauspiel.Palette.soft, in: block)
            .contentShape(block)
    }

    private var block: RoundedRectangle {
        RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
    }

    private func preview(_ text: String) -> String {
        let single = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard single.count > 34 else { return single }
        return String(single.prefix(33)) + "…"
    }
}

/// The take's words beside the block, as they are heard: settled in ink, the
/// ones still being heard in grey. They are read from the top, as a page is.
/// Once they fill their room the newest stay in view and the oldest lines
/// leave at the top.
private struct LiveWords: View {
    let live: LiveWriting?
    /// The height the words have.
    let room: CGFloat
    @State private var height: CGFloat = 0

    var body: some View {
        let overflows = height > room
        Text(LivePage.words(settled: live?.settled ?? "", tentative: live?.tentative ?? ""))
            .typeset(Bauspiel.Typography.wordsSmall)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .frame(height: room, alignment: overflows ? .bottom : .top)
            .clipped()
            .mask {
                // Lines on their way out fade; a text that fits is left whole.
                LinearGradient(
                    stops: [
                        .init(color: overflows ? .clear : .black, location: 0),
                        .init(color: .black, location: 0.25),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
    }
}

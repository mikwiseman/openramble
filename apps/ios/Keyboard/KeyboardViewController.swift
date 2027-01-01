import DictationCore
import OpenRambleKit
import SwiftUI
import UIKit

/// The dictation keyboard: the Speak key in the middle, return on its left and
/// delete on its right, recent takes and snippets above, on the page colour.
///
/// The block listens where the person is typing. Hold it and speak, and the
/// words land at the cursor when it is let go; or press it once, speak, and
/// press it again. The words stand in the field as they are heard, marked as
/// the system marks words still being written (`setMarkedText`), and become
/// ordinary text when the take ends (`InPlaceDictation`). Right after a take,
/// delete takes the whole take back. A mic press never switches apps.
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
    private var place: Place { Place(visit: visit, field: TypingField.name(of: textDocumentProxy)) }
    /// The take whose words stand in the field while they are heard.
    private var composing: Composing?
    private var hostingController: UIHostingController<KeyboardBarView>?
    private var backspaceTimer: Timer?
    /// Delete was held and has deleted: letting go is not one more press.
    private var heldDelete = false
    /// The recent takes the row has not come to yet.
    private var olderTakes = RecentRow()

    override func viewDidLoad() {
        super.viewDidLoad()
        // The Speak key takes the place of iOS's own microphone key.
        hasDictationKey = true

        dictation.onLost = { [weak self] in self?.finishTake() }
        dictation.onUnplaced = { [weak self] text, id in self?.offerUnplaced(text, of: id) }
        let rootView = KeyboardBarView(
            state: state,
            dictation: dictation,
            onBlockPress: { [weak self] down in self?.blockPressed(down) },
            onBlockActivate: { [weak self] in self?.blockActivated() },
            onUnlockedTake: { [weak self] in self?.startTake(allowAllVoices: true) },
            onWords: { [weak self] words in self?.show(words) },
            onInsert: { [weak self] text, take in self?.insert(text, of: take) },
            onLastTake: { [weak self] in self?.showOlderTakes() },
            onReturn: { [weak self] in self?.type("\n") },
            onBackspaceTap: { [weak self] in self?.backspace() },
            onBackspacePressChanged: { [weak self] pressing in self?.setBackspaceRepeating(pressing) },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() },
            onCycleToneProfile: { [weak self] in self?.cycleToneProfile() }
        )

        let host = UIHostingController(rootView: rootView)
        host.view.backgroundColor = Bauspiel.UIPalette.page
        host.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let heightConstraint = host.view.heightAnchor.constraint(equalToConstant: KeyboardBarView.height)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            heightConstraint,
        ])
        hostingController = host
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Only what the first picture shows. The rest waits for it.
        refreshBridgeState()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard hasFullAccess else { return }
        dictation.getReady()
        KeyboardBridge.noteKeyboardArrived()
        // During preloading the proxy has no document identifier yet. Wait for
        // the host field before claiming the one-shot handoff or recording undo.
        guard composing == nil, dictation.phase == .idle,
              let pending = KeyboardBridge.claimPendingInsertion() else { return }
        if let field = pending.field, field == place.field {
            insert(pending.text)
            say(String(localized: "Inserted."))
        } else {
            // A different host, a replaced document or an older unbound
            // handoff needs an explicit tap. Never preview private words.
            state.statusBanner = nil
            state.offer = pending
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setBackspaceRepeating(false)
        // Words still being heard are taken out of the field; the take is
        // kept and offered above the block next time.
        clearMarkedWords()
        composing = nil
        visit += 1
        press = PressRule()
        state.inserted = nil
        state.offer = nil
        state.confirmWithoutLock = false
        dictation.leave()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        dictation.handleMemoryWarning()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        // Even a brief trip to another field ends our ownership of the
        // marked text. The old field can have a new composition on return.
        if let take = composing, take.place != place { composing?.moved = true }
        if state.confirmWithoutLock, confirmationField != place.field { state.confirmWithoutLock = false }
        // Returning to a matching suffix does not restore whole-take undo.
        if let last = state.inserted, last.field != place.field { state.inserted = nil }
        state.showsGlobe = needsInputModeSwitchKey
    }

    private func refreshBridgeState() {
        state.showsGlobe = needsInputModeSwitchKey
        state.hasFullAccess = hasFullAccess
        guard hasFullAccess else {
            overrideUserInterfaceStyle = .unspecified
            return
        }
        let models = InPlaceDictation.models()
        state.hasVoice = !models.isEmpty
        let savedStyle = KeyboardBridge.loadToneProfile().flatMap(ToneProfile.init(rawValue:))
        if let savedStyle, KeyboardState.quickStyles.contains(savedStyle) {
            state.toneProfile = savedStyle
        }
        dictation.setToneProfile(state.toneProfile)
        dictation.arrive(in: view, models: models)
        refreshTakes()
    }

    private func cycleToneProfile() {
        let styles = KeyboardState.quickStyles
        let currentIndex = styles.firstIndex(of: state.toneProfile) ?? 0
        let next = styles[(currentIndex + 1) % styles.count]
        state.toneProfile = next
        dictation.setToneProfile(next)
        if hasFullAccess {
            KeyboardBridge.saveToneProfile(next.rawValue)
        }
    }

    private func refreshTakes() {
        let snapshot = KeyboardBridge.loadSnapshot()
        switch RambleAppearance(rawValue: snapshot.appearance ?? "") ?? .system {
        case .light: overrideUserInterfaceStyle = .light
        case .dark: overrideUserInterfaceStyle = .dark
        case .system: overrideUserInterfaceStyle = .unspecified
        }
        let allowRecent = snapshot.showsRecentTakes == true
        state.showsRecentTakes = allowRecent
        if allowRecent {
            // Takes spoken here that the app has not filed yet come first.
            olderTakes = RecentRow(notes: KeyboardTakes.folder().map { KeyboardTakes.notes(in: $0) } ?? [], filed: snapshot.recentTakes)
            state.recentTakes = olderTakes.next()
        } else {
            olderTakes = RecentRow()
            state.recentTakes = []
            state.stripMode = .snippets
        }
        state.snippets = snapshot.snippets
        if state.snippets.isEmpty && allowRecent { state.stripMode = .recent }
    }

    /// The row came to the last take that was read.
    private func showOlderTakes() {
        let older = olderTakes.next()
        if !older.isEmpty { state.recentTakes += older }
    }

    // MARK: - The Speak key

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

    private var confirmationField: UUID?

    private func startTake(allowAllVoices: Bool = false) {
        guard composing == nil, dictation.phase == .idle else { return }
        let confirmed = allowAllVoices && state.confirmWithoutLock && confirmationField == place.field
        state.statusBanner = nil
        state.confirmWithoutLock = false
        state.hasFullAccess = hasFullAccess
        // Not what was found when the keyboard came up: the app may have
        // installed or removed a model since.
        let models = hasFullAccess ? InPlaceDictation.models() : []
        state.hasVoice = !models.isEmpty
        let route = KeyboardStart(
            fullAccess: state.hasFullAccess, model: state.hasVoice,
            locked: hasFullAccess ? KeyboardBridge.loadSnapshot().requiresHostDictation : nil
        )
        switch route {
        case .needsAccess, .needsModel: return
        case .confirmWithoutLock where !confirmed:
            confirmationField = place.field
            state.confirmWithoutLock = true
            return
        case .confirmWithoutLock, .inPlace: break
        }
        state.offer = nil
        state.inserted = nil
        let target = place
        let take = Composing(spacing: cursorSpacing(), place: target)
        guard target == place else { return }
        composing = take
        Task { [weak self] in
            guard let self, composing?.id == take.id else { return }
            if await dictation.start(with: models) { return }
            guard let current = composing, current.id == take.id else { return }
            composing = nil
            guard !current.moved, current.place == place else { return }
            if let problem = dictation.startProblem { say(problem) }
        }
    }

    private func finishTake() {
        // A microphone interruption and a finger lifting can end the same
        // take. Claim it once, before either asynchronous call can yield.
        guard let take = composing, !take.finishing else { return }
        composing?.finishing = true
        let stoppedHere = take.place == place
        Task { [weak self] in
            guard let self, composing?.id == take.id else { return }
            let result = await dictation.finish()
            guard let current = composing, current.id == take.id else {
                if case let .words(text, id) = result { offerUnplaced(text, of: id) }
                return
            }
            switch result {
            case let .words(text, id):
                if stoppedHere && !current.moved && take.place == place {
                    land(text)
                    markLanded(id)
                } else if take.place.visit == visit {
                    clearMarkedWords()
                    state.statusBanner = nil
                    state.offer = KeyboardBridge.PendingInsertion(text: text, take: id)
                } else {
                    clearMarkedWords()
                    offerUnplaced(text, of: id)
                }
            case let .nothing(sentence):
                clearMarkedWords()
                if let sentence { say(sentence) }
            }
            composing = nil
            refreshTakes()
        }
    }

    /// Words that finished after the keyboard left wait until it comes back,
    /// or appear above the block if it is already open again.
    private func offerUnplaced(_ text: String, of id: UUID) {
        if !dictation.isAway, composing == nil, dictation.phase == .idle {
            state.statusBanner = nil
            state.offer = KeyboardBridge.PendingInsertion(text: text, take: id)
            refreshTakes()
        } else {
            KeyboardBridge.writePendingInsertion(text, take: id)
        }
    }

    private var secureField: Bool {
        let proxy = textDocumentProxy
        let content = proxy.textContentType ?? nil
        return proxy.isSecureTextEntry == true || content == .password || content == .newPassword
    }

    /// Read the edges together, before marked text can change either of them.
    private func cursorSpacing() -> Spacing {
        let proxy = textDocumentProxy
        let content = proxy.textContentType ?? nil
        guard !secureField, proxy.keyboardType != .URL, proxy.keyboardType != .emailAddress,
              content != .URL, content != .emailAddress else {
            return Spacing(before: nil, after: nil)
        }
        return Spacing(before: proxy.documentContextBeforeInput, after: proxy.documentContextAfterInput?.first)
    }

    /// The words of the take being heard, as they stand so far.
    private func show(_ words: String) {
        guard !words.isEmpty, var composing, !composing.moved, composing.place == place else { return }
        let text = composing.spacing.joined(words)
        textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        composing.marked = true
        self.composing = composing
    }

    /// The take's last words, for keeps.
    private func land(_ words: String) {
        guard let spacing = composing?.spacing else { return }
        let text = spacing.joined(words)
        guard !text.isEmpty else { return }
        let field = place.field
        if composing?.marked == true {
            textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
            textDocumentProxy.unmarkText()
        } else {
            textDocumentProxy.insertText(text)
        }
        composing = nil
        state.inserted = secureField ? nil : field.map { Insertion(text: text, field: $0) }
    }

    /// Takes the words still being heard out of the field.
    private func clearMarkedWords() {
        // Marked text in a different document belongs to that document.
        guard composing?.marked == true, composing?.moved == false, composing?.place == place else { return }
        textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        textDocumentProxy.unmarkText()
        composing = nil
    }

    /// A recent take or a snippet, or words brought back from the app.
    private func insert(_ text: String, of take: UUID? = nil) {
        let target = place
        let payload = cursorSpacing().joined(text)
        guard !payload.isEmpty, target == place else { return }
        state.offer = nil
        textDocumentProxy.insertText(payload)
        if let take { markLanded(take) }
        state.inserted = secureField ? nil : target.field.map { Insertion(text: payload, field: $0) }
    }

    /// Words that never got this far are shown by the app.
    private func markLanded(_ take: UUID) {
        if let folder = KeyboardTakes.folder() { KeyboardTakes.markLanded(take, in: folder) }
    }

    /// A key of the keyboard's own. After it, the last words are no longer
    /// the last thing put in, and delete is delete again.
    private func type(_ text: String) {
        state.inserted = nil
        textDocumentProxy.insertText(text)
    }

    /// Right after a take, delete takes the whole take back; otherwise, and
    /// once anything else was typed or the cursor moved, one character.
    private func backspace() {
        if heldDelete {
            heldDelete = false
            return
        }
        if let inserted = state.inserted, !secureField, let field = place.field,
           inserted.stands(in: field, before: textDocumentProxy.documentContextBeforeInput) {
            state.inserted = nil
            state.statusBanner = nil
            for _ in 0..<inserted.text.count {
                textDocumentProxy.deleteBackward()
            }
            return
        }
        deleteBackward()
    }

    private func deleteBackward() {
        state.inserted = nil
        textDocumentProxy.deleteBackward()
    }

    /// Says one sentence above the block, for as long as it takes to read it:
    /// two or three words a second, and what is wrong is often two sentences.
    private func say(_ sentence: String) {
        state.statusBanner = sentence
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(2.2, Double(sentence.count) / 14)))
            if self?.state.statusBanner == sentence {
                self?.state.statusBanner = nil
            }
        }
    }

    /// Holding delete goes on deleting, after the pause every keyboard waits.
    /// Before it a press is a tap, and a tap deletes once.
    private func setBackspaceRepeating(_ pressing: Bool) {
        backspaceTimer?.invalidate()
        backspaceTimer = nil
        guard pressing else { return }
        heldDelete = false
        let timer = Timer(fire: .now + 0.4, interval: 0.085, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.backspaceTimer != nil else { return }
                self.heldDelete = true
                self.deleteBackward()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        backspaceTimer = timer
    }

    private struct Place: Equatable {
        let visit: Int
        /// None while the system has no name for the field.
        let field: UUID?
    }

    /// A take whose words go into the field as they are heard.
    private struct Composing {
        let id = UUID()
        var finishing = false
        var moved = false
        let spacing: Spacing
        let place: Place
        /// Whether its words stand in the field yet.
        var marked = false
    }
}

@MainActor
@Observable
private final class KeyboardState {
    enum StripMode: String, CaseIterable {
        case recent
        case snippets
    }

    static let quickStyles: [ToneProfile] = [.casual, .prose, .literal]

    var stripMode: StripMode = .snippets
    var toneProfile: ToneProfile = .prose
    var showsRecentTakes = false
    var recentTakes: [KeyboardBridge.RecentTake] = []
    var snippets: [KeyboardBridge.Snippet] = []
    var hasFullAccess = false
    var hasVoice = true
    var showsGlobe = true
    var inserted: Insertion?
    var offer: KeyboardBridge.PendingInsertion?
    var statusBanner: String?
    var confirmWithoutLock = false
}

private struct KeyboardBarView: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @Bindable var state: KeyboardState
    let dictation: InPlaceDictation
    @State private var reeds = ReedMotion(size: .capsule, seed: 3)
    let onBlockPress: (Bool) -> Void
    let onBlockActivate: () -> Void
    let onUnlockedTake: () -> Void
    let onWords: (String) -> Void
    let onInsert: (String, UUID?) -> Void
    let onLastTake: () -> Void
    let onReturn: () -> Void
    let onBackspaceTap: () -> Void
    let onBackspacePressChanged: (Bool) -> Void
    let onNextKeyboard: () -> Void
    let onCycleToneProfile: () -> Void

    /// Keep a full-height touch target even when the key label is short.
    private static let keyHeight = Bauspiel.Size.record
    private static let gap: CGFloat = 8
    private static let padding: CGFloat = 8
    /// The keyboard: the strip, the block under it, and air at the foot.
    static let height = padding + Bauspiel.Size.target + gap + keyHeight + 2 * padding

    var body: some View {
        let phase = dictation.phase
        VStack(spacing: 0) {
            // The chips, or a sentence, rest over the block and give their
            // place to the skyline while a take is heard.
            ZStack {
                sign
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if phase == .idle {
                    strip
                        .transition(.opacity)
                }
            }
            .frame(height: Bauspiel.Size.target)
            // The strip cannot grow, so its words stop growing where they
            // would lose their end.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .onChange(of: news) { _, news in
                guard let news else { return }
                var speech = AttributedString(news)
                speech.accessibilitySpeechAnnouncementPriority = .high
                AccessibilityNotification.Announcement(speech).post()
            }
            .padding(.bottom, Self.gap)

            GeometryReader { bounds in
                // Leave room for two 44 pt keys and their gap on either side.
                // Keep the red disc centered even with the globe key visible.
                let available = bounds.size.width
                let reserved = 2 * (2 * Bauspiel.Size.target + 2 * Self.gap)
                let cap: CGFloat = 104
                let ratio: CGFloat = available >= 560 ? 0.46 : 0.44
                let width = max(Bauspiel.Size.target, min(available * ratio, available - reserved, cap))
                HStack(spacing: Self.gap) {
                    side(HStack(spacing: Self.gap) {
                        if state.showsGlobe { globeKey }
                        returnKey
                    })
                    speakKey(width: width)
                    side(deleteKey)
                }
                .frame(height: Self.keyHeight)
            }
            .frame(height: Self.keyHeight)
        }
        .padding(.horizontal, Self.padding)
        .padding(.top, Self.padding)
        .padding(.bottom, 2 * Self.padding)
        .background { NeutralSurface() }
        .animation(still ? nil : .easeOut(duration: Bauspiel.Motion.Seconds.crossFade), value: phase)
        .sensoryFeedback(trigger: phase == .listening) { _, listening in
            listening ? .start : .stop
        }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
        // The words go into the field as they are heard.
        .onChange(of: dictation.live?.text ?? "") { _, words in onWords(words) }
    }

    /// What VoiceOver says when it comes over the block, or into the field:
    /// never while the microphone is open.
    private var news: String? {
        guard dictation.phase == .idle else { return nil }
        if let banner = state.statusBanner { return banner }
        if state.confirmWithoutLock { return String(localized: "Dictate once without Voice Lock") }
        if state.offer != nil { return String(localized: "Insert dictation") }
        return state.inserted == nil ? nil : String(localized: "Inserted.")
    }

    /// Keep the same button through the press so lifting a held key still
    /// reaches the gesture rule if the microphone opened in the meantime.
    private func speakKey(width: CGFloat) -> some View {
        let active = dictation.phase == .starting || dictation.phase == .listening
        let busy = dictation.phase == .writing
        return Button(action: {}) {
            RecordDisc(active: active, diameter: min(width, 62))
                .opacity(busy ? 0.4 : 1)
                .overlay { if busy { ProgressView() } }
                .frame(width: width, height: Self.keyHeight)
                .contentShape(.rect)
        }
        .buttonStyle(CapturePress(onPress: onBlockPress))
        .disabled(busy)
        .accessibilityLabel(active ? "Finish" : "Dictate with Ramble")
        .accessibilityHint(active
            ? "Stops listening and writes your words here."
            : "Hold to speak and let go, or press once to start and again to stop.")
        .accessibilityAction { onBlockActivate() }
    }

    /// The reeds take the strip's place, red while the microphone is open, and
    /// lie down as a line while the words are written.
    @ViewBuilder private var sign: some View {
        if dictation.phase != .idle {
            HStack(spacing: 12) {
                ReedsView(
                    motion: reeds,
                    phase: dictation.phase == .writing ? .writing : .listening,
                    ink: dictation.phase == .listening ? Bauspiel.Palette.live : Bauspiel.Palette.ink
                ) { [dictation] in dictation.loudness }
                    .frame(width: 132, height: 36)
                if dictation.phase == .writing {
                    WritingStatus(title: String(localized: "Writing your words"))
                }
            }
            .transition(.opacity)
        }
    }

    /// Over the block: one sentence when there is one to say, otherwise the
    /// recent takes and snippets.
    @ViewBuilder private var strip: some View {
        if let banner = state.statusBanner {
            note(banner, in: Bauspiel.Palette.ink)
        } else if !state.hasFullAccess {
            note(String(localized: "Turn on Allow Full Access for Ramble in iOS Settings, under Keyboards."), in: Bauspiel.Palette.grey)
        } else if state.confirmWithoutLock {
            Button(action: onUnlockedTake) {
                Label("Dictate once without Voice Lock", systemImage: "lock.open")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .frame(minHeight: Bauspiel.Size.target)
                    .modifier(KeyboardKey())
            }
            .buttonStyle(.plain)
        } else if let offer = state.offer {
            chip(String(localized: "Insert dictation")) {
                guard state.offer == offer else { return }
                state.offer = nil
                guard (0...300).contains(Date.now.timeIntervalSince(offer.createdAt)) else { return }
                onInsert(offer.text, offer.take)
            }
        } else if !state.hasVoice {
            note(String(localized: "Open Ramble once to download the speech model."), in: Bauspiel.Palette.grey)
        } else {
            chips
        }
    }

    private func note(_ sentence: String, in color: Color) -> some View {
        Text(sentence)
            .typeset(Bauspiel.Typography.note)
            .foregroundStyle(color)
            .multilineTextAlignment(.center)
            // The extension fixes this strip at 44 pt. Let longer
            // instructions use both lines even at accessibility sizes.
            .lineLimit(2)
            .minimumScaleFactor(0.72)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 8)
    }

    private var chips: some View {
        let showingRecent = state.showsRecentTakes && state.stripMode == .recent
        return HStack(spacing: 4) {
            quickStylePill

            if state.showsRecentTakes && !state.snippets.isEmpty {
                Button {
                    state.stripMode = state.stripMode == .recent ? .snippets : .recent
                } label: {
                    Image(showingRecent ? "ic-snippets" : "ic-history")
                        .resizable()
                        .frame(width: Bauspiel.Size.icon, height: Bauspiel.Size.icon)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
                        .modifier(KeyboardKey())
                        .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showingRecent ? "Show voice snippets" : "Show recent dictations")
            }

            if showingRecent && state.recentTakes.isEmpty {
                note(String(localized: "Your recent dictations appear here, one press to insert."), in: Bauspiel.Palette.grey)
            } else if !showingRecent && state.snippets.isEmpty {
                note(String(localized: "Tap and talk"), in: Bauspiel.Palette.grey)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    // Only the chips in sight are made, each with its glass.
                    LazyHStack(spacing: 4) {
                        if showingRecent {
                            ForEach(state.recentTakes) { take in
                                // Not `onAppear`: a chip that stays in sight
                                // can become the last one again.
                                let isLast = take.id == state.recentTakes.last?.id
                                chip(ChipLine.of(take.text)) { onInsert(take.text, take.id) }
                                    .onChange(of: isLast, initial: true) { _, isLast in if isLast { onLastTake() } }
                            }
                        } else {
                            ForEach(state.snippets) { snippet in
                                chip(snippet.trigger) { onInsert(snippet.expansion, nil) }
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .scrollEdgeEffectHidden()
            }
        }
    }

    private var quickStylePill: some View {
        let title: String = switch state.toneProfile {
        case .casual: String(localized: "Casual")
        case .prose: String(localized: "Prose")
        case .literal: String(localized: "Literal")
        case .codeTerminal: String(localized: "Code")
        }
        return Button(action: onCycleToneProfile) {
            Text(title)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: Bauspiel.Size.iconBlock)
                .modifier(KeyboardKey())
                .frame(height: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Writing style: \(title)")
        .accessibilityHint("Changes the writing style.")
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 12)
                .frame(height: Bauspiel.Size.iconBlock)
                .modifier(KeyboardKey())
                .frame(height: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// A key beside the block, in the middle of its half, quiet while a take is heard.
    private func side(_ key: some View) -> some View {
        key
            .disabled(dictation.phase != .idle)
            .opacity(dictation.phase == .idle ? 1 : 0.35)
            .frame(maxWidth: .infinity)
    }

    private var globeKey: some View {
        Button(action: onNextKeyboard) {
            keyFace("ic-globe")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Next keyboard")
    }

    private var returnKey: some View {
        Button(action: onReturn) {
            keyFace("ic-return")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Return")
    }

    /// Delete, which right after a take shows that it takes the take back.
    private var deleteKey: some View {
        let undoes = state.inserted != nil
        return Button(action: onBackspaceTap) {
            keyFace(undoes ? "ic-undo" : "ic-backspace")
        }
        .buttonStyle(CapturePress(onPress: onBackspacePressChanged))
        .accessibilityLabel(undoes ? "Undo" : "Delete")
    }

    /// A quiet companion to the central record control.
    private func keyFace(_ icon: String) -> some View {
        Image(decorative: icon)
            .resizable()
            .flipsForRightToLeftLayoutDirection(icon != "ic-globe")
            .frame(width: 22, height: 22)
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(minWidth: Bauspiel.Size.target, maxWidth: 64, minHeight: Bauspiel.Size.controlWide)
            .modifier(KeyboardKey())
            .contentShape(block)
    }

    private var block: RoundedRectangle {
        RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
    }
}


/// The keys float over the same surface as the recorder, with a solid
/// alternative when the keyboard is used in high contrast.
private struct KeyboardKey: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *), !solid && contrast != .increased {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(Bauspiel.Palette.soft, in: Capsule())
                .overlay { Capsule().strokeBorder(Bauspiel.Palette.edge) }
        }
    }
}

import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// Ramble in one window: everything that was said on the left, on the Mac's own ground for a list,
/// and beside it the page that was chosen, from edge to edge. What is pressed floats over both.
struct RambleWindow: View {
    static let windowID = "ramble"

    /// It is open, and no other app is in front of it. A panel of Ramble may be.
    static var isInSight: Bool {
        NSApp?.isActive == true && NSApp.windows.contains {
            $0.isVisible && WindowRaiser.matches(windowIdentifier: $0.identifier?.rawValue, sceneID: windowID)
        }
    }

    var state: AppState
    @Bindable var window: WindowModel
    /// One player for everything, so only one voice is heard at a time. It is
    /// kept here and not watched: while it plays only its line is drawn again.
    /// A test brings one that makes no sound.
    @State var player = RecordingPlayer()
    @State private var filesAwaitingLanguage: [URL] = []
    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { place in
            let shape = WindowShape(width: place.size.width, isListHidden: window.isListHidden, page: window.page)
            let record = RecordPlaces(state: state, window: window, shape: shape, width: place.size.width)
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    if shape.isListBeside {
                        WindowSidebar(state: state, window: window, player: player)
                            .frame(width: WindowShape.listWidth)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    sheet(shape)
                        // The list and its shade cover it, so nothing on it can be pressed.
                        .accessibilityHidden(shape.showsList && shape.isNarrow)
                }

                if shape.showsList, shape.isNarrow { listOverThePage }
            }
            .environment(\.dockRoom, record.withDock.room)
            .overlayPreferenceValue(PageHasDock.self, alignment: .bottomLeading) { hasDock in
                // Without a stack of its own the fade would lie in the middle of the page.
                ZStack(alignment: .bottomLeading) {
                    if record.isThere {
                        // Under a dock the page does this itself, and so does one without paper.
                        ZStack {
                            if !hasDock, record.withoutDock.spot == .page, !window.page.showsTheDesk {
                                DockFade().transition(.opacity)
                            }
                        }
                        .animation(Bauspiel.Motion.quick, value: window.page.showsTheDesk)
                        pill(at: hasDock ? record.withDock : record.withoutDock)
                    }
                }
            }
            .environment(\.windowShape, shape)
            .animation(still ? nil : Bauspiel.Motion.move, value: shape)
            .onChange(of: shape.isNarrow) { window.isListHidden = nil }
            .onExitCommand {
                if shape.showsList, shape.isNarrow { window.putListAway() } else { window.escape() }
            }
        }
        .sheet(isPresented: $window.isVoiceControlPresented) {
            VoiceControlSheet(state: state, window: window).followingInterfaceLanguage()
        }
        .sheet(isPresented: $window.isWhatsNewPresented, onDismiss: {
            window.finishWhatsNewDismissal()
        }) {
            WhatsNewSheet(state: state, window: window).followingInterfaceLanguage()
        }
        .sheet(isPresented: Binding(
            get: { window.page == .game && state.isSystemAudioIntroPresented },
            set: { if !$0, state.isSystemAudioIntroPresented { state.dismissSystemAudioIntro() } }
        )) {
            GameSystemAudioQuestion(state: state).followingInterfaceLanguage()
        }
        .ignoresSafeArea()
        .frame(minWidth: 620, minHeight: 560)
        .tint(Bauspiel.Palette.ink)
        .modifier(WindowBar(window: window))
        .overlay { if isDropTargeted { ImportDropOverlay() } }
        .modifier(TakesFiles(
            state: state, window: window, awaitingLanguage: $filesAwaitingLanguage, isDropTargeted: $isDropTargeted
        ))
        .modifier(FollowsTheApp(state: state, window: window, player: player))
        // Wherever the keys go: in the list, and on the page when the list is
        // folded away.
        .onCommand(#selector(NSText.copy(_:)), perform: copying)
        // A field that is being written in has an Undo of its own.
        .onCommand(Selector(("undo:")), perform: state.justDeleted == nil ? nil : { window.putBackDeleted(in: state) })
        .followingInterfaceLanguage()
    }

    /// Without an action, Copy is grey in the menu.
    private var copying: (() -> Void)? {
        guard !state.coverHistoryText, !window.page.chosen.isEmpty else { return nil }
        return {
            // Nothing was said in what is chosen: the Mac's own answer to a key
            // that has nothing to do.
            guard state.copyItems(window.shownChoice(in: state), recordingTab: window.recordingTab) else { return NSSound.beep() }
            AccessibilityNotification.Announcement(L10n.tr("Copied")).post()
        }
    }

    /// Record floats over the list and the page. It is one view wherever it stands, and what
    /// changes is only where that is.
    private func pill(at place: RecordPlace) -> some View {
        RecordPill(state: state, window: window, spot: place.spot, hasScreenButton: place.hasScreenButton)
            .frame(width: place.size.width, height: place.size.height)
            .padding(.leading, place.leading)
            .padding(.bottom, place.foot)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .environment(\.pillsLieFlat, true)
            .animation(still ? nil : Bauspiel.Motion.move, value: place.spot)
            .animation(still ? nil : Bauspiel.Motion.move, value: place.hasScreenButton)
    }

    private func sheet(_ shape: WindowShape) -> some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .top) {
                // Without the list beside it the window's own buttons lie on
                // the sheet, and what scrolls goes away under them. The game
                // owns its top strip for the twelve reeds and Finish, and where the desk shines
                // through, a strip of paper would show: there the page fades its words itself.
                if !shape.isListBeside, window.page != .game, !window.page.showsTheDesk {
                    SheetFade(edge: .top, height: WindowSize.bar, closed: 0.6)
                }
            }
            .background { ground }
            // Only from one ground to the other. Nothing moves, so it is also for who wants it still.
            .animation(Bauspiel.Motion.quick, value: window.page.showsTheDesk)
            .overlay(alignment: .leading) {
                if shape.isListBeside { Bauspiel.Palette.hairline.frame(width: 1).allowsHitTesting(false) }
            }
            .clipped()
    }

    /// The paper fades over the ground that shows the desk, which is there for as long as it can be
    /// seen: two halves of them would let the desk itself through. The first run brings its own.
    private var ground: some View {
        ZStack {
            if window.page.showsTheDesk, window.page != .welcome {
                StageGround().transition(.asymmetric(
                    insertion: .identity,
                    removal: .opacity.animation(Bauspiel.Motion.quick.delay(Bauspiel.Motion.Seconds.quick))
                ))
            }
            Bauspiel.Palette.sheet.opacity(window.page.showsTheDesk ? 0 : 1).zIndex(1)
        }
    }

    @ViewBuilder
    private var page: some View {
        switch window.page {
        case .home: HomePage(state: state, window: window)
        case .dictionary: DictionaryPage(state: state, window: window)
        case .settings: SettingsPage(state: state, window: window)
        case .recordScreen: ScreenPage(state: state, window: window)
        case .teachVoice:
            VoicePage(state: state, window: window, leave: window.leave, openGame: {
                window.go(to: .game)
            }).onDisappear { state.forgetLesson() }
        case .game:
            if let game = state.game {
                GamePage(
                    game: game,
                    leave: window.leave,
                    shortcut: window.key,
                    isCaptureActive: { [state] in state.gameCaptureActive },
                    isSystemAudioIntroPresented: state.isSystemAudioIntroPresented
                )
                .onAppear { game.observeOutput(true) }
                .onDisappear { game.observeOutput(false) }
                .onChange(of: state.voiceLockEnabled) { _, enabled in
                    if game.round != .whisper { window.gameVoiceLockChanged(enabled) }
                }
            } else {
                Color.clear.onAppear(perform: window.leave)
            }
        case .numbers: NumbersPage(state: state, window: window)
        case .welcome: WelcomePage(state: state, window: window)
        case .said: said
        }
    }

    @ViewBuilder
    private var said: some View {
        // The page of a running recording covers its own words. Chosen with something else it isn't there.
        if state.coverHistoryText, state.liveRecording.map({ window.page.open != $0.id }) ?? true {
            CoveredPage(state: state)
        } else if let id = window.page.open {
            if state.liveRecording?.id == id {
                LivePage(state: state, window: window)
            } else if let recording = state.recordings.first(where: { $0.id == id }) {
                RecordedPage(state: state, window: window, recording: recording, player: player).id(id)
            } else if let entry = state.history.first(where: { $0.id == id }) {
                DictationPage(state: state, window: window, entry: entry, player: player).id(id)
            }
        } else {
            ChosenPage(state: state, window: window)
        }
    }

    /// In a narrow window the list lies over the page. A click beside it puts
    /// it away.
    private var listOverThePage: some View {
        ZStack(alignment: .leading) {
            // In the light the shade of the glass is enough, and more made the page a dirty grey.
            Color.black.opacity(scheme == .dark ? 0.12 : 0)
                .contentShape(.rect)
                .onTapGesture { window.isListHidden = nil }
                .accessibilityHidden(true)
            WindowSidebar(state: state, window: window, player: player)
                .frame(width: WindowShape.listWidth)
                .clipShape(.rect(cornerRadius: WindowSize.paneRadius, style: .continuous))
                // Beside the page its paper is white in the light. Here that made it a white card: over
                // something light the Mac makes its glass white by itself.
                .floats(
                    in: .rect(cornerRadius: WindowSize.paneRadius, style: .continuous),
                    paper: Bauspiel.Palette.ground.opacity(0.65)
                )
                .padding(WindowSize.paneInset)
                .transition(.move(edge: .leading))
        }
    }
}

/// Where Record goes, for a page with a dock and for one without. Only the page knows which it is.
@MainActor
private struct RecordPlaces {
    let isThere: Bool
    let withDock: RecordPlace
    let withoutDock: RecordPlace

    init(state: AppState, window: WindowModel, shape: WindowShape, width: CGFloat) {
        let isRunning = switch state.meetingState {
        case .recording, .paused, .stopping: true
        case .idle, .starting: false
        }
        let live = state.liveRecording?.id
        let isItsPage = live != nil && window.page.open == live
        let short = RecordPill.shortWidth
        func place(hasDock: Bool) -> RecordPlace {
            RecordPlace(
                in: width, shape: shape, short: short, screen: RecordPill.screenWidth,
                hasDock: hasDock, isRunning: isRunning, isItsPage: isItsPage
            )
        }
        isThere = window.page.hasRecordButton
        withDock = place(hasDock: true)
        withoutDock = place(hasDock: false)
    }
}

/// Asked once before the first recording with this Mac's sound when the game
/// is open and has no Record button to hang a popover on.
private struct GameSystemAudioQuestion: View {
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
            .padding(.top, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .calmSheet(width: 360)
    }
}

/// The strip at the top holds the window's three buttons and the one that hides
/// the list. It has no title and no ground of its own.
private struct WindowBar: ViewModifier {
    let window: WindowModel

    func body(content: Content) -> some View {
        strip(over: content.navigationTitle("Ramble"))
            .toolbarBackground(.hidden, for: .windowToolbar)
            .background(WindowFrameStyle())
            .onGeometryChange(for: Bool.self) { $0.size.width < WindowShape.narrow } action: { window.isNarrow = $0 }
    }

    /// macOS 26 lays glass under whatever stands in the strip, also under nothing. On the list, which
    /// is glass itself, the button lies flat, as in the Mac's own apps.
    private var isBare: Bool { window.page.isAlone || !(window.isListHidden ?? window.isNarrow) }

    @ViewBuilder
    private func strip(over page: some View) -> some View {
        if #available(macOS 26.0, *) {
            // Two items: glass that was hidden once would not come back to the same one.
            page.toolbar {
                if isBare { item.sharedBackgroundVisibility(.hidden) } else { item }
            }
        } else {
            page.toolbar { item }
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if window.page.isAlone {
                // An empty strip is lower, and the window's three buttons would jump when the
                // first run ends.
                Color.clear.frame(width: 28, height: 28)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                ListButton(turn: window.turnTheList)
            }
        }
    }
}

/// Hides the list and brings it back, always at the same place.
private struct ListButton: View {
    let turn: () -> Void

    var body: some View {
        let label = L10n.mac("Show or hide the list")
        Button(action: turn) {
            Image(systemName: "sidebar.leading")
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// What SwiftUI has no word for: the page reaches under the strip, and the window has no colour
/// of its own, so that the glass under the list shows what lies behind it.
private struct WindowFrameStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.isOpaque = false
            window.backgroundColor = .clear
        }
    }
}

/// Files that are dropped, chosen, or opened with Ramble.
private struct TakesFiles: ViewModifier {
    var state: AppState
    @Bindable var window: WindowModel
    @Binding var awaitingLanguage: [URL]
    @Binding var isDropTargeted: Bool

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $window.isChoosingFiles,
                allowedContentTypes: [.audio, .movie, .audiovisualContent],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case let .success(files): receive(files)
                case .failure: state.reportFilePickerFailure()
                }
            }
            .dropDestination(for: URL.self) { files, _ in
                let local = files.filter(\.isFileURL)
                guard !local.isEmpty else { return false }
                receive(local)
                return true
            } isTargeted: { isDropTargeted = $0 }
            .confirmationDialog(
                ImportLanguageQuestion.title(for: awaitingLanguage),
                isPresented: Binding(get: { !awaitingLanguage.isEmpty }, set: { if !$0 { awaitingLanguage = [] } }),
                titleVisibility: .visible
            ) {
                ForEach(ImportLanguageQuestion.answers(suggested: state.suggestedImportLanguage), id: \.self) { language in
                    Button(ImportLanguageQuestion.label(for: language)) {
                        state.importFiles(awaitingLanguage, language: language)
                        awaitingLanguage = []
                    }
                }
                Button(L10n.tr("Cancel"), role: .cancel) { awaitingLanguage = [] }
            } message: {
                Text(L10n.tr("Hebrew has a speech model of its own. Every other language is recognized without asking."))
            }
            .onAppear { receive(state.takePendingOpenedFiles()) }
            .onChange(of: state.pendingOpenedFiles) { receive(state.takePendingOpenedFiles()) }
    }

    private func receive(_ files: [URL]) {
        guard !files.isEmpty else { return }
        // More may come while the question stands.
        if state.importAsksForLanguage { awaitingLanguage += files } else { state.importFiles(files) }
    }
}

/// What happens in the app and concerns the page: a recording that starts is
/// shown, and one that ends opens.
private struct FollowsTheApp: ViewModifier {
    var state: AppState
    let window: WindowModel
    let player: RecordingPlayer

    func body(content: Content) -> some View {
        content
            .onAppear {
                state.pageInSight = { [weak window = window] in RambleWindow.isInSight ? window?.page : nil }
                state.reloadRecordings()
                window.search.find = { [state] in await state.searchHistory($0) }
                // Another page was asked for, or nothing was.
                if window.page == .home, let live = state.liveRecording { window.open(live.id) }
                carryOut()
                showFound()
            }
            .onDisappear {
                window.close()
                state.windowDidClose()
                // SwiftUI keeps the state of a closed window, and with it the
                // open recording, its film and the still picture of it.
                player.unload()
                state.isPlayingBack = false
                state.forgetHistorySearch()
            }
            .onReceive(player.$isPlaying) { state.isPlayingBack = $0 }
            // The library may lose its last recording or dictation while the list is hidden.
            .onChange(of: LibraryScope.canChoose(state.history, state.recordings), initial: true) { _, canChoose in
                if !canChoose { window.scope = .all }
            }
            // The search outlives the sidebar. A correction can change only a transcript.
            .onChange(of: state.history) { refreshSearch() }
            .onChange(of: state.recordings) { refreshSearch() }
            .onChange(of: state.loadedTranscripts) { refreshSearch() }
            .onChange(of: state.historyRequest) { carryOut() }
            .onChange(of: state.pendingSpotlightItemID) { showFound() }
            .onChange(of: state.liveRecording?.id) { _, id in
                if let id, window.page.yieldsToAStart { window.open(id) }
            }
            .onChange(of: state.lastFinishedRecordingID) { _, id in
                guard let id else { return }
                if !state.recordings.contains(where: { $0.id == id }) {
                    // It could not be filed, which was said. Its page goes.
                    window.forgetWhatIsGone(from: state, order: window.listContents(of: state.history, state.recordings).order)
                } else if window.page.yieldsToAnEnd {
                    window.open(id)
                }
            }
            .onChange(of: window.page.open) { _, id in if id != player.loadedID { player.pause() } }
            .onChange(of: state.coverHistoryText) { _, isCovered in
                guard isCovered else { return }
                window.search.query = ""
                player.pause()
            }
    }

    private func refreshSearch() {
        if !window.search.isBlank { window.search.lookAgain() }
    }

    private func carryOut() {
        switch state.takeHistoryRequest() {
        case .showLiveRecording: if let live = state.liveRecording { window.open(live.id) }
        case .search: window.openSearch()
        case .chooseFiles: window.isChoosingFiles = true
        case .flagPlayback:
            guard let id = window.page.open, player.loadedID == id, player.duration > 0,
                  state.recordings.contains(where: { $0.id == id })
            else { return state.sayNothingToFlag() }
            state.dropMomentFlag(at: player.currentTime, itemID: id)
        case nil: break
        }
    }

    private func showFound() {
        guard let id = state.takePendingSpotlightItemID() else { return }
        window.scope = .all
        window.search.query = ""
        let gone = ListIndex.gone(
            [id], dictations: state.history, recordings: state.recordings, live: state.liveRecording?.id
        )
        if gone.isEmpty { window.open(id) } else { state.sayGoneFromSpotlight(id) }
    }
}

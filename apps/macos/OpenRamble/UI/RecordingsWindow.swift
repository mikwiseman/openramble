import DictationAudio
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// History: every dictation and recording in a native sidebar on the left,
/// the one you chose on the page on the right.
struct RecordingsWindow: View {
    static let windowID = "recordings"

    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    /// Watched by the pages that show it and not here: a voice that plays must
    /// not go through the whole list.
    @State private var player = RecordingPlayer()
    @State private var dictationPlayer = HistoryAudioPlayer()
    @State private var selection = Set<UUID>()
    @State private var scope = LibraryScope.all
    /// While the person is still typing there is nothing to look for yet.
    @State private var search = RecallSearch(pause: .milliseconds(120))
    @State private var isSearchAsked = false
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var isChoosingFiles = false
    @State private var showsNumbers = false
    @State private var isDropTargeted = false
    @State private var copiedToolbarItem = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var filesAwaitingLanguage: [URL] = []

    private var isHistoryCovered: Bool {
        state.coverHistoryText
    }

    /// What the search found; `nil` while there is none.
    private var found: RecallResults? { search.results }

    /// The list, worked out when something it is made of changes and not every
    /// time the window is drawn.
    @State private var lists = LibraryLists()

    private var listed: LibraryLists.Made {
        lists.of(.init(
            dictations: state.history, recordings: state.recordings, scope: scope,
            exact: found.map { $0.exact.map(\.id) }, related: found?.related.map(\.id) ?? []
        ))
    }

    private var listedIDs: [UUID] { listed.ids }

    private var passages: [UUID: RecallPassage] {
        guard let found else { return [:] }
        return Dictionary((found.exact + found.related).map { ($0.id, $0.passage) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        let listed = listed
        NavigationSplitView(columnVisibility: $columns) {
            RecordingsList(
                state: state,
                selection: $selection,
                days: listed.days,
                similar: listed.similar,
                passages: passages,
                isTextCovered: isHistoryCovered,
                onRename: { id, title in state.renameRecording(id, title: title) },
                onDelete: deleteItems,
                onPlay: playSelection
            )
            // Another take in the library is looked through as well.
            .onChange(of: Library(
                latestTake: state.history.first?.id,
                takes: state.history.count,
                recordings: state.recordings.count
            )) { search.lookAgain() }
            .onChange(of: search.isBlank) { _, isBlank in
                if isBlank { state.forgetHistorySearch() }
            }
            .edgeBar(.bottom) {
                HStack {
                    Button { isChoosingFiles = true } label: { ToolIcon(symbol: "folder") }
                        .help(L10n.tr("Import audio or video…"))
                        .accessibilityLabel(L10n.tr("Import audio or video…"))
                    Spacer()
                    LibraryRecorder(state: state)
                    Spacer()
                    Button {
                        state.requestedSettingsPane = .general
                        openWindow(id: "settings")
                    } label: { ToolIcon(symbol: "gearshape") }
                        .help(L10n.tr("Settings"))
                        .accessibilityLabel(L10n.tr("Settings"))
                }
                .buttonStyle(IconBlockButtonStyle())
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
            }
            .edgeBar(.top) {
                VStack(spacing: (3 * Bauspiel.grid)) {
                    LibraryScopePicker(selection: $scope)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Apart {
                        if !state.pendingRecoveryDrafts.isEmpty {
                            CrashRecoveryDraftBanner(state: state)
                        }

                        if state.recoveredRecordingCount > 0 || state.recordingRecoveryStorageFaulted {
                            UnfinishedDictationsNote(state: state)
                        }
                    }
                }
                // The column is also measured at no width at all. Folded to one
                // letter a line, a note would ask for a window taller than the
                // screen, and the list and the page would lie outside it.
                .frame(minWidth: 224, maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 8)
            }
            .searchable(
                text: $search.query,
                placement: .sidebar,
                prompt: Text(L10n.mac("Search History"))
            )
            .navigationSplitViewColumnWidth(min: 248, ideal: 296, max: 390)
            .followingInterfaceLanguage()
        } detail: {
            VStack(spacing: 0) {
                Apart {
                    if let waiting = state.waitingWords {
                        WaitingTakePin(state: state, waiting: waiting)
                            .padding([.horizontal, .top], (4 * Bauspiel.grid))
                    }
                }
                Apart { detail }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // The active transport keeps its own space while browsing.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if state.meetingState != .idle {
                    VStack(spacing: 12) {
                        if state.meetingState == .recording || state.meetingState == .paused {
                            CaptureHealthStrip(state: state)
                        }
                        RecordBar(state: state)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .frame(minWidth: 440)
            .background(Bauspiel.Palette.page)
            .animation(still || isHistoryCovered ? nil : .smooth(duration: 0.26), value: state.meetingState)
            .clipped()
            .followingInterfaceLanguage()
        }
        // The sidebar's side belongs to the window frame, which macOS turns
        // only at launch. The two columns above follow the language at once.
        .followingTheWindowFrame()
        .onCommand(#selector(NSText.copy(_:)), perform: copyCommand)
        .background {
            // The menu prints ⌘F. ⌘K, the older way, stays.
            Button("", action: openSearch)
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
            SearchCaret(isAsked: $isSearchAsked)
        }
        .frame(minWidth: 860, minHeight: 560)
        .tint(Bauspiel.Palette.ink)
        .navigationTitle(L10n.mac("History"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Apart { whoIsHeard }
                Menu {
                    Button {
                        state.startRecording()
                    } label: {
                        MenuLabel(L10n.tr("Start recording"), symbol: "record.circle")
                    }
                    .disabled(state.meetingState != .idle)

                    Button {
                        state.prepareScreenRecording()
                    } label: {
                        MenuLabel(L10n.tr("Record screen…"), symbol: "display")
                    }
                    .disabled(state.meetingState != .idle)

                    Divider()

                    Button {
                        isChoosingFiles = true
                    } label: {
                        MenuLabel(L10n.tr("Import audio or video…"), symbol: "folder")
                    }
                } label: {
                    Apart { recordLabel }
                }
                .help(L10n.tr("Record or import audio and video"))
                .accessibilityLabel(L10n.tr("Record"))
                .accessibilityIdentifier("import-audio")
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Apart { copyButton }

                Group {
                    Button {
                        state.coverHistoryText.toggle()
                        if state.coverHistoryText { search.query = ""; player.pause(); dictationPlayer.stop() }
                    } label: {
                        MenuLabel(
                            !isHistoryCovered ? L10n.tr("Cover text") : L10n.tr("Show text"),
                            symbol: !isHistoryCovered ? "eye.slash" : "eye"
                        )
                    }
                    .help(!isHistoryCovered ? L10n.tr("Cover text") : L10n.tr("Show text"))
                    .accessibilityLabel(!isHistoryCovered ? L10n.tr("Cover text") : L10n.tr("Show text"))
                    .accessibilityIdentifier("toggle-history-cover")
                }

                // A saved recording supplies its own menu, including Share.
                if !showsRecordingActions {
                    Apart { moreMenu }
                }
            }
        }
        // Added last, so it stands first.
        .modifier(TitleWithWords(state: state) { showsNumbers = true })
        .onChange(of: selection) { _, id in
            if id.count != 1 || id.first != player.loadedID { player.pause() }
            openWhereItWasSaid()
        }
        .onDisappear {
            selection = []
            search.query = ""
            // The window is gone, and with it the `onChange` that says so.
            state.forgetHistorySearch()
            // SwiftUI keeps the state of a closed window, and with it the open
            // recording, its film and the still picture of it.
            player.unload()
            dictationPlayer.stop()
        }
        .sheet(isPresented: $state.showsHistoryVoiceTeaching) {
            VoiceLockTeachingView(state: state, fresh: false, onSkip: { state.showsHistoryVoiceTeaching = false },
                                  onCompleted: { state.showsHistoryVoiceTeaching = false })
        }
        .sheet(isPresented: $showsNumbers) { NumbersSheet(stats: state.allNumbers) }
        .fileImporter(
            isPresented: $isChoosingFiles,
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
        .overlay {
            if isDropTargeted { ImportDropOverlay() }
        }
        .confirmationDialog(
            ImportLanguageQuestion.title(for: filesAwaitingLanguage),
            isPresented: Binding(
                get: { !filesAwaitingLanguage.isEmpty },
                set: { if !$0 { filesAwaitingLanguage = [] } }
            ),
            titleVisibility: .visible
        ) {
            ForEach(ImportLanguageQuestion.answers(suggested: state.suggestedImportLanguage), id: \.self) { language in
                Button(ImportLanguageQuestion.label(for: language)) {
                    state.importFiles(filesAwaitingLanguage, language: language)
                    filesAwaitingLanguage = []
                }
            }
            Button(L10n.tr("Cancel"), role: .cancel) { filesAwaitingLanguage = [] }
        } message: {
            Text(L10n.tr("Hebrew has a speech model of its own. Every other language is recognized without asking."))
        }
        .onAppear {
            search.find = { [state] in await state.searchHistory($0) }
            state.reloadRecordings()
            let opened = state.takePendingOpenedFiles()
            if !opened.isEmpty { receive(opened) }
            if let spotlightID = state.takePendingSpotlightItemID() {
                scope = .all
                search.query = ""
                selection = [spotlightID]
            }
            // Respect explicit deep links and the cover preference.
            if selection.isEmpty,
               let id = state.liveRecording?.id ?? state.importActivity.transcribing ?? (isHistoryCovered ? nil : listedIDs.first) {
                selection = [id]
            }
            carryOut(state.takeHistoryRequest())
        }
        .onChange(of: state.historyRequest) { _, request in
            if request != nil { carryOut(state.takeHistoryRequest()) }
        }
        .onChange(of: state.pendingOpenedFiles) { _, files in
            guard !files.isEmpty else { return }
            receive(state.takePendingOpenedFiles())
        }
        .onChange(of: state.pendingSpotlightItemID) { _, id in
            guard id != nil, let targetID = state.takePendingSpotlightItemID() else { return }
            scope = .all
            search.query = ""
            selection = [targetID]
        }
        // A recording that just started or just finished is what the person
        // came to see.
        .onChange(of: state.liveRecording?.id) { _, id in
            if let id { selection = [id] }
        }
        .onChange(of: state.lastFinishedRecordingID) { _, id in
            if let id { selection = [id] }
        }
        .onChange(of: listed.ids) { _, listed in
            let available = Set(listed).union(state.liveRecording.map { [$0.id] } ?? [])
            if !selection.isSubset(of: available) {
                player.unload()
                self.selection = selection.intersection(available)
                // A search shows its first find beside the list, the closest
                // one when nothing holds the exact words.
                if selection.isEmpty, !isHistoryCovered, let first = listed.first { selection = [first] }
            }
        }
    }

    /// What the results belong to.
    private struct Library: Equatable {
        let latestTake: UUID?
        let takes: Int
        let recordings: Int
    }

    /// A recording that was found by its words opens at them, ready to play.
    private func openWhereItWasSaid() {
        guard let id = primarySelection, let start = passages[id]?.startSeconds,
              let recording = state.recordings.first(where: { $0.id == id }) else { return }
        player.load(
            id: id,
            url: state.recordingAudioURL(id),
            videoURL: recording.captureKind == .screen ? state.recordingVideoURL(id) : nil
        )
        player.seek(to: start)
    }

    private func carryOut(_ request: HistoryRequest?) {
        switch request {
        case .showLiveRecording: if let live = state.liveRecording { selection = [live.id] }
        case .search: openSearch()
        case .chooseFiles: isChoosingFiles = true
        case .flagPlayback:
            guard showsRecordingActions, let id = primarySelection, player.duration > 0 else {
                return state.sayNothingToFlag()
            }
            state.dropMomentFlag(at: player.currentTime, itemID: id)
        case nil: break
        }
    }

    /// The field is in the sidebar, so a folded sidebar comes back first.
    private func openSearch() {
        columns = .all
        isSearchAsked = true
    }

    /// Covered words are not copied, and with nothing chosen Copy is grey.
    private var copyCommand: (() -> Void)? {
        guard !isHistoryCovered, !selection.isEmpty else { return nil }
        return copySelection
    }

    private func copySelection() {
        // Nothing was said in what is chosen: the Mac's own answer to a key
        // that has nothing to do.
        if state.copyItems(selection) { flashCopyConfirmation() } else { NSSound.beep() }
    }

    /// Space plays what is chosen, and pauses it. False when it has no sound.
    private func playSelection() -> Bool {
        guard !isHistoryCovered else { return false }
        if showsRecordingActions {
            guard player.duration > 0 else { return false }
            player.toggle()
            return true
        }
        guard let entry = selectedDictation, let url = state.historyAudioURL(for: entry) else { return false }
        dictationPlayer.toggle(entry.id, url: url)
        return true
    }

    private var showsRecordingActions: Bool {
        guard !isHistoryCovered, let id = primarySelection, state.liveRecording?.id != id else { return false }
        return state.recordings.contains { $0.id == id }
    }

    /// Who is heard, in words. A click changes it, or teaches the voice first.
    private var whoIsHeard: some View {
        let onlyMe = state.isVoiceLockActive
        return Button {
            state.showsHistoryVoiceTeaching = state.writeOnlyMe(!onlyMe)
        } label: {
            Text(onlyMe ? L10n.mac("Only me") : L10n.mac("Everyone here"))
        }
        .help(L10n.mac("Follows your voice and leaves out everyone else, even when they talk during your pauses."))
        .accessibilityLabel(L10n.tr("Voice Lock"))
        .accessibilityValue(onlyMe ? L10n.mac("Only me") : L10n.mac("Everyone here"))
        .accessibilityInputLabels([onlyMe ? L10n.mac("Only me") : L10n.mac("Everyone here"), L10n.tr("Voice Lock")])
        .accessibilityIdentifier("voice-lock")
        .disabled(state.dictationState != .idle || (!state.isDiarizationModelAvailable && !state.voiceLockEnabled))
    }

    @ViewBuilder
    private var recordLabel: some View {
        if state.importActivity.copying > 0 {
            ProgressView()
                .controlSize(.small)
        } else {
            MenuLabel(L10n.tr("Record"), symbol: "record.circle")
        }
    }

    private var copyButton: some View {
        Button {
            let copied = if let entry = selectedDictation {
                state.copyHistoryEntry(entry)
            } else {
                primarySelection.map { state.copyTranscript($0) } ?? false
            }
            if copied { flashCopyConfirmation() }
        } label: {
            Label {
                Text(copiedToolbarItem ? L10n.tr("Copied") : (selectedDictation == nil ? L10n.tr("Copy transcript") : L10n.tr("Copy")))
            } icon: {
                if copiedToolbarItem {
                    Image("sg-done-16", bundle: .app)
                } else {
                    Image("il-copy-16", bundle: .app).renderingMode(.template)
                }
            }
        }
        .help(selectedDictation == nil ? L10n.tr("Copy all text transcribed so far") : L10n.tr("Copy"))
        .accessibilityLabel(selectedDictation == nil ? L10n.tr("Copy transcript") : L10n.tr("Copy this dictation"))
        .accessibilityIdentifier("copy-transcript")
        .disabled(isCopyDisabled)
    }

    private var moreMenu: some View {
        Menu {
            if let entry = selectedDictation {
                if !entry.text.isEmpty {
                    ShareLink(item: state.activeText(for: entry)) {
                        MenuLabel(L10n.tr("Share…"), symbol: "square.and.arrow.up")
                    }
                }
                if state.historyAudioURL(for: entry) != nil {
                    Button {
                        state.retranscribeHistoryEntry(entry)
                    } label: {
                        MenuLabel(L10n.tr("Transcribe again"), symbol: "arrow.clockwise")
                    }
                    .disabled(state.isRetranscribing)
                }
                Button {
                    state.setHistoryEntryKept(!entry.isKept, for: entry)
                } label: {
                    MenuLabel(entry.isKept ? L10n.tr("Unpin") : L10n.tr("Pin"), symbol: "tray")
                }
                if state.historyAudioURL(for: entry) != nil {
                    Button {
                        state.revealHistoryAudio(of: entry)
                    } label: {
                        MenuLabel(L10n.tr("Show in Finder"), symbol: "folder")
                    }
                }
                Divider()
                Button(role: .destructive) {
                    deleteItems(selection)
                } label: {
                    MenuLabel(L10n.tr("Delete"), symbol: "trash")
                }
            } else if let id = primarySelection {
                if let text = state.transcriptMarkdown(id), !text.isEmpty {
                    ShareLink(item: text) {
                        MenuLabel(L10n.tr("Share…"), symbol: "square.and.arrow.up")
                    }
                }
                Button {
                    state.revealRecording(id)
                } label: {
                    MenuLabel(L10n.tr("Show in Finder"), symbol: "folder")
                }
                Divider()
                Button(role: .destructive) {
                    deleteItems(selection)
                } label: {
                    MenuLabel(deleteTitle, symbol: "trash")
                }
            } else if !selection.isEmpty {
                Button(role: .destructive) {
                    deleteItems(selection)
                } label: {
                    MenuLabel(deleteTitle, symbol: "trash")
                }
            }
        } label: {
            MenuLabel(L10n.tr("More"), symbol: "ellipsis")
        }
        .menuIndicator(.hidden)
        .disabled(selection.isEmpty || isHistoryCovered)
        .help(L10n.tr("More"))
        .accessibilityLabel(L10n.tr("More"))
        .accessibilityIdentifier("history-more")
    }

    private func flashCopyConfirmation() {
        copiedToolbarItem = true
        AccessibilityNotification.Announcement(L10n.tr("Copied")).post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
            copiedToolbarItem = false
        }
    }

    @ViewBuilder
    private var detail: some View {
        if isHistoryCovered, primarySelection != nil {
            Button { state.coverHistoryText = false } label: {
                ToolLabel(L10n.tr("Show text"), symbol: "eye")
            }
            .buttonStyle(SoftButtonStyle())
        } else if let live = state.liveRecording, primarySelection == live.id {
            LiveRecordingDetail(state: state)
                .id(live.id)
        } else if let selection = primarySelection,
                  let recording = state.recordings.first(where: { $0.id == selection }) {
            RecordingDetail(state: state, recording: recording, player: player)
                .id(recording.id)
        } else if let entry = selectedDictation {
            DictationDetail(state: state, entry: entry, player: dictationPlayer)
                .id(entry.id)
        } else {
            RecordingsPlaceholderView(
                placeholder: placeholder,
                hotkeyTitle: state.hotkey.shortTitle
            )
        }
    }

    private var placeholder: RecordingsPlaceholder {
        if state.recordings.isEmpty, state.history.isEmpty, state.liveRecording == nil {
            return .emptyLibrary
        }
        return listedIDs.isEmpty ? .nothingFound : .nothingSelected
    }

    private var selectedDictation: HistoryEntry? {
        guard let id = primarySelection else { return nil }
        return state.history.first { $0.id == id }
    }

    private var isCopyDisabled: Bool {
        if isHistoryCovered { return true }
        if let entry = selectedDictation { return entry.text.isEmpty }
        return primarySelection.map { state.transcript(for: $0).isEmpty } ?? true
    }

    private var deleteTitle: String {
        let dictations = selection.filter { id in state.history.contains { $0.id == id } }.count
        if dictations == selection.count {
            return selection.count == 1 ? L10n.tr("Delete this dictation") : L10n.tr("Delete selected dictations")
        }
        if dictations == 0 {
            return selection.count == 1 ? L10n.tr("Move recording to Trash") : L10n.tr("Move selected recordings to Trash")
        }
        return L10n.tr("Delete selected items")
    }

    private func receive(_ files: [URL]) {
        if state.importAsksForLanguage {
            filesAwaitingLanguage = files
        } else {
            state.importFiles(files)
        }
    }

    private var primarySelection: UUID? {
        guard selection.count == 1 else { return nil }
        return selection.first
    }

    private func deleteItems(_ ids: Set<UUID>) {
        let order = listedIDs
        let previous = selection
        for entry in state.history where ids.contains(entry.id) {
            dictationPlayer.stopIfPlaying(entry.id)
            state.deleteHistoryEntry(entry)
        }
        let deletable = ids.filter { id in
            state.liveRecording?.id != id && state.recordings.contains { $0.id == id }
        }
        if !deletable.isEmpty { state.trashRecordings(deletable) }

        // A failed deletion, a live recording, or a context click outside
        // the selection should leave the current item alone.
        guard !previous.isEmpty, previous.isSubset(of: ids) else { return }
        let removed = ids.subtracting(listedIDs)
        if previous.isSubset(of: removed), let neighbour = LibraryIndex.neighbour(to: removed, in: order) {
            player.unload()
            selection = [neighbour]
        }
    }
}

/// What is inside reads for itself: when that changes it is drawn again, and
/// not the window around it with its list of everything ever said.
struct Apart<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// The last list and what it was made of.
@MainActor
private final class LibraryLists {
    struct Source: Equatable {
        let dictations: [HistoryEntry]
        let recordings: [MeetingRecordingMetadata]
        let scope: LibraryScope
        /// What a search found, or `nil` to show everything.
        let exact: [UUID]?
        /// What comes close to the search, the closest first.
        let related: [UUID]
    }

    struct Made {
        let days: [LibraryDay]
        let similar: [LibraryItem]
        let ids: [UUID]
    }

    private var last: (source: Source, made: Made)?

    func of(_ source: Source) -> Made {
        if let last, last.source == source { return last.made }
        let days = LibraryIndex.days(
            dictations: source.dictations, recordings: source.recordings, scope: source.scope,
            found: source.exact.map(Set.init)
        )
        var similar: [LibraryItem] = []
        if !source.related.isEmpty {
            let close = LibraryIndex.days(
                dictations: source.dictations, recordings: source.recordings, scope: source.scope,
                found: Set(source.related)
            )
            let items = Dictionary(uniqueKeysWithValues: close.flatMap(\.items).map { ($0.id, $0) })
            similar = source.related.compactMap { items[$0] }
        }
        let made = Made(days: days, similar: similar, ids: (days.flatMap(\.items) + similar).map(\.id))
        last = (source, made)
        return made
    }
}

private extension View {
    /// What stays above or below the list while it scrolls. On macOS 26 the
    /// rows fade out under it; earlier it stands on the sidebar's own ground.
    @ViewBuilder
    func edgeBar(_ edge: VerticalEdge, @ViewBuilder content: () -> some View) -> some View {
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: edge, spacing: 0, content: content)
        } else {
            safeAreaInset(edge: edge, spacing: 0) { content().background(.bar) }
        }
    }
}

/// Calm inline recovery banner shown when an interrupted or canceled ramble draft exists.
private struct CrashRecoveryDraftBanner: View {
    var state: AppState

    var body: some View {
        if let draft = state.pendingRecoveryDrafts.first {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    StateGlyphView(glyph: .attention, size: 14)
                    Text(L10n.tr("Words from an unfinished dictation"))
                    .font(.detail.weight(.semibold))
                    .foregroundStyle(Bauspiel.Palette.ink)
                }
                if !draft.partialTranscript.isEmpty {
                    Text(draft.partialTranscript)
                        .font(.small)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    Button(L10n.tr("Restore")) {
                        state.restoreRecoveryDraft(draft)
                    }
                    .buttonStyle(SoftButtonStyle())

                    Button(L10n.tr("Dismiss")) {
                        state.dismissRecoveryDraft(draft)
                    }
                    .buttonStyle(QuietButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentBlock(padding: 12)
        }
    }
}

/// The one question an import can have, as data.
enum ImportLanguageQuestion {
    static func title(for files: [URL]) -> String {
        guard files.count == 1, let file = files.first else {
            return L10n.tr("What language are these %@ files in?", String(describing: files.count))
        }
        return L10n.tr("What language is “%@” in?", file.deletingPathExtension().lastPathComponent)
    }

    static func answers(suggested: RecordingImportLanguage) -> [RecordingImportLanguage] {
        suggested == .hebrew ? [.hebrew, .automatic] : [.automatic, .hebrew]
    }

    static func label(for language: RecordingImportLanguage) -> String {
        switch language {
        case .hebrew: return L10n.tr("Hebrew")
        case .automatic: return L10n.tr("Another language")
        }
    }
}

/// Shown over history while a file is held above it.
struct ImportDropOverlay: View {
    var body: some View {
        ZStack {
            Rectangle().fill(Bauspiel.Palette.page.opacity(0.88))
            VStack(spacing: 12) {
                ToolIcon(symbol: "folder", size: 20)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(width: 48, height: 48)
                    .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
                LabelText(L10n.tr("Drop to transcribe"), role: Bauspiel.Typography.display)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(L10n.mac("The file is copied into your history. Nothing leaves this Mac."))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .contentBlock(padding: 0)
            .overlay {
                RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous)
                    .strokeBorder(
                        Bauspiel.Palette.ink,
                        style: StrokeStyle(lineWidth: Bauspiel.Line.field, dash: [6, 4])
                    )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// In a 248 pt sidebar, longer translations still need room for all three
/// choices. Use the same labels and reduce padding before using a menu.
struct LibraryScopePicker: View {
    @Binding var selection: LibraryScope

    var body: some View {
        ViewThatFits(in: .horizontal) {
            BlockSwitcher(options: LibraryScope.allCases, selection: $selection, title: \.title)
            BlockSwitcher(options: LibraryScope.allCases, selection: $selection, title: \.title, segmentPadding: 4)
            Picker(L10n.tr("Show"), selection: $selection) {
                ForEach(LibraryScope.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("Show"))
    }
}

struct RecordingsPlaceholderView: View {
    let placeholder: RecordingsPlaceholder
    var hotkeyTitle: String? = nil
    /// Reads the sound once more, where that is possible.
    var again: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            ToolIcon(symbol: placeholder.symbol, size: 20)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(width: 48, height: 48)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
                .accessibilityHidden(true)

            LabelText(placeholder.title, role: Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

            Text(placeholder.detail)
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)

            if let again {
                Button(L10n.tr("Transcribe again"), action: again)
                    .buttonStyle(SoftButtonStyle())
                    .padding(.top, 8)
            }

            if placeholder == .emptyLibrary {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { hints }
                    VStack(alignment: .leading, spacing: 12) { hints }
                }
                .padding(.top, 12)
            }
        }
        .padding((7 * Bauspiel.grid))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: again == nil ? .combine : .contain)
    }

    @ViewBuilder
    private var hints: some View {
        if let hotkeyTitle {
            hintChip(text: L10n.tr("Dictate anywhere")) {
                KeyCap(title: hotkeyTitle)
            }
        }
        hintChip(text: L10n.tr("Record audio or screen")) {
            ToolIcon(symbol: "mic")
                .foregroundStyle(Bauspiel.Palette.ink)
        }
        hintChip(text: L10n.tr("Drop audio or video")) {
            ToolIcon(symbol: "folder")
                .foregroundStyle(Bauspiel.Palette.ink)
        }
    }

    private func hintChip<Icon: View>(text: String, @ViewBuilder icon: () -> Icon) -> some View {
        // A hint, not a push: the sign or key, then its label, on the page.
        HStack(spacing: 8) {
            icon()
            LabelText(text)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
        }
        .fixedSize()
    }
}


private struct LibraryRecorder: View {
    var state: AppState
    @Environment(\.accessibilityReduceMotion) private var still
    @GestureState private var tracking = false
    @State private var down = false

    var body: some View {
        let active = state.meetingState == .recording || state.meetingState == .starting
        let label = active ? L10n.tr("Stop recording") :
            (state.meetingState == .paused ? L10n.tr("Resume recording") : L10n.tr("Start recording"))
        RecordDisc(active: active, diameter: 58)
            .scaleEffect(tracking && !still ? 0.94 : 1)
            .animation(still ? nil : .spring(duration: 0.2), value: tracking)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($tracking) { _, value, _ in value = true }
                .onChanged { _ in
                    guard !down else { return }
                    down = true
                    state.pressRecorder()
                }
                .onEnded { _ in
                    down = false
                    state.releaseRecorder()
                })
            .onChange(of: tracking) { _, held in
                if !held && down { down = false; state.releaseRecorder(cancelled: true) }
            }
            .onDisappear { if down { down = false; state.releaseRecorder(cancelled: true) } }
            .contentShape(.focusEffect, Circle())
            .focusable(interactions: .activate)
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                let now = ContinuousClock.now
                state.pressRecorder(at: now)
                state.releaseRecorder(at: now)
                return .handled
            }
            .disabled(state.meetingState == .stopping)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
            .accessibilityAction {
                let now = ContinuousClock.now
                state.pressRecorder(at: now)
                state.releaseRecorder(at: now)
            }
            .help(label)
    }
}

/// "History" and, quietly beside it, how much was dictated altogether: the way
/// to the days it was said on.
private struct TitleWithWords: ViewModifier {
    var state: AppState
    let open: () -> Void

    private var words: Int { state.allNumbers.totalWords }

    func body(content: Content) -> some View {
        if words == 0 {
            content
        } else if #available(macOS 26.0, *) {
            content.toolbar(removing: .title).toolbar {
                ToolbarItem(placement: .navigation) { title }.sharedBackgroundVisibility(.hidden)
                // The title kept the buttons at the far end.
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
        } else if #available(macOS 15.0, *) {
            content.toolbar(removing: .title).toolbar {
                ToolbarItem(placement: .navigation) { title }
                ToolbarItem(placement: .primaryAction) { Spacer() }
            }
        } else {
            content.toolbar { ToolbarItem(placement: .principal) { count } }
        }
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(L10n.mac("History"))
                .font(.system(size: 15, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            count
        }
        .fixedSize()
        .padding(.horizontal, 8)
    }

    private var count: some View {
        Button(L10n.tr("%lld words", words), action: open)
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(Bauspiel.Palette.secondary)
            .help(L10n.tr("Your numbers"))
            .accessibilityIdentifier("open-numbers")
    }
}

/// Puts the caret into the search field each time it is asked. SwiftUI's own
/// `isPresented` stays true after the caret has left the field, so it answers
/// only once; `searchFocused` needs macOS 15, and loses to the list when the
/// search is asked for while the window opens.
private struct SearchCaret: NSViewRepresentable {
    @Binding var isAsked: Bool

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.isAsked = $isAsked
        if isAsked { view.answer() }
    }

    final class Probe: NSView {
        var isAsked: Binding<Bool>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            answer()
        }

        /// One turn later, when the sidebar is unfolded and the list has had
        /// the keyboard.
        func answer() {
            DispatchQueue.main.async { [weak self] in
                guard let self, isAsked?.wrappedValue == true, let window,
                      let field = Self.searchField(in: window.contentView) else { return }
                isAsked?.wrappedValue = false
                window.makeFirstResponder(field)
            }
        }

        private static func searchField(in view: NSView?) -> NSSearchField? {
            if let field = view as? NSSearchField { return field }
            return view?.subviews.lazy.compactMap(searchField(in:)).first
        }
    }
}

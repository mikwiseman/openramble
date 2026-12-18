import DictationAudio
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// History: every dictation and recording in a native sidebar on the left,
/// the one you chose on the page on the right.
struct RecordingsWindow: View {
    static let windowID = "recordings"

    @ObservedObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    @StateObject private var player = RecordingPlayer()
    @StateObject private var dictationPlayer = HistoryAudioPlayer()
    @State private var selection = Set<UUID>()
    @State private var scope = LibraryScope.all
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var isChoosingFiles = false
    @State private var isDropTargeted = false
    @State private var copiedToolbarItem = false
    @State private var showCoveredText = false
    @State private var filesAwaitingLanguage: [URL] = []

    private var isHistoryCovered: Bool {
        state.coverHistoryText && !showCoveredText
    }

    private var days: [LibraryDay] {
        LibraryIndex.days(
            dictations: state.history,
            recordings: state.recordings,
            scope: scope,
            query: query
        )
    }

    private var listedIDs: [UUID] { days.flatMap(\.items).map(\.id) }

    var body: some View {
        NavigationSplitView {
            RecordingsList(
                state: state,
                selection: $selection,
                days: days,
                isTextCovered: isHistoryCovered,
                onRename: { id, title in state.renameRecording(id, title: title) },
                onDelete: deleteItems
            )
            .safeAreaInset(edge: .bottom, spacing: 0) {
                sidebarVoiceLockChip
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: (3 * Bauspiel.grid)) {
                    LibraryScopePicker(selection: $scope)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if state.recoveredRecordingCount > 0 || state.recordingRecoveryStorageFaulted {
                        UnfinishedDictationsNote(state: state)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 8)
            }
            .searchable(
                text: $query,
                isPresented: $isSearchPresented,
                placement: .sidebar,
                prompt: Text(L10n.mac("Search History"))
            )
            .background {
                Button("") { isSearchPresented = true }
                    .keyboardShortcut("k", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .navigationSplitViewColumnWidth(min: 248, ideal: 296, max: 390)
            .followingInterfaceLanguage()
        } detail: {
            VStack(spacing: 0) {
                if let waiting = state.waitingWords {
                    WaitingTakePin(state: state, waiting: waiting)
                        .padding([.horizontal, .top], (4 * Bauspiel.grid))
                }
                detail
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
            .clipped()
            .followingInterfaceLanguage()
        }
        // The sidebar's side belongs to the window frame, which macOS turns
        // only at launch. The two columns above follow the language at once.
        .followingTheWindowFrame()
        .frame(minWidth: 860, minHeight: 560)
        .tint(Bauspiel.Palette.ink)
        .navigationTitle(L10n.mac("History"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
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
                    if state.importActivity.copying > 0 {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        MenuLabel(L10n.tr("Record"), symbol: "record.circle")
                    }
                }
                .help(L10n.tr("Record or import audio and video"))
                .accessibilityLabel(L10n.tr("Record"))
                .accessibilityIdentifier("import-audio")
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if let entry = selectedDictation {
                        state.copyHistoryEntry(entry)
                    } else if let id = primarySelection {
                        state.copyTranscript(id)
                    }
                    flashCopyConfirmation()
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

                if state.coverHistoryText {
                    Button {
                        showCoveredText.toggle()
                    } label: {
                        MenuLabel(
                            showCoveredText ? L10n.tr("Cover text") : L10n.tr("Show text"),
                            symbol: showCoveredText ? "eye.slash" : "eye"
                        )
                    }
                    .help(showCoveredText ? L10n.tr("Cover text") : L10n.tr("Show text"))
                    .accessibilityLabel(showCoveredText ? L10n.tr("Cover text") : L10n.tr("Show text"))
                    .accessibilityIdentifier("toggle-history-cover")
                }

                Menu {
                    if let entry = selectedDictation {
                        if !entry.text.isEmpty {
                            ShareLink(item: entry.text) {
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
                            MenuLabel(entry.isKept ? L10n.tr("Pinned") : L10n.tr("Pin"), symbol: "pin")
                        }
                        Button {
                            state.revealHistoryAudio()
                        } label: {
                            MenuLabel(L10n.tr("Show in Finder"), symbol: "folder")
                        }
                        Divider()
                        Button(role: .destructive) {
                            deleteItems(selection)
                        } label: {
                            MenuLabel(L10n.tr("Delete…"), symbol: "trash")
                        }
                    } else if let id = primarySelection {
                        let text = state.transcript(for: id)
                        if !text.isEmpty {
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
                .disabled(selection.isEmpty)
                .help(L10n.tr("More"))
                .accessibilityLabel(L10n.tr("More"))
                .accessibilityIdentifier("history-more")
            }
        }
        .onChange(of: selection) { _, id in
            if id.count != 1 || id.first != player.loadedID { player.pause() }
            if id.isEmpty { showCoveredText = false }
        }
        .onDisappear {
            showCoveredText = false
            selection = []
            query = ""
        }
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
            state.reloadRecordings()
            let opened = state.takePendingOpenedFiles()
            if !opened.isEmpty { receive(opened) }
            if let spotlightID = state.takePendingSpotlightItemID() {
                scope = .all
                query = ""
                selection = [spotlightID]
            }
            // Never auto-select an earlier dictation on open. Only a live
            // recording or active import selects itself.
            if selection.isEmpty,
               let id = state.liveRecording?.id ?? state.importActivity.transcribing {
                selection = [id]
            }
        }
        .onChange(of: state.pendingOpenedFiles) { _, files in
            guard !files.isEmpty else { return }
            receive(state.takePendingOpenedFiles())
        }
        .onChange(of: state.pendingSpotlightItemID) { _, id in
            guard id != nil, let targetID = state.takePendingSpotlightItemID() else { return }
            scope = .all
            query = ""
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
        .onChange(of: listedIDs) { _, listed in
            let available = Set(listed).union(state.liveRecording.map { [$0.id] } ?? [])
            if !selection.isSubset(of: available) {
                player.unload()
                self.selection = selection.intersection(available)
            }
        }
    }

    private var sidebarVoiceLockChip: some View {
        let label: String
        let symbol: String
        let tint: Color
        if state.voiceLockEnabled && state.diarizationModelState.isReady && state.isVoiceLockActiveForCurrentMicrophone {
            label = L10n.tr("Voice Lock")
            symbol = "voice-lock"
            tint = Bauspiel.Palette.ink
        } else if state.voiceLockEnabled && state.diarizationModelState.isReady && state.voiceLockProfileForActiveDevice == nil && !state.voiceLockProfiles.isEmpty {
            label = L10n.tr("Voice Lock off on this microphone")
            symbol = "voice-lock-open"
            tint = Bauspiel.Palette.grey
        } else if state.voiceLockEnabled && state.diarizationModelState.isReady {
            label = L10n.tr("Learning your voice")
            symbol = "voice-lock"
            tint = Bauspiel.Palette.ink
        } else {
            label = L10n.tr("Voice Lock off")
            symbol = "voice-lock-open"
            tint = Bauspiel.Palette.grey
        }
        return Button {
            state.requestedSettingsPane = .voiceLock
            openWindow(id: "settings")
            WindowFronting.raiseOpenedWindow(id: "settings")
        } label: {
            HStack(spacing: 6) {
                ToolIcon(symbol: symbol, size: 16, solid: true)
                    .foregroundStyle(tint)
                Text(label)
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Capsule()
                    .fill(Bauspiel.Palette.soft)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func flashCopyConfirmation() {
        copiedToolbarItem = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
            copiedToolbarItem = false
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let live = state.liveRecording, primarySelection == live.id {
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

    var body: some View {
        VStack(spacing: 12) {
            ToolIcon(symbol: placeholder.symbol, size: 20)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(width: 48, height: 48)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
                .accessibilityHidden(true)

            PageTitle(placeholder.title)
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
        .accessibilityElement(children: .combine)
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

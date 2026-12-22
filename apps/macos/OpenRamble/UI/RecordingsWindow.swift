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
    @State private var isAskMode = false
    /// What the last question found; `nil` while there is none.
    @State private var answer: [RecallHit]?
    @State private var isSearchPresented = false
    @State private var isChoosingFiles = false
    @State private var isDropTargeted = false
    @State private var copiedToolbarItem = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var filesAwaitingLanguage: [URL] = []

    private var isHistoryCovered: Bool {
        state.coverHistoryText
    }

    private var days: [LibraryDay] {
        LibraryIndex.days(
            dictations: state.history,
            recordings: state.recordings,
            scope: scope,
            // A question finds its own takes: filtered by its words, the list
            // would drop the take the person just chose.
            query: isAskMode ? "" : query
        )
    }

    private var listedIDs: [UUID] { days.flatMap(\.items).map(\.id) }

    var body: some View {
        NavigationSplitView {
            Group {
                if isAskMode, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    askRecallSidebar
                } else {
                    RecordingsList(
                        state: state,
                        selection: $selection,
                        days: days,
                        isTextCovered: isHistoryCovered,
                        onRename: { id, title in state.renameRecording(id, title: title) },
                        onDelete: deleteItems
                    )
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    Button { isChoosingFiles = true } label: { ToolIcon(symbol: "folder") }
                        .help(L10n.tr("Import audio or video…"))
                    Button { state.showsStatsSheet = true } label: { ToolIcon(symbol: "chart.bar.xaxis") }
                        .help(L10n.tr("Your numbers"))
                    Spacer()
                    LibraryRecorder(state: state)
                    Spacer()
                    Button {
                        state.requestedSettingsPane = .general
                        openWindow(id: "settings")
                    } label: { ToolIcon(symbol: "slider.horizontal.3") }
                        .help(L10n.tr("Settings"))
                }
                .buttonStyle(IconBlockButtonStyle())
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .background { NeutralSurface() }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: (3 * Bauspiel.grid)) {
                    LibraryScopePicker(selection: $scope)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        Button {
                            isAskMode.toggle()
                            if isAskMode { isSearchPresented = true }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .medium))
                                Text(L10n.tr("Ask my rambles"))
                                    .bauspiel(Bauspiel.Typography.meta, weight: isAskMode ? .semibold : .medium)
                            }
                            .foregroundStyle(isAskMode ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                isAskMode ? Bauspiel.Palette.ink : Bauspiel.Palette.soft,
                                in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isAskMode ? .isSelected : [])
                        .help(L10n.tr("Finds where you said it, in your dictations and recordings. Everything stays on this Mac."))

                        Spacer(minLength: 0)

                        if state.ghostModeEnabled {
                            HStack(spacing: 4) {
                                Image(systemName: "eye.slash")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(L10n.tr("Ghost"))
                                    .bauspiel(Bauspiel.Typography.meta)
                            }
                            .foregroundStyle(Bauspiel.Palette.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Bauspiel.Palette.soft, in: Capsule())
                        }
                    }

                    if !state.pendingRecoveryDrafts.isEmpty {
                        CrashRecoveryDraftBanner(state: state)
                    }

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
                prompt: Text(isAskMode ? L10n.tr("Ask a question…") : L10n.mac("Search History"))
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
            .animation(still || isHistoryCovered ? nil : .smooth(duration: 0.26), value: state.meetingState)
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
            ToolbarItemGroup(placement: .primaryAction) {
                voiceLock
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

                Group {
                    Button {
                        state.coverHistoryText.toggle()
                        if state.coverHistoryText { query = ""; player.pause(); dictationPlayer.stop() }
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
            }
        }
        .onChange(of: selection) { _, id in
            if id.count != 1 || id.first != player.loadedID { player.pause() }
        }
        .onDisappear {
            selection = []
            query = ""
        }
        .sheet(isPresented: $state.showsHistoryVoiceTeaching) {
            VoiceLockTeachingView(state: state, fresh: false, onSkip: { state.showsHistoryVoiceTeaching = false },
                                  onCompleted: { state.showsHistoryVoiceTeaching = false })
        }
        .sheet(isPresented: $state.showsStatsSheet) {
            BauspielStatsSheet(state: state)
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
            // Respect explicit deep links and the cover preference.
            if selection.isEmpty,
               let id = state.liveRecording?.id ?? state.importActivity.transcribing ?? (isHistoryCovered ? nil : listedIDs.first) {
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

    /// What an answer belongs to: another question, or another take in the
    /// library, asks again and cancels the search that was running.
    private struct Asked: Equatable {
        let question: String
        let latestTake: UUID?
        let takes: Int
        let recordings: Int
    }

    private var hasQuestion: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var askRecallSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let answer {
                    if answer.isEmpty {
                        Text(L10n.tr("Nothing found"))
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .padding(12)
                    }
                    ForEach(answer, id: \.documentID) { hit in
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                selection = [hit.documentID]
                            } label: {
                                HStack {
                                    Text(hit.title ?? (hit.kind == .dictation ? L10n.tr("Dictation") : L10n.tr("Recording")))
                                        .font(.detail.weight(.semibold))
                                        .foregroundStyle(Bauspiel.Palette.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(hit.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.small)
                                        .foregroundStyle(Bauspiel.Palette.grey)
                                }
                            }
                            .buttonStyle(.plain)

                            ForEach(Array(hit.citations.enumerated()), id: \.offset) { _, chip in
                                Button {
                                    jumpToCitation(chip, kind: hit.kind)
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(chip.formattedTimestamp)
                                            .font(.small.monospacedDigit().weight(.semibold))
                                            .foregroundStyle(Bauspiel.Palette.onInk)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                Bauspiel.Palette.ink,
                                                in: RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous)
                                            )
                                        Text(chip.excerpt)
                                            .font(.small)
                                            .foregroundStyle(Bauspiel.Palette.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .help(L10n.tr("Play from %@", chip.formattedTimestamp))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentBlock(padding: 10)
                    }
                } else if hasQuestion {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(12)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .task(id: Asked(
            question: query,
            latestTake: state.history.first?.id,
            takes: state.history.count,
            recordings: state.recordings.count
        )) {
            // While the person is still typing there is no question yet.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let found = await state.askMyRambles(query), !Task.isCancelled else { return }
            answer = hasQuestion ? found : nil
        }
        .onDisappear {
            answer = nil
            state.forgetAskedRambles()
        }
    }

    private func jumpToCitation(_ chip: AudioCitationChip, kind: RecallDocument.SourceKind) {
        scope = .all
        selection = [chip.documentID]
        switch kind {
        case .dictation:
            if let entry = state.history.first(where: { $0.id == chip.documentID }),
               let audioURL = state.historyAudioURL(for: entry) {
                dictationPlayer.playFrom(entry.id, url: audioURL, offset: chip.startSeconds)
            }
        case .meeting, .voiceNote:
            if let recording = state.recordings.first(where: { $0.id == chip.documentID }) {
                state.loadTranscript(recording.id)
                player.load(
                    id: recording.id,
                    url: state.recordingAudioURL(recording.id),
                    videoURL: recording.captureKind == .screen ? state.recordingVideoURL(recording.id) : nil
                )
                player.seek(to: chip.startSeconds)
                if !player.isPlaying { player.toggle() }
            }
        }
    }

    private var showsRecordingActions: Bool {
        guard !isHistoryCovered, let id = primarySelection, state.liveRecording?.id != id else { return false }
        return state.recordings.contains { $0.id == id }
    }

    private var voiceLock: some View {
        let action = VoiceLockShortcut(
            enabled: state.voiceLockEnabled, modelReady: state.diarizationModelState.isReady,
            profileReady: state.voiceLockProfileForActiveDevice?.isReady == true
        )
        let active = state.isVoiceLockActiveForCurrentMicrophone
        let value = active ? L10n.tr("Voice Lock is on.") :
            (state.voiceLockEnabled ? L10n.tr("Learning your voice") : L10n.tr("Voice Lock off"))
        return Button {
            switch action {
            case .turnOff: state.voiceLockEnabled = false
            case .turnOn: state.voiceLockEnabled = true
            case .teach: state.showsHistoryVoiceTeaching = true
            }
        } label: {
            Image(systemName: active ? "lock.fill" : (state.voiceLockEnabled ? "lock" : "lock.open"))
        }
        .help(action == .teach ? L10n.tr("Teach Ramble your voice.") : value)
        .accessibilityLabel(L10n.tr("Voice Lock"))
        .accessibilityValue(value)
        .accessibilityIdentifier("voice-lock")
        .disabled(state.dictationState != .idle || (!state.isDiarizationModelAvailable && !state.voiceLockEnabled))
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
        if isHistoryCovered, primarySelection != nil {
            Button { state.coverHistoryText = false } label: {
                Label(L10n.tr("Show text"), systemImage: "eye")
            }
            .buttonStyle(.plain)
            .padding(14)
            .glassBlock()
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

/// Calm inline recovery banner shown when an interrupted or canceled ramble draft exists.
private struct CrashRecoveryDraftBanner: View {
    @ObservedObject var state: AppState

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


private struct LibraryRecorder: View {
    @ObservedObject var state: AppState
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

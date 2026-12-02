import DictationAudio
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// The Library: true native macOS Tahoe floating Liquid Glass sidebar on the
/// left, calm editorial manuscript & recording studio on the right.
struct RecordingsWindow: View {
    static let windowID = "recordings"

    @ObservedObject var state: AppState
    @StateObject private var player = RecordingPlayer()
    @StateObject private var dictationPlayer = HistoryAudioPlayer()
    @State private var selection = Set<UUID>()
    @State private var scope = LibraryScope.all
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var isChoosingFiles = false
    @State private var isDropTargeted = false
    @State private var copiedToolbarItem = false
    @State private var filesAwaitingLanguage: [URL] = []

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
                onRename: { id, title in state.renameRecording(id, title: title) },
                onDelete: deleteItems
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: GlassTokens.Space.inline) {
                    Picker(L10n.tr("Show"), selection: $scope) {
                        ForEach(LibraryScope.allCases) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel(L10n.tr("Show"))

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
                prompt: Text(L10n.tr("Search what you said"))
            )
            .background {
                Button("") { isSearchPresented = true }
                    .keyboardShortcut("k", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .navigationSplitViewColumnWidth(min: 248, ideal: 296, max: 390)
        } detail: {
            VStack(spacing: 0) {
                if let waiting = state.waitingWords {
                    WaitingTakePin(state: state, waiting: waiting)
                        .padding([.horizontal, .top], GlassTokens.Space.stack)
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // The floating record capsule rests cleanly over the content column.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: GlassTokens.Space.inline) {
                    if state.meetingState == .recording || state.meetingState == .paused {
                        CaptureHealthStrip(state: state)
                    }
                    RecordBar(state: state)
                }
                .padding(.horizontal, GlassTokens.Space.section)
                .padding(.top, 6)
                .padding(.bottom, 16)
            }
            .frame(minWidth: 440)
            .background(Color(nsColor: .textBackgroundColor))
            .clipped()
        }
        .frame(minWidth: 860, minHeight: 560)
        .navigationTitle(L10n.tr("Library"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isChoosingFiles = true
                } label: {
                    if state.importActivity.copying > 0 {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label(L10n.tr("Import Audio or Video…"), systemImage: "square.and.arrow.down")
                    }
                }
                .help(L10n.tr("Import audio or video to transcribe"))
                .accessibilityLabel(L10n.tr("Import Audio or Video…"))
                .accessibilityIdentifier("import-audio")
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if selectedDictation != nil {
                        state.revealHistoryAudio()
                    } else if let id = primarySelection {
                        state.revealRecording(id)
                    }
                } label: {
                    Label(L10n.tr("Open in Finder"), systemImage: "folder")
                }
                .help(selectedDictation == nil ? L10n.tr("Open recording in Finder") : L10n.tr("Show in Finder"))
                .accessibilityLabel(L10n.tr("Open in Finder"))
                .accessibilityIdentifier("open-recording-in-finder")
                .disabled(primarySelection == nil)

                Button {
                    if let entry = selectedDictation {
                        state.copyHistoryEntry(entry)
                    } else if let id = primarySelection {
                        state.copyTranscript(id)
                    }
                    flashCopyConfirmation()
                } label: {
                    Label(
                        copiedToolbarItem ? L10n.tr("Copied") : (selectedDictation == nil ? L10n.tr("Copy Transcript") : L10n.tr("Copy")),
                        systemImage: copiedToolbarItem ? "checkmark" : "doc.on.doc"
                    )
                    .foregroundStyle(copiedToolbarItem ? StatusColorRole.success.color : .primary)
                    .contentTransition(.symbolEffect(.replace))
                }
                .help(selectedDictation == nil ? L10n.tr("Copy all text transcribed so far") : L10n.tr("Copy"))
                .accessibilityLabel(selectedDictation == nil ? L10n.tr("Copy Transcript") : L10n.tr("Copy this dictation"))
                .accessibilityIdentifier("copy-transcript")
                .disabled(isCopyDisabled)

                if !selection.isEmpty {
                    Button(role: .destructive, action: { deleteItems(selection) }) {
                        Label(deleteTitle, systemImage: "trash")
                    }
                    .help(deleteTitle)
                    .accessibilityLabel(deleteTitle)
                }
            }
        }
        .onChange(of: selection) { _, id in
            if id.count != 1 || id.first != player.loadedID { player.pause() }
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
        .sheet(isPresented: Binding(
            get: { state.isSystemAudioIntroPresented },
            set: { if !$0 { state.dismissSystemAudioIntro() } }
        )) {
            SystemAudioIntroSheet(state: state)
        }
        .sheet(isPresented: Binding(
            get: { state.isScreenRecordingSetupPresented },
            set: { if !$0 { state.dismissScreenRecordingSetup() } }
        )) {
            ScreenRecordingSetup(state: state)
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
            // What is happening now, before what merely came last: a
            // recording being made, then a file whose words are arriving.
            if selection.isEmpty,
               let id = state.liveRecording?.id ?? state.importActivity.transcribing ?? listedIDs.first {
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
            if selection.isEmpty, let id = listed.first {
                self.selection = [id]
            }
        }
    }

    private func flashCopyConfirmation() {
        copiedToolbarItem = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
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
        for entry in state.history where ids.contains(entry.id) {
            dictationPlayer.stopIfPlaying(entry.id)
            state.deleteHistoryEntry(entry)
        }
        let deletable = ids.filter { id in
            state.liveRecording?.id != id && state.recordings.contains { $0.id == id }
        }
        guard !deletable.isEmpty else { return }
        state.trashRecordings(deletable)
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
        case .automatic: return L10n.tr("Another Language")
        }
    }
}

/// Shown over the Library while a file is held above it.
struct ImportDropOverlay: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            VStack(spacing: 14) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 60, height: 60)
                    .background(SurfacePalette.recessed(for: colorScheme), in: Circle())
                Text(L10n.tr("Drop to transcribe"))
                    .displayHeading(28)
                Text(L10n.tr("The file is copied into your Library. Nothing leaves this Mac."))
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .groupedCardSurface(cornerRadius: 24)
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
                    )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct RecordingsPlaceholderView: View {
    let placeholder: RecordingsPlaceholder
    var hotkeyTitle: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: placeholder.symbol)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 54, height: 54)
                .background(SurfacePalette.recessed(for: colorScheme), in: Circle())
                .accessibilityHidden(true)

            Text(placeholder.title)
                .displayHeading(28)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            Text(placeholder.detail)
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)

            if placeholder == .emptyLibrary {
                HStack(spacing: 8) {
                    if let hotkeyTitle {
                        hintChip(text: L10n.tr("Dictate anywhere")) {
                            Text(hotkeyTitle)
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                        }
                    }
                    hintChip(text: L10n.tr("Record audio or screen")) {
                        Circle()
                            .fill(StatusColorRole.recording.color)
                            .frame(width: 7, height: 7)
                    }
                    hintChip(text: L10n.tr("Drop audio or video")) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 10)
                .accessibilityHidden(true)
            }
        }
        .padding(GlassTokens.Space.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func hintChip<Icon: View>(text: String, @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 6) {
            icon()
            Text(text)
                .font(.small.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(SurfacePalette.recessed(for: colorScheme), in: Capsule(style: .continuous))
    }
}

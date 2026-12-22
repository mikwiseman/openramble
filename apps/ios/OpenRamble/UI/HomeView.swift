import DictationCore
import OpenRambleKit
import SwiftUI
import UniformTypeIdentifiers

struct TakeNavigationTarget: Hashable {
    let id: Take.ID
    let seekSeconds: TimeInterval?

    init(id: Take.ID, seekSeconds: TimeInterval? = nil) {
        self.id = id
        self.seekSeconds = seekSeconds
    }
}

/// The recorder and the archive share a page. At regular width the archive
/// stays in the sidebar while the recorder or the selected take fills the page.
struct HomeView: View {
    enum SearchMode: String, CaseIterable {
        case find
        case ask
    }

    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var path: [TakeNavigationTarget] = []
    @State private var selectedTarget: TakeNavigationTarget?
    @State private var searching = false
    @State private var searchMode: SearchMode = .find
    @State private var flaggedOnly = false
    @State private var showsSettings = false
    @State private var showsWalkMode = false
    @State private var teachesVoice = false
    @State private var choosesFile = false
    @State private var query = ""
    @State private var shareItem: TakeShareItem?
    @State private var columns: NavigationSplitViewVisibility = .all
    @FocusState private var searchFocused: Bool

    @Environment(\.accessibilityReduceMotion) private var still
    private var wide: Bool { horizontalSizeClass == .regular }
    private var active: Bool { dictation.phase != .idle }
    private var hidden: Bool { dictation.coverHistoryText }
    private var allVisibleTakes: [Take] { store.takes.filter { $0.id != dictation.recordingID && $0.voiceLockSuppressed != true } }
    private var takes: [Take] { flaggedOnly ? TakeList.flagged(allVisibleTakes) : allVisibleTakes }
    private var selectedID: Take.ID? { selectedTarget?.id }

    var body: some View {
        Group {
            if wide {
                NavigationSplitView(columnVisibility: $columns) {
                    history
                        .navigationTitle("History")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { visibilityButton }
                        .searchable(text: $query, isPresented: $searching, prompt: searchMode == .ask ? "Ask your rambles" : "Search dictations")
                        .disabled(active)
                } detail: {
                    if let target = selectedTarget, store.take(target.id) != nil {
                        TakeView(id: target.id, initialSeekSeconds: target.seekSeconds).id(target)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("Done") { self.selectedTarget = nil }.disabled(active)
                                }
                            }
                    } else {
                        recorder
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack(path: $path) {
                    recorder
                        .navigationDestination(for: TakeNavigationTarget.self) { target in
                            TakeView(id: target.id, initialSeekSeconds: target.seekSeconds)
                        }
                }
            }
        }
        .background {
            Group {
                Button("") { search() }
                    .disabled(active)
                    .keyboardShortcut("f", modifiers: .command)
                Button("") {
                    if !active {
                        path = []
                        selectedTarget = nil
                        closeSearch()
                    }
                    Task { await dictation.toggle() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .fullScreenCover(isPresented: $showsWalkMode) { WalkModeView() }
        .sheet(isPresented: $teachesVoice) {
            VoiceLockTeachingView(fresh: false, onSkip: { teachesVoice = false },
                                  onCompleted: { teachesVoice = false })
        }
        .sheet(item: $shareItem) { item in TakeShareSheet(item: item) }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.audio, .movie, .audiovisualContent]) { result in
            switch result {
            case let .success(url): Task { await dictation.open(file: url) }
            case let .failure(error): dictation.reportFilePickerFailure(error)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !active, let url = urls.first(where: \.isFileURL) else { return false }
            Task { await dictation.open(file: url) }
            return true
        }
        .sensoryFeedback(trigger: dictation.isRecording) { _, recording in recording ? .start : .stop }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                Task { await dictation.cancelPress() }
                closeSearch()
                if hidden { selectedTarget = nil; path = [] }
            }
        }
        .onChange(of: dictation.isRecording) { _, recording in
            guard recording else { return }
            closeSearch()
            if dictation.continuingID == nil { selectedTarget = nil; path = [] }
        }
        .onChange(of: dictation.pendingSpotlightTakeID, initial: true) { _, id in
            guard let id else { return }
            dictation.pendingSpotlightTakeID = nil
            select(id)
        }
    }

    private func search() {
        path = []
        if wide { columns = .all }
        searching = true
    }

    private func closeSearch() {
        query = ""
        searching = false
    }

    private func select(_ id: Take.ID, seekSeconds: TimeInterval? = nil) {
        dictation.endHoldSession()
        let target = TakeNavigationTarget(id: id, seekSeconds: seekSeconds)
        if wide { selectedTarget = target } else { path = [target] }
    }

    private var recorder: some View {
        ZStack {
            if active {
                ListeningPage()
                    .transition(still ? .identity : .opacity.combined(with: .offset(y: 8)))
            } else if let result = dictation.stageResult, !searching, !hidden || !result.hasWords {
                EphemeralResult(take: result, isGhost: dictation.stageIsGhost, share: { openShare(result) })
            } else if wide {
                if let take = takes.last {
                    ScrollView {
                        historyRow(take, featured: true)
                            .frame(maxWidth: 620)
                            .padding(32)
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                } else { empty }
            } else {
                history
                    .mask {
                        // Fade the last line before it reaches the controls.
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(stops: [.init(color: .black, location: 0),
                                                   .init(color: .clear, location: 0.27)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: searching ? 125 : 205)
                        }
                        .ignoresSafeArea(edges: .bottom)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(still || hidden ? nil : .smooth(duration: 0.24), value: active)
        .background { NeutralSurface() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 12) {
                    voiceLock
                    ghostToggle
                }
            }
            if !wide { visibilityButton }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSettings = true } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }.disabled(active)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if searching && !wide && !active {
                VStack(spacing: 8) {
                    searchModeToggle
                    HStack {
                        TextField(searchMode == .ask ? "Ask your rambles" : "Search dictations", text: $query)
                            .focused($searchFocused)
                            .submitLabel(.search)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 52)
                            .floatingGlassCapsule(interactive: false)
                            .onAppear { searchFocused = true }
                        GlassCircle(tool: "ic-close", label: "Close search", action: closeSearch)
                    }
                }.padding(16)
            } else {
                RecordingDock(
                    search: search,
                    openFile: { choosesFile = true },
                    openWalkMode: { showsWalkMode = true }
                )
            }
        }
    }

    private var ghostToggle: some View {
        Button {
            dictation.ghostModeEnabled.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: dictation.ghostModeEnabled ? "eye.slash.circle.fill" : "eye.slash.circle")
                if dictation.ghostModeEnabled {
                    Text("Ghost")
                        .typeset(Bauspiel.Typography.smallLabel)
                }
            }
            .foregroundStyle(dictation.ghostModeEnabled ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
            .padding(.horizontal, dictation.ghostModeEnabled ? 10 : 0)
            .frame(minHeight: 28)
            .background(
                dictation.ghostModeEnabled ? Bauspiel.Palette.ink : .clear,
                in: Capsule()
            )
        }
        .disabled(active)
        .accessibilityLabel("Ghost Mode")
        .accessibilityValue(dictation.ghostModeEnabled ? "On, nothing saved to disk" : "Off")
    }

    private var searchModeToggle: some View {
        HStack(spacing: 6) {
            modePill("Find", mode: .find)
            modePill("Ask", mode: .ask)
            Spacer(minLength: 0)
        }
    }

    private func modePill(_ title: String, mode: SearchMode) -> some View {
        let selected = searchMode == mode
        return Button {
            searchMode = mode
        } label: {
            Text(title)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(selected ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(selected ? Bauspiel.Palette.ink : Bauspiel.Palette.soft, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ToolbarContentBuilder private var visibilityButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                dictation.coverHistoryText.toggle()
                if hidden { selectedTarget = nil; closeSearch() }
            } label: {
                Label(hidden ? "Show text" : "Cover text", systemImage: hidden ? "eye" : "eye.slash")
            }
        }
    }

    private var voiceLock: some View {
        let action = VoiceLockShortcut(
            enabled: dictation.voiceLockEnabled, modelReady: diarization.isReady,
            profileReady: dictation.voiceLockProfileForActiveDevice?.isReady == true
        )
        let value: LocalizedStringKey = dictation.isVoiceLockActiveForCurrentMicrophone
            ? "Voice Lock is on." : (dictation.voiceLockEnabled ? "Learning your voice" : "Voice Lock off")
        return Button {
            switch action {
            case .turnOff: dictation.voiceLockEnabled = false
            case .turnOn: dictation.voiceLockEnabled = true
            case .teach: teachesVoice = true
            }
        } label: {
            Image(systemName: dictation.isVoiceLockActiveForCurrentMicrophone ? "lock.fill" :
                    (dictation.voiceLockEnabled ? "lock" : "lock.open"))
        }
        .disabled(active)
        .accessibilityLabel("Voice Lock")
        .accessibilityValue(Text(value))
        .accessibilityIdentifier("voice-lock")
    }

    @ViewBuilder private var history: some View {
        if !TakeSearch.terms(query).isEmpty && !hidden {
            if searchMode == .ask {
                AskResultsView(query: query) { id, seek in
                    select(id, seekSeconds: seek)
                }
            } else {
                SearchResults(query: query, select: { select($0) })
            }
        } else if takes.isEmpty && dictation.pendingRecoveryDrafts.isEmpty {
            if wide {
                Text(flaggedOnly ? "No flagged dictations" : "No dictations yet").foregroundStyle(Bauspiel.Palette.secondary)
            } else if flaggedOnly {
                VStack(spacing: 12) {
                    Text("No flagged dictations")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                    Button("Show all") { flaggedOnly = false }
                        .buttonStyle(.soft)
                }
            } else { empty }
        } else {
            ScrollViewReader { proxy in
                List {
                    if wide && searching {
                        searchModeToggle
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    if dictation.ghostModeEnabled {
                        HStack(spacing: 8) {
                            Image(systemName: "eye.slash.circle.fill")
                            Text("Ghost Mode is on. New dictations are not kept.")
                                .typeset(Bauspiel.Typography.note)
                        }
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    ForEach(dictation.pendingRecoveryDrafts) { draft in
                        HStack(spacing: 10) {
                            SignView(sign: .needsYou, size: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Interrupted ramble recovered")
                                    .typeset(Bauspiel.Typography.smallLabel)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                                Text(Take.length(draft.activeSpeechDuration))
                                    .typeset(Bauspiel.Typography.meta)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                            }
                            Spacer(minLength: 4)
                            Button("Recover") {
                                Task { await dictation.recoverCrashDraft(draft.id) }
                            }
                            .buttonStyle(.quiet)
                            Button("Dismiss") {
                                dictation.dismissCrashDraft(draft.id)
                            }
                            .buttonStyle(.quiet)
                        }
                        .padding(12)
                        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    if allVisibleTakes.contains(where: \.hasFlags) {
                        HStack(spacing: 8) {
                            filterChip("All", active: !flaggedOnly) { flaggedOnly = false }
                            filterChip("Flagged", active: flaggedOnly) { flaggedOnly = true }
                            Spacer(minLength: 0)
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    if hidden {
                        Text("Text is covered. Tap a dictation to read it, or the eye to show all.")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(TakeList.days(takes).reversed(), id: \.day) { group in
                        Section {
                            ForEach(group.takes.reversed()) { take in
                                historyRow(take, featured: !wide && take.id == store.takes.last?.id)
                                    .id(take.id)
                                    .listRowInsets(EdgeInsets(top: 16, leading: 22, bottom: 16, trailing: 16))
                                    .listRowBackground(take.id == selectedID ? Bauspiel.Palette.soft : Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        } header: {
                            Text(TakeList.title(for: group.day))
                                .onest("Onest-SemiBold", size: 34, relativeTo: .largeTitle)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .textCase(nil)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)

                .onChange(of: store.takes.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .top) }
                }
            }
        }
    }

    private func filterChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(active ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(active ? Bauspiel.Palette.ink : Bauspiel.Palette.soft, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func historyRow(_ take: Take, featured: Bool) -> some View {
        let covered = hidden || take.voiceLockSuppressed == true
        return HStack(alignment: .top, spacing: 8) {
            Button { select(take.id) } label: {
                CoveredHistoryRow(take: take, isCovered: covered, featured: featured)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if take.hasWords && !covered {
                Button { dictation.copy(take) } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.body)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Copy")
                .buttonStyle(.plain)
            }
        }
        .draggable(take.hasWords && !covered ? take.text : "")
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { delete(take) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            if !covered && take.hasWords {
                Button { openShare(take) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .tint(Bauspiel.Palette.ink)
            }
        }
        .contextMenu {
            if take.hasWords && !covered {
                Button { dictation.copy(take) } label: { Label("Copy", systemImage: "doc.on.doc") }
            }
            if !covered && (take.hasWords || store.audioURL(for: take) != nil) {
                Button { openShare(take) } label: { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Button(role: .destructive) { delete(take) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func delete(_ take: Take) {
        if selectedID == take.id { selectedTarget = nil }
        dictation.delete(take.id)
    }

    private var empty: some View {
        ScrollView {
            VStack(spacing: 18) {
                IOSWelcomeWaveformPicture()
                Text("Tap and talk.")
                    .typeset(Bauspiel.Typography.display)
                    .accessibilityAddTraits(.isHeader)
                Text("Hold to speak and let go, or press once to start and again to stop.")
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .frame(maxWidth: 310)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func openShare(_ take: Take) {
        let audio = store.audioURL(for: take)
        if !take.hasWords, let audio {
            ShareSheetPresenter.shareTake(
                format: .audio,
                text: "",
                recordedAt: take.recordedAt,
                audioURL: audio,
                onFailure: { dictation.showMessage($0) }
            )
            return
        }
        shareItem = TakeShareItem(
            id: take.id,
            text: take.text,
            recordedAt: take.recordedAt,
            duration: take.duration,
            audioURL: audio
        )
    }
}

struct ListeningPage: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let live = dictation.live
        let settled = live?.settled ?? ""
        let tentative = live?.tentative ?? ""
        let previous = dictation.continuingID.flatMap { dictation.store.take($0)?.text } ?? ""
        let hasText = !dictation.coverHistoryText && dictation.showWordsWhileTalking && !(previous + settled + tentative).isEmpty
        VStack(spacing: 20) {
            if dictation.ghostModeEnabled || dictation.whisperModeEnabled || dictation.isPaused {
                HStack(spacing: 8) {
                    if dictation.ghostModeEnabled {
                        Text("Ghost · Nothing saved")
                            .typeset(Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.onInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Bauspiel.Palette.ink, in: Capsule())
                    }
                    if dictation.whisperModeEnabled {
                        Text("Whisper")
                            .typeset(Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Bauspiel.Palette.soft, in: Capsule())
                    }
                    if dictation.isPaused {
                        Text("Paused")
                            .typeset(Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Bauspiel.Palette.soft, in: Capsule())
                    }
                }
            }
            if hasText {
                ScrollView {
                    Text(LivePage.words(settled: TakeContinuation.joinText(existing: previous, addition: settled), tentative: tentative))
                        .typeset(Bauspiel.Typography.words)
                        .inItsOwnDirection(previous + settled + tentative)
                        .privacySensitive()
                        .padding(.vertical, 20)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                Text(dictation.isPaused ? "Paused" : dictation.phase == .starting ? "Getting ready" : dictation.isVoiceLockActiveForCurrentMicrophone ? "Following your voice" : "Listening")
                    .typeset(Bauspiel.Typography.title)
                    .foregroundStyle(Bauspiel.Palette.secondary)
            }
            HStack(spacing: 3) {
                ForEach(Array(dictation.levels.suffix(36).enumerated()), id: \.offset) { _, sample in
                    Capsule()
                        .fill(Bauspiel.Brand.dot)
                        .frame(width: 4, height: 5 + 61 * CGFloat(min(1, max(0, sample))))
                }
            }
            .frame(height: 66)
            .animation(reduceMotion ? nil : .linear(duration: 0.08), value: dictation.levels)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 22)
    }
}

/// When retention is Never or Ghost Mode is active, the finished text lives only in RAM.
/// It stays until the next take starts or the person clears it.
private struct EphemeralResult: View {
    let take: Take
    var isGhost: Bool = false
    let share: () -> Void
    @Environment(Dictation.self) private var dictation

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // The sound of a take that waits for another try is still there.
                if isGhost, take.hasWords {
                    Text("Ghost Mode · Not saved to disk")
                        .typeset(Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.onInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Bauspiel.Palette.ink, in: Capsule())
                }
                switch take.state {
                case .writing:
                    WritingStatus(title: WritingLine.label(for: nil))
                case let .failed(reason):
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            SignView(sign: .needsYou, size: 20)
                            Text("Couldn’t write this dictation")
                                .typeset(Bauspiel.Typography.heading)
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                        Text(reason)
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Try again") { Task { await dictation.retryGhost() } }.prominentGlassAction()
                        Button("Clear") { dictation.clearStageResult() }.buttonStyle(.quiet)
                    }
                case .written, .silent:
                    Text(take.text)
                        .typeset(Bauspiel.Typography.words)
                        .inItsOwnDirection(take.text)
                        .privacySensitive()
                        .textSelection(.enabled)
                    HStack {
                        Button("Copy") { dictation.copy(take) }.prominentGlassAction()
                        Button("Share", action: share).buttonStyle(.glass).controlSize(.large)
                        Button("Clear") { dictation.clearStageResult() }.buttonStyle(.quiet)
                    }
                }
            }.padding(24)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }
}

private struct CoveredHistoryRow: View {
    let take: Take
    let isCovered: Bool
    let featured: Bool
    @Environment(Dictation.self) private var dictation

    private var barFractions: (CGFloat, CGFloat) {
        let len = max(14, min(90, take.text.count))
        let first = CGFloat(0.45 + Double(len) / 180.0)
        return (min(0.92, first), min(0.72, max(0.26, first * 0.62)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(take.meta)
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                if let flagCount = take.momentFlags?.count, flagCount > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "flag.fill")
                            .font(.caption2)
                        Text("\(flagCount)")
                            .typeset(Bauspiel.Typography.meta)
                    }
                    .foregroundStyle(Bauspiel.Brand.dot)
                }
                if let pinnedCount = take.pinnedReminders?.count, pinnedCount > 0 {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Bauspiel.Palette.ink)
                }
            }
            if isCovered, take.state == .written {
                let bars = barFractions
                GeometryReader { proxy in
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule()
                            .fill(Bauspiel.Palette.soft3)
                            .frame(width: max(60, proxy.size.width * bars.0), height: 10)
                        Capsule()
                            .fill(Bauspiel.Palette.soft3)
                            .frame(width: max(40, proxy.size.width * bars.1), height: 10)
                    }
                }
                .frame(height: 26)
                .accessibilityHidden(true)
            } else if take.state == .written {
                Text(take.text)
                    .typeset(featured ? Bauspiel.Typography.words : Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(featured ? 7 : 3)
                    .inItsOwnDirection(take.text)
                    .privacySensitive()
            } else if take.state == .writing {
                Text(WritingLine.label(for: dictation.progress[take.id]))
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            } else if take.state == .silent {
                Text(take.leftOutByLock ? "Your voice wasn’t heard" : "No speech detected")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            } else {
                Text("Audio saved, not written yet.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isCovered ? Text("Covered dictation") : Text(verbatim: take.meta + " " + take.text))
    }
}
enum TakeList {
    struct Day {
        let day: Date
        let takes: [Take]
    }

    nonisolated static func days(_ takes: [Take], calendar: Calendar = .current) -> [Day] {
        var groups: [Day] = []
        for take in takes {
            let day = calendar.startOfDay(for: take.recordedAt)
            if groups.last?.day == day {
                groups[groups.count - 1] = Day(day: day, takes: groups[groups.count - 1].takes + [take])
            } else {
                groups.append(Day(day: day, takes: [take]))
            }
        }
        return groups
    }

    nonisolated static func flagged(_ takes: [Take]) -> [Take] {
        takes.filter(\.hasFlags)
    }

    /// Use the locale’s own capitalization for weekday and month names.
    nonisolated static func title(for day: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return day.formatted(sameYear
            ? .dateTime.weekday(.wide).day().month(.wide)
            : .dateTime.day().month(.wide).year())
    }
}
/// What a search found: each take around the first place the words are, the
/// found words on an ink block. Newest first, from the top, because the
/// keyboard has the bottom.
struct SearchResults: View {
    @Environment(TakeStore.self) private var store
    let query: String
    let select: (Take.ID) -> Void

    var body: some View {
        let hits = TakeSearch.hits(for: query, in: store.takes)
        if hits.isEmpty {
            // Scrolls, so at the largest text it never pushes the field
            // under the keyboard.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No matching dictations")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text("Try fewer words or check your spelling.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(hits) { hit in
                        Button { select(hit.take.id) } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(Self.caption(hit.take))
                                    .typeset(Bauspiel.Typography.meta)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                                    .frame(minHeight: 28, alignment: .leading)
                                Self.marked(hit)
                                    .typeset(Bauspiel.Typography.wordsSmall)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                                    .lineLimit(5)
                                    .textRenderer(FoundWordBlocks(ink: Bauspiel.Palette.ink))
                                    .inItsOwnDirection(hit.snippet)
                                    .privacySensitive()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                        }
                        .buttonStyle(RowStyle())
                        .accessibilityLabel(hit.snippet)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// "monday · 9:41 · 12 s": a found take is not under its day's heading.
    static func caption(_ take: Take) -> String {
        let day = TakeList.title(for: Calendar.current.startOfDay(for: take.recordedAt))
        return [day, take.meta].dotted
    }

    /// The found words stay regular, so the line never reflows while you
    /// type; they stand on an ink block that `FoundWordBlocks` draws. The
    /// block's 2 pt of air either side is set as space in the line itself,
    /// on the character before a found word and on its last one, so the
    /// words around it, and the punctuation after it, stay clear of the ink.
    static func marked(_ hit: TakeSearch.Hit) -> Text {
        let snippet = hit.snippet
        let air = FoundWordBlocks.air
        var text = Text(verbatim: "")
        var cursor = snippet.startIndex
        func append(_ part: Text) { text = Text("\(text)\(part)") }
        func plain(_ range: Range<String.Index>) {
            guard !range.isEmpty else { return }
            let last = snippet.index(before: range.upperBound)
            append(Text(verbatim: String(snippet[range.lowerBound..<last])))
            append(Text(verbatim: String(snippet[last])).kerning(air))
        }
        for (index, match) in hit.matches.enumerated() where match.lowerBound >= cursor && !match.isEmpty {
            plain(cursor..<match.lowerBound)
            let last = snippet.index(before: match.upperBound)
            let found = FoundWord(index: index)
            append(Text(verbatim: String(snippet[match.lowerBound..<last]))
                .foregroundStyle(Bauspiel.Palette.onInk)
                .customAttribute(found))
            append(Text(verbatim: String(snippet[last]))
                .kerning(air)
                .foregroundStyle(Bauspiel.Palette.onInk)
                .customAttribute(found))
            cursor = match.upperBound
        }
        append(Text(verbatim: String(snippet[cursor...])))
        return text
    }
}

/// Marks the runs of one found word.
struct FoundWord: TextAttribute {
    let index: Int
}

/// Draws each found word on an ink block: the small radius, 2 pt of air
/// either side, and a word that breaks across lines gets a block on each.
struct FoundWordBlocks: TextRenderer {
    static let air: CGFloat = 2
    let ink: Color

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 0, leading: Self.air, bottom: 0, trailing: Self.air)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            var blocks: [Int: CGRect] = [:]
            for run in line {
                guard let found = run[FoundWord.self] else { continue }
                let rect = run.typographicBounds.rect
                blocks[found.index] = blocks[found.index].map { $0.union(rect) } ?? rect
            }
            for rect in blocks.values {
                // The last character's advance already carries the trailing air.
                let block = CGRect(x: rect.minX - Self.air, y: rect.minY, width: rect.width + Self.air, height: rect.height)
                context.fill(
                    Path(roundedRect: block, cornerRadius: Bauspiel.Radius.small, style: .continuous),
                    with: .color(ink)
                )
            }
        }
        for line in layout {
            context.draw(line)
        }
    }
}

/// Local "Ask My Rambles" semantic recall results with clickable `[mm:ss]`
/// audio citation chips jumping straight to the exact spoken timestamp.
struct AskResultsView: View {
    @Environment(TakeStore.self) private var store
    let query: String
    let openCitation: (Take.ID, TimeInterval?) -> Void

    var body: some View {
        let response = RambleRecallService.ask(query: query, in: store)
        if response.hits.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No matching memories")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text("Ask about topics, names, or decisions from your saved rambles.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !response.answerSummary.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("LOCAL RECALL")
                                .typeset(Bauspiel.Typography.meta)
                                .foregroundStyle(Bauspiel.Palette.grey)
                            Text(response.answerSummary)
                                .typeset(Bauspiel.Typography.body)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .privacySensitive()
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                    }

                    ForEach(response.hits, id: \.documentID) { hit in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(hit.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .typeset(Bauspiel.Typography.meta)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                                Spacer(minLength: 0)
                                Button("Open") { openCitation(hit.documentID, nil) }
                                    .typeset(Bauspiel.Typography.smallLabel)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                            }
                            if let first = hit.citations.first {
                                Text(first.excerpt)
                                    .typeset(Bauspiel.Typography.body)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                                    .lineLimit(4)
                                    .privacySensitive()
                            }
                            if !hit.citations.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(Array(hit.citations.enumerated()), id: \.offset) { _, chip in
                                            Button {
                                                openCitation(chip.documentID, chip.startSeconds)
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Image(systemName: "play.fill")
                                                        .font(.caption2)
                                                    Text(chip.formattedTimestamp)
                                                        .typeset(Bauspiel.Typography.meta)
                                                }
                                                .foregroundStyle(Bauspiel.Palette.onInk)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(Bauspiel.Palette.ink, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Bauspiel.Palette.card, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

/// The writing state's word, and how far a long file has come.
enum WritingLine {
    static func label(for progress: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let progress, progress > 0 else { return String(localized: "Writing") }
        let percent = min(99, max(1, Int((progress * 100).rounded(.down))))
        let done = (Double(percent) / 100).formatted(.percent.locale(locale))
        return String(localized: "Writing · \(done)")
    }
}

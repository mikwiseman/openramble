import DictationCore
import OpenRambleKit
import RambleDevices
import SwiftUI
import UniformTypeIdentifiers

struct TakeNavigationTarget: Hashable {
    let id: Take.ID
    /// The word a search found, counted from zero: the page opens there.
    var word: Int?
}

/// The recorder and the archive share a page. At regular width the archive
/// stays in the sidebar while the recorder or the selected take fills the page.
struct HomeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(Devices.self) private var devices
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var path: [TakeNavigationTarget] = []
    @State private var selectedTarget: TakeNavigationTarget?
    /// The search is open. A test opens it from the start.
    @State var searching = false
    @State private var flaggedOnly = false
    @State private var showsSettings = false
    @State private var showsNumbers = false
    @State private var showsWalkMode = false
    @State private var teachesVoice = false
    @State private var choosesFile = false
    @State private var finder = RecallSearch()
    @State private var shareItem: TakeShareItem?
    @State private var deleting: Take.ID?
    @State private var columns: NavigationSplitViewVisibility = .all
    /// The dictation that has just stopped. Its page stays while the reeds lie
    /// down as lines and the words are written.
    @State private var settling: Take.ID?
    @State private var liesDown = false
    @FocusState private var searchFocused: Bool

    @Environment(\.accessibilityReduceMotion) private var still
    private var wide: Bool { horizontalSizeClass == .regular }
    private var active: Bool { dictation.phase != .idle }
    private var settles: Bool { settling.flatMap { store.take($0) }.map { liesDown || $0.state == .writing } ?? false }
    private var hidden: Bool { dictation.coverHistoryText }
    private var allVisibleTakes: [Take] { store.takes.filter { $0.id != dictation.recordingID && $0.voiceLockSuppressed != true } }
    private var takes: [Take] { flaggedOnly ? TakeList.flagged(allVisibleTakes) : allVisibleTakes }
    private var selectedID: Take.ID? { selectedTarget?.id }

    var body: some View {
        let _ = Drawn.note("home")
        Group {
            if wide {
                NavigationSplitView(columnVisibility: $columns) {
                    history
                        .navigationTitle("History")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { visibilityButton }
                        .searchable(text: $finder.query, isPresented: $searching, prompt: "Search dictations")
                        .disabled(active)
                } detail: {
                    if let target = selectedTarget, store.take(target.id) != nil {
                        TakeView(id: target.id, foundWord: target.word).id(target)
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
                            TakeView(id: target.id, foundWord: target.word)
                        }
                }
            }
        }
        .background {
            Group {
                Button { search() } label: { EmptyView() }
                    .disabled(active)
                    .keyboardShortcut("f", modifiers: .command)
                Button {
                    if !active {
                        path = []
                        selectedTarget = nil
                        closeSearch()
                    }
                    Task { await dictation.toggle() }
                } label: { EmptyView() }
                .keyboardShortcut("r", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .sheet(isPresented: $showsNumbers) { NumbersView(stats: allNumbers) }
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
            if phase == .active {
                showLive()
            } else {
                Task { await dictation.cancelPress() }
                closeSearch()
                if hidden { selectedTarget = nil; path = [] }
            }
        }
        .onAppear { if finder.find == nil { startSearchOver() } }
        .onChange(of: dictation.isRecording) { _, recording in
            if recording { showLive() }
        }
        .onChange(of: dictation.recordingID) { stopped, running in
            settling = running == nil && dictation.continuingID == nil ? stopped : nil
            liesDown = settling != nil && !still
        }
        // A long one is written in the list, where its progress is.
        .task(id: settling) {
            guard settling != nil, (try? await Task.sleep(for: .seconds(ReedField.settling))) != nil else { return }
            liesDown = false
            guard (try? await Task.sleep(for: .seconds(2 - ReedField.settling))) != nil else { return }
            settling = nil
        }
        .onChange(of: dictation.interruptedToOpen, initial: true) { _, id in
            guard let id else { return }
            dictation.interruptedToOpen = nil
            // Covered text is opened by the person, never by itself.
            if !active, !hidden { select(id) }
        }
        .onChange(of: dictation.pendingSpotlightTakeID, initial: true) { _, id in
            guard let id else { return }
            dictation.pendingSpotlightTakeID = nil
            select(id)
        }
    }

    private func search() {
        guard !hidden else { return }
        path = []
        if wide { columns = .all }
        searching = true
    }

    private func closeSearch() {
        finder.query = ""
        searching = false
        startSearchOver()
    }

    /// The history is read on the first search, and forgotten when the search
    /// closes.
    private func startSearchOver() {
        finder.find = { [store, recall = TakeRecall()] in await recall.find($0, in: store.takes) }
    }

    /// A dictation that is going on is what the app shows, wherever it was
    /// started from: the Lock Screen, Control Center, the keyboard or Siri.
    /// Walk Mode stays, since it shows the same dictation.
    private func showLive() {
        guard let page = dictation.livePage else { return }
        closeSearch()
        showsSettings = false
        showsNumbers = false
        teachesVoice = false
        choosesFile = false
        shareItem = nil
        switch page {
        case .recorder:
            path = []
            selectedTarget = nil
        case let .take(id):
            let target = TakeNavigationTarget(id: id)
            if wide {
                if selectedID != id { selectedTarget = target }
            } else if path.last?.id != id {
                path = [target]
            }
        }
    }

    private func select(_ id: Take.ID, word: Int? = nil) {
        dictation.endHoldSession()
        let target = TakeNavigationTarget(id: id, word: word)
        if wide { selectedTarget = target } else { path = [target] }
    }

    private var recorder: some View {
        ZStack {
            if active || settles {
                ListeningPage(stopped: settling)
                    .transition(still ? .identity : .opacity.combined(with: .offset(y: 8)))
            } else if let result = dictation.stageResult, !searching, !hidden || !result.hasWords {
                EphemeralResult(take: result, share: { openShare(result) }).id(result.id)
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
                        // Down to the keyboard while it is open, so that no
                        // line of the list shows through the search field.
                        .ignoresSafeArea(.container, edges: .bottom)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(still || hidden ? nil : .smooth(duration: 0.24), value: active || settles)
        .background { NeutralSurface() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                whoIsHeard
            }
            // Nothing said yet is nothing to cover or to search.
            if !wide && !allVisibleTakes.isEmpty { visibilityButton }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSettings = true } label: {
                    Label("Settings", image: "il-settings")
                }.disabled(active)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if searching && !wide && !active {
                HStack {
                    TextField("Search dictations", text: $finder.query)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 52)
                        .floatingGlassCapsule(interactive: false)
                        .onAppear { searchFocused = true }
                    GlassCircle(tool: "il-close", label: "Close search", action: closeSearch)
                }
                .padding(16)
            } else {
                RecordingDock(
                    // Covered text is not found either.
                    search: allVisibleTakes.isEmpty || hidden ? nil : { search() },
                    openFile: { choosesFile = true },
                    openWalkMode: { showsWalkMode = true }
                )
            }
        }
    }

    @ToolbarContentBuilder private var visibilityButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                dictation.coverHistoryText.toggle()
                if hidden { selectedTarget = nil; closeSearch() }
            } label: {
                Label(hidden ? "Show text" : "Cover text", image: hidden ? "il-eye" : "il-eye-off")
            }
        }
    }

    /// What was dictated on all of the person's devices.
    private var allNumbers: RambleStatsSnapshot { dictation.statsSnapshot + devices.others }

    /// How much was dictated altogether, and the way to the days it was said on.
    @ViewBuilder private var numbers: some View {
        if allNumbers.totalWords > 0 {
            Button { showsNumbers = true } label: {
                Text(verbatim: NumbersPage.count(allNumbers.totalWords))
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .monospacedDigit()
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityHint(Text("Your numbers"))
        }
    }

    /// Who is heard, in words. A tap changes it, or teaches the voice first.
    private var whoIsHeard: some View {
        let onlyMe = dictation.isVoiceLockActiveForCurrentMicrophone
        return Button {
            if onlyMe {
                dictation.voiceLockEnabled = false
            } else if diarization.isReady, dictation.knowsVoice {
                dictation.voiceLockEnabled = true
            } else {
                teachesVoice = true
            }
        } label: {
            Text(onlyMe ? "Only me" : "Everyone here")
                .typeset(Bauspiel.Typography.label)
        }
        .disabled(active)
        .accessibilityLabel("Voice Lock")
        .accessibilityValue(Text(onlyMe ? "Only me" : "Everyone here"))
        .accessibilityInputLabels([Text(onlyMe ? "Only me" : "Everyone here"), Text("Voice Lock")])
        .accessibilityIdentifier("voice-lock")
    }

    @ViewBuilder private var history: some View {
        if !finder.isBlank && !hidden {
            SearchResults(results: finder.results, select: { select($0, word: $1) })
                .onChange(of: store.takes) { finder.lookAgain() }
        } else if takes.isEmpty {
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
                    if allVisibleTakes.contains(where: \.hasFlags) {
                        HStack(spacing: 8) {
                            filterChip("All", active: !flaggedOnly) { flaggedOnly = false }
                            filterChip("Flagged", active: flaggedOnly) { flaggedOnly = true }
                            Spacer(minLength: 0)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    if hidden {
                        Text("Text is covered. Tap a dictation to read it, or the eye to show all.")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    let _ = Drawn.note("days")
                    ForEach(TakeList.days(takes).reversed(), id: \.day) { group in
                        // The day is a row of its own: a pinned heading would
                        // lie over the words that scroll under it.
                        Section {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                DayHeading(day: group.day)
                                Spacer(minLength: 0)
                                // They count every dictation, so not beside a part of them.
                                if !flaggedOnly, group.takes.last?.id == takes.last?.id { numbers }
                            }
                            .id(group.day)
                            .listRowInsets(EdgeInsets(top: 28, leading: 16, bottom: 4, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            ForEach(group.takes.reversed()) { take in
                                historyRow(take, featured: !wide && take.id == store.takes.last?.id)
                                    .id(take.id)
                                    .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
                                    .listRowBackground(take.id == selectedID ? Bauspiel.Palette.soft : Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: store.takes.last?.id) {
                    // Up to the day's heading, not only to the new words. What
                    // comes from the watch does not move a page that is read.
                    guard let last = store.takes.last, last.fromWatch != true,
                          let today = TakeList.days(takes).last?.day else { return }
                    proxy.scrollTo(today, anchor: .top)
                }
            }
        }
    }

    private func filterChip(_ title: LocalizedStringKey, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .typeset(Bauspiel.Typography.smallLabel)
                .foregroundStyle(active ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(active ? Bauspiel.Palette.ink : Bauspiel.Palette.soft, in: Capsule())
                .frame(minHeight: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func historyRow(_ take: Take, featured: Bool) -> some View {
        let _ = Drawn.note("row")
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
                    ToolImage(name: "il-copy")
                        .foregroundStyle(Bauspiel.Palette.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Copy")
                .buttonStyle(.plain)
            }
        }
        .draggable(take.hasWords && !covered ? take.text : "")
        // Without the destructive role: the row would leave before the answer.
        .swipeActions(edge: .trailing) {
            Button { deleting = take.id } label: { Label("Delete", image: "il-delete") }
                .tint(.red)
        }
        .swipeActions(edge: .leading) {
            if !covered && take.hasWords {
                Button { openShare(take) } label: { Label("Share", image: "il-share") }
                    .tint(Bauspiel.Palette.ink)
            }
        }
        .contextMenu {
            if take.hasWords && !covered {
                Button { dictation.copy(take) } label: { Label("Copy", image: "il-copy") }
            }
            if !covered && (take.hasWords || store.audioURL(for: take) != nil) {
                Button { openShare(take) } label: { Label("Share", image: "il-share") }
            }
            Button(role: .destructive) { deleting = take.id } label: { Label("Delete", image: "il-delete") }
        }
        .asksToDelete(take, isPresented: Binding(
            get: { deleting == take.id }, set: { if !$0 { deleting = nil } }
        )) { delete(take) }
    }

    private func delete(_ take: Take) {
        if selectedID == take.id { selectedTarget = nil }
        dictation.delete(take.id)
    }

    private var empty: some View {
        ScrollView {
            Text("Tap and talk.")
                .typeset(Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)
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

/// The page of a dictation while it is spoken: the words as they are heard,
/// over the field that hears them.
struct ListeningPage: View {
    /// The take that has just stopped, while its reeds lie down.
    var stopped: Take.ID?

    @Environment(Dictation.self) private var dictation
    @State private var reeds = ReedMotion(size: .stage)
    /// The last words heard: they stay until the written ones take their place.
    @State private var heard = Words()

    private struct Words: Equatable {
        var settled = ""
        var tentative = ""
        var isEmpty: Bool { settled.isEmpty && tentative.isEmpty }
    }

    /// The field's part of the page.
    private static let share = 0.6
    /// The field's feet stand behind the buttons under the page.
    private static let under: CGFloat = 44

    private var phase: ReedField.Phase {
        switch dictation.phase {
        case .starting, .recording: .listening
        case .paused: .paused
        case .idle: .writing
        }
    }

    var body: some View {
        GeometryReader { page in
            VStack(spacing: 0) {
                words
                    .frame(maxWidth: 680)
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                ReedsView(motion: reeds, phase: phase) { [dictation] in dictation.loudness }
                    .frame(height: page.size.height * Self.share)
            }
            .frame(height: page.size.height + Self.under)
        }
        .onChange(of: said) { _, words in if dictation.phase != .idle { heard = words } }
    }

    @ViewBuilder private var words: some View {
        let words = current
        if !dictation.coverHistoryText && dictation.showWordsWhileTalking && !words.isEmpty {
            ScrollView {
                Text(LivePage.words(settled: words.settled, tentative: words.tentative))
                    .typeset(Bauspiel.Typography.words)
                    .inItsOwnDirection(words.settled + words.tentative)
                    .privacySensitive()
                    .padding(.vertical, 20)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        } else {
            Text(title)
                .typeset(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var current: Words {
        guard dictation.phase == .idle else { return said }
        let written = stopped.flatMap { dictation.store.take($0) }?.text ?? ""
        return written.isEmpty ? heard : Words(settled: written)
    }

    private var said: Words {
        let previous = dictation.continuingID.flatMap { dictation.store.take($0)?.text } ?? ""
        return Words(
            settled: TakeContinuation.joinText(existing: previous, addition: dictation.live?.settled ?? ""),
            tentative: dictation.live?.tentative ?? ""
        )
    }

    private var title: LocalizedStringKey {
        switch dictation.phase {
        case .idle: "Writing"
        case .paused: "Paused"
        case .starting: "Getting ready"
        case .recording: dictation.isVoiceLockActiveForCurrentMicrophone ? "Following your voice" : "Listening"
        }
    }
}

/// With "Keep dictations: Never" the finished text lives only in memory.
/// It stays until the next take starts or the person clears it. Text that
/// arrived by itself stays until it is cleared.
private struct EphemeralResult: View {
    let take: Take
    let share: () -> Void
    @Environment(Dictation.self) private var dictation

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text(take.text)
                    .typeset(Bauspiel.Typography.words)
                    .inItsOwnDirection(take.text)
                    .privacySensitive()
                    .textSelection(.enabled)
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(spacing: 12) { actions }
                }
            }.padding(24)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }

    @ViewBuilder private var actions: some View {
        Button("Copy") { dictation.copy(take) }.prominentGlassAction()
        Button("Share", action: share).typeset(Bauspiel.Typography.label).buttonStyle(.glass).controlSize(.large)
        Button("Clear") { dictation.clearStageResult() }.buttonStyle(.quiet)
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
                        Text(verbatim: flagCount.formatted())
                            .typeset(Bauspiel.Typography.meta)
                    }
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
            } else {
                Text(verbatim: standing)
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    /// The words, or what stands in their place while there are none.
    private var standing: String {
        switch take.state {
        case .written: isCovered ? String(localized: "Covered dictation") : take.text
        case .writing: WritingLine.label(for: dictation.progress[take.id])
        case .silent where dictation.staysUntilClosed(take):
            String(localized: "Your voice wasn’t heard") + "\n" + String(localized: "Here only until you close Ramble.")
        case .silent: take.leftOutByLock ? String(localized: "Your voice wasn’t heard") : String(localized: "No speech detected")
        case .failed: String(localized: "Audio saved, not written yet.")
        }
    }

    /// The row for VoiceOver: when, how many flags, and the words or their state.
    private var spoken: String {
        let flags = take.momentFlags?.count ?? 0
        return ([take.meta] + (flags > 0 ? [MomentFlag.title(count: flags)] : []) + [standing]).joined(separator: ", ")
    }
}

enum TakeList {
    struct Day {
        let day: Date
        let takes: [Take]
    }

    /// Dictations of one day, as they stand. The calendar is asked where a day
    /// begins and ends, not for each dictation: one of 23 or 25 hours, or one
    /// that begins at one o'clock, is a day like the others.
    nonisolated static func days(_ takes: [Take], calendar: Calendar = .current) -> [Day] {
        var groups: [Day] = []
        var hours: DateInterval?
        var standing: [Take] = []
        for take in takes {
            let time = take.recordedAt
            if let hours, hours.start <= time, time < hours.end {
                standing.append(take)
                continue
            }
            let day = calendar.dateInterval(of: .day, for: time)
                ?? DateInterval(start: calendar.startOfDay(for: time), duration: 0)
            if day.start == hours?.start {
                standing.append(take)
                continue
            }
            if let hours { groups.append(Day(day: hours.start, takes: standing)) }
            hours = day
            standing = [take]
        }
        if let hours { groups.append(Day(day: hours.start, takes: standing)) }
        return groups
    }

    nonisolated static func flagged(_ takes: [Take]) -> [Take] {
        takes.filter(\.hasFlags)
    }

    /// A heading starts with a capital, "Воскресенье, 20 декабря", also where
    /// weekdays are written small inside a sentence.
    nonisolated static func title(
        for day: Date, shortWeekday: Bool = false, calendar: Calendar = .current, now: Date = .now, locale: Locale = .current
    ) -> String {
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return day.formatted((sameYear
            ? Date.FormatStyle.dateTime.weekday(shortWeekday ? .abbreviated : .wide).day().month(.wide)
            : .dateTime.day().month(.wide).year()).locale(locale).startingALine)
    }
}

/// The day over its dictations, on one line in every language: a date is set
/// smaller than "Today", and its weekday gives way before a line breaks. Only
/// the accessibility sizes may take two lines.
private struct DayHeading: View {
    let day: Date
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(TakeList.title(for: day)).lineLimit(1)
            line(TakeList.title(for: day, shortWeekday: true))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityRepresentation { Text(TakeList.title(for: day)).accessibilityAddTraits(.isHeader) }
    }

    private func line(_ title: String) -> some View {
        let near = Calendar.current.isDateInToday(day) || Calendar.current.isDateInYesterday(day)
        return Text(title)
            .onest("Onest-SemiBold", size: near ? 34 : 24, relativeTo: near ? .largeTitle : .title2)
            .foregroundStyle(Bauspiel.Palette.ink)
    }
}

/// What a search found: each take around the first place the words are, the
/// found words on an ink block. Every take that holds all of them, newest
/// first; then those that come close. From the top, because the keyboard has
/// the bottom.
struct SearchResults: View {
    @Environment(TakeStore.self) private var store
    /// `nil` until the first answer.
    let results: RecallResults?
    let select: (Take.ID, Int?) -> Void

    var body: some View {
        ScrollView {
            if let results {
                if results.isEmpty { nothing } else { list(results) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var nothing: some View {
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

    private func list(_ results: RecallResults) -> some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(results.exact) { row($0) }
            if !results.related.isEmpty {
                Text("Similar")
                    .typeset(Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .padding(.horizontal, 16)
                    .padding(.top, results.exact.isEmpty ? 0 : 20)
                    .accessibilityAddTraits(.isHeader)
                ForEach(results.related) { row($0) }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private func row(_ match: RecallMatch) -> some View {
        let _ = Drawn.note("found")
        if let take = store.take(match.id) {
            Button { select(take.id, match.passage.wordsBefore) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Self.caption(take))
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .frame(minHeight: 28, alignment: .leading)
                    Self.marked(match.passage)
                        .typeset(Bauspiel.Typography.wordsSmall)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(5)
                        .textRenderer(FoundWordBlocks(ink: Bauspiel.Palette.ink))
                        .inItsOwnDirection(match.passage.text)
                        .privacySensitive()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .buttonStyle(RowStyle())
            .accessibilityLabel(Text(verbatim: [Self.caption(take), match.passage.text].joined(separator: ", ")))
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
    static func marked(_ passage: RecallPassage) -> Text {
        let snippet = passage.text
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
        for (index, match) in passage.matches.enumerated() where match.lowerBound >= cursor && !match.isEmpty {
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

/// The writing state's word, and how far a long file has come.
enum WritingLine {
    static func label(for progress: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let progress, progress > 0 else { return String(localized: "Writing") }
        let percent = min(99, max(1, Int((progress * 100).rounded(.down))))
        let done = (Double(percent) / 100).formatted(.percent.locale(locale))
        return String(localized: "Writing · \(done)")
    }
}

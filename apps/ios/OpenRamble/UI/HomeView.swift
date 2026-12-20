import OpenRambleKit
import SwiftUI
import UniformTypeIdentifiers

/// The recorder and the archive share a page. At regular width the archive
/// stays in the sidebar while the recorder or the selected take fills the page.
struct HomeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var path: [Take.ID] = []
    @State private var selectedID: Take.ID?
    @State private var searching = false
    @State private var showsSettings = false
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
    private var takes: [Take] { store.takes.filter { $0.id != dictation.recordingID } }

    var body: some View {
        Group {
            if wide {
                NavigationSplitView(columnVisibility: $columns) {
                    history
                        .navigationTitle("History")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { visibilityButton }
                        .searchable(text: $query, isPresented: $searching, prompt: "Search dictations")
                        .disabled(active)
                } detail: {
                    if let selectedID, store.take(selectedID) != nil {
                        TakeView(id: selectedID).id(selectedID)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("Done") { self.selectedID = nil }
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
                        .navigationDestination(for: Take.ID.self) { id in TakeView(id: id) }
                }
            }
        }
        .background {
            Group {
                Button("") { search() }
                    .disabled(active)
                    .keyboardShortcut("f", modifiers: .command)
                Button("") {
                    path = []
                    selectedID = nil
                    closeSearch()
                    Task { await dictation.toggle() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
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
                dictation.clearStageResult()
                if hidden { selectedID = nil; path = [] }
            }
        }
        .onChange(of: dictation.isRecording) { _, recording in
            guard recording else { return }
            closeSearch()
            if dictation.continuingID == nil { selectedID = nil; path = [] }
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

    private func select(_ id: Take.ID) {
        dictation.endHoldSession()
        if wide { selectedID = id } else { path = [id] }
    }

    private var recorder: some View {
        ZStack {
            if active {
                ListeningPage()
                    .transition(still ? .identity : .opacity.combined(with: .offset(y: 8)))
            } else if !hidden, dictation.keepDictations == .never, let result = dictation.stageResult {
                EphemeralResult(take: result, share: { openShare(result) })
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
                        // Keep the reflection underneath the dock visible.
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
        .background { NeutralSurface(recording: active, showsWave: true) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { voiceLock }
            if !wide { visibilityButton }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showsSettings = true } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }.disabled(active)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if searching && !wide && !active {
                HStack {
                    TextField("Search dictations", text: $query)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 52)
                        .floatingGlassCapsule(interactive: false)
                        .onAppear { searchFocused = true }
                    GlassCircle(tool: "ic-close", label: "Close search", action: closeSearch)
                }.padding(16)
            } else {
                RecordingDock(search: search, openFile: { choosesFile = true })
            }
        }
    }

    @ToolbarContentBuilder private var visibilityButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                dictation.coverHistoryText.toggle()
                if hidden { selectedID = nil; closeSearch() }
            } label: {
                Label(hidden ? "Show text" : "Cover text", systemImage: hidden ? "eye" : "eye.slash")
            }
        }
    }

    private var voiceLock: some View {
        let ready = dictation.isVoiceLockActiveForCurrentMicrophone
        let hasProfile = dictation.voiceLockProfileForActiveDevice?.isReady == true
        let title: LocalizedStringKey
        if ready {
            title = "Voice Lock"
        } else if dictation.voiceLockEnabled && diarization.isReady {
            title = dictation.voiceLockProfileForActiveDevice == nil && !dictation.voiceLockProfiles.isEmpty
                ? "Teach" : "Learning your voice"
        } else {
            title = "Voice Lock off"
        }
        return Button {
            if ready { showsSettings = true }
            else if hasProfile && diarization.isReady { dictation.voiceLockEnabled = true }
            else { teachesVoice = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: ready ? "lock.fill" : "lock.open")
                Text(title).typeset(Bauspiel.Typography.labelCompact).lineLimit(1)
            }
        }
        .disabled(active)
        .accessibilityLabel(ready ? "Voice Lock is on." : title)
    }

    @ViewBuilder private var history: some View {
        if !TakeSearch.terms(query).isEmpty && !hidden {
            SearchResults(query: query, select: select)
        } else if takes.isEmpty {
            if wide {
                Text("No dictations yet").foregroundStyle(Bauspiel.Palette.secondary)
            } else { empty }
        } else {
            ScrollViewReader { proxy in
                List {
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
                                .font(.custom("Onest", size: 34, relativeTo: .largeTitle).weight(.semibold))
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
        if selectedID == take.id { selectedID = nil }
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

private struct ListeningPage: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let live = dictation.live
        let settled = live?.settled ?? ""
        let tentative = live?.tentative ?? ""
        let previous = dictation.heldTake?.text ?? ""
        let hasText = !dictation.coverHistoryText && dictation.showWordsWhileTalking && !(previous + settled + tentative).isEmpty
        VStack(spacing: 20) {
            if hasText {
                ScrollView {
                    Text(LivePage.words(settled: TakeContinuation.joinText(existing: previous, addition: settled), tentative: tentative))
                        .typeset(Bauspiel.Typography.words)
                        .inItsOwnDirection(settled + tentative)
                        .privacySensitive()
                        .padding(.vertical, 20)
                }
                .defaultScrollAnchor(.bottom)
            } else {
                Text(dictation.phase == .starting ? "Getting ready" : dictation.isVoiceLockActiveForCurrentMicrophone ? "Checking your voice…" : "Listening")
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

/// When retention is Never, the finished text is available only until leaving.
private struct EphemeralResult: View {
    let take: Take
    let share: () -> Void
    @Environment(Dictation.self) private var dictation
    @State private var revealsSuppressed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if take.voiceLockSuppressed == true && !revealsSuppressed {
                    Text("Another voice")
                    Button("Show it anyway") { revealsSuppressed = true }.buttonStyle(.glass)
                } else {
                    Text(take.text)
                        .typeset(Bauspiel.Typography.words)
                        .inItsOwnDirection(take.text)
                        .privacySensitive()
                        .textSelection(.enabled)
                    HStack {
                        Button("Copy") { dictation.copy(take) }.prominentGlassAction()
                        Button("Share", action: share).buttonStyle(.glass).controlSize(.large)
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
                if take.voiceLockSuppressed == true {
                    Text("Another voice")
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Bauspiel.Palette.soft, in: Capsule())
                }
            }

            if take.voiceLockPartialFiltered == true && dictation.notifyWhenVoiceLeftOut {
                Text("Voice Lock left out another voice.").typeset(Bauspiel.Typography.meta)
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
                Text("No speech detected")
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

/// The writing state's word, and how far a long file has come.
enum WritingLine {
    static func label(for progress: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let progress, progress > 0 else { return String(localized: "Writing") }
        let percent = min(99, max(1, Int((progress * 100).rounded(.down))))
        let done = (Double(percent) / 100).formatted(.percent.locale(locale))
        return String(localized: "Writing · \(done)")
    }
}

import SwiftUI
import UniformTypeIdentifiers

/// The one page: your history, newest at the bottom by your thumb, and the
/// record control under it.
///
/// While you speak, the take is the newest line of the history and the voice
/// moves the meter above the stop block. While you search, only what was
/// found is on the page.
struct HomeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path: [Take.ID] = []
    @State private var showsSettings = false
    @State private var showsGuide = false
    @State private var choosesFile = false
    @State private var searching = false
    @State private var query = ""
    /// The take just kept, and when its words reached the clipboard.
    @State private var kept: Kept?
    @State private var shareItem: TakeShareItem?
    @FocusState private var searchFocused: Bool

    struct Kept: Equatable {
        let id: Take.ID
        let copiedAt: Date?
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                if searching, !TakeSearch.terms(query).isEmpty {
                    SearchResults(query: query)
                        .transition(.opacity)
                } else {
                    TakeList(
                        kept: kept,
                        onContinueInline: { id in
                            Task { await dictation.continueRecording(id) }
                        },
                        onContinueInDetail: { id in
                            endSearch()
                            path = [id]
                            Task { await dictation.continueRecording(id) }
                        },
                        onShare: openShare
                    )
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // An inset rather than a bar: the search field must ride above
            // the keyboard, and the history scrolls up from behind it.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 16) {
                    NoticeView()
                    if dictation.isRecording {
                        LiveSkyline(levels: dictation.levels)
                            .transition(.opacity)
                    }
                    if searching {
                        SearchBar(query: $query, focused: $searchFocused, close: endSearch)
                    } else {
                        RecordControls(
                            search: beginSearch,
                            openFile: { choosesFile = true },
                            guide: { showsGuide = true },
                            settings: { showsSettings = true }
                        )
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity)
                .background(Bauspiel.Palette.page)
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: dictation.isRecording)
            .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: searching)
            .background(Bauspiel.Palette.page)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Take.ID.self) { id in
                TakeView(id: id)
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showsGuide) {
                IOSFeatureGuideSheet()
            }
            .sheet(item: $shareItem) { item in
                TakeShareSheet(item: item)
            }
            .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.audio, .movie, .audiovisualContent]) { result in
                switch result {
                case let .success(url):
                    Task { await dictation.open(file: url) }
                case let .failure(error):
                    dictation.reportFilePickerFailure(error)
                }
            }
        }
        .sensoryFeedback(trigger: dictation.isRecording) { _, recording in
            recording ? .start : .stop
        }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
        .onChange(of: dictation.isRecording) { _, recording in
            // A take started from the Action button while searching.
            if recording {
                endSearch()
                kept = nil
            }
        }
        .onChange(of: dictation.lastWritten) { _, id in
            guard let id, store.take(id)?.hasWords == true else { return }
            // The row says it: kept, and the copy block shows the tick.
            let copied = dictation.notice == .copied
            if copied { dictation.dismissNotice() }
            kept = Kept(id: id, copiedAt: copied ? .now : nil)
        }
        .onChange(of: dictation.pendingSpotlightTakeID) { _, id in
            guard let id else { return }
            dictation.pendingSpotlightTakeID = nil
            endSearch()
            path = [id]
        }
    }

    private func beginSearch() {
        searching = true
        searchFocused = true
    }

    private func endSearch() {
        searchFocused = false
        searching = false
        query = ""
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

/// Your history, grouped by day, the newest take at the bottom.
struct TakeList: View {
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let kept: HomeView.Kept?
    var onContinueInline: (Take.ID) -> Void = { _ in }
    var onContinueInDetail: (Take.ID) -> Void = { _ in }
    var onShare: (Take) -> Void = { _ in }

    private var shown: [Take] {
        // Never display earlier dictations while a new recording is running.
        if dictation.isRecording { return [] }
        return store.takes.filter { $0.id != dictation.recordingID }
    }

    var body: some View {
        let takes = shown
        let live = dictation.live
        let continuingTake = dictation.isRecording ? dictation.continuingID.flatMap { store.take($0) } : nil
        let hasLiveWords = !(live?.settled ?? "").isEmpty || !(live?.tentative ?? "").isEmpty
        let showsLiveRow = dictation.isRecording && (hasLiveWords || continuingTake != nil || takes.isEmpty)
        if takes.isEmpty, !showsLiveRow {
            EmptyPage()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Self.days(takes), id: \.day) { group in
                        Text(Self.title(for: group.day))
                            .typeset(Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 16)
                            .padding(.top, 20)
                        ForEach(group.takes) { take in
                            NavigationLink(value: take.id) {
                                TakeRow(
                                    take: take,
                                    kept: kept?.id == take.id ? kept : nil,
                                    onContinueInline: { onContinueInline(take.id) },
                                    onContinueInDetail: { onContinueInDetail(take.id) },
                                    onShare: { onShare(take) }
                                )
                            }
                            .buttonStyle(RowStyle())
                            .id(take.id)
                        }
                    }
                    if showsLiveRow, case let .recording(since) = dictation.phase {
                        LiveRow(
                            since: since,
                            continuingTake: continuingTake,
                            settled: live?.settled ?? "",
                            tentative: live?.tentative ?? ""
                        )
                        .id("live")
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 16)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            // A new text size lays the list out afresh at the newest take:
            // kept across the change, the lazy stack's old row heights left
            // it scrolled past its end, a blank page.
            .id(dynamicTypeSize)
            // The first heading stays legible at the top scroll limit.
            .contentMargins(.top, 8, for: .scrollContent)
        }
    }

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

/// The take being spoken, as the newest line of the history: the words that
/// are settled in ink, the ones still being heard in grey.
private struct LiveRow: View {
    let since: Date
    var continuingTake: Take?
    let settled: String
    let tentative: String

    private var caption: String {
        if let base = continuingTake {
            let time = base.recordedAt.formatted(date: .omitted, time: .shortened)
            return String(localized: "\(time) · continuing")
        }
        return since.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        let existingPreview = continuingTake.map { TakeContinuation.existingTailPreview($0.text) } ?? ""
        let hasLive = !settled.isEmpty || !tentative.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            Text(caption)
                .typeset(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .frame(minHeight: 28, alignment: .leading)
            if !existingPreview.isEmpty {
                Text(existingPreview)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .inItsOwnDirection(existingPreview)
                    .padding(.top, 4)
            }
            if hasLive {
                Text(LivePage.words(settled: settled, tentative: tentative))
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .inItsOwnDirection(settled + tentative)
                    .privacySensitive()
                    .padding(.top, existingPreview.isEmpty ? 4 : 12)
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }
}

/// What a search found: each take around the first place the words are, the
/// found words on an ink block. Newest first, from the top, because the
/// keyboard has the bottom.
struct SearchResults: View {
    @Environment(TakeStore.self) private var store
    let query: String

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
                        NavigationLink(value: hit.take.id) {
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

/// Before the first take: two words and one line, just above the block.
struct EmptyPage: View {
    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            BrandMarkGlyph(size: 36)
                .padding(.bottom, 12)
            Text("Tap and talk.")
                .typeset(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text("Tap the dot and talk. Tap it again when you are done.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

/// One take in the history: its facts on one line, then its words.
struct TakeRow: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The state's sign grows with the words beside it.
    @ScaledMetric(relativeTo: .footnote) private var sign: CGFloat = 16
    let take: Take
    /// Set on the take just kept.
    var kept: HomeView.Kept?
    var onContinueInline: () -> Void = {}
    var onContinueInDetail: () -> Void = {}
    var onShare: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // One line of facts; at the largest sizes the state takes a line
            // of its own rather than breaking the time in two.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(take.meta)
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                if showsState {
                    HStack(spacing: 8) {
                        state
                        Spacer(minLength: 8)
                        if let kept, take.hasWords, take.voiceLockSuppressed != true {
                            HStack(spacing: 4) {
                                if dictation.canContinue(take) {
                                    ContinueBlock(action: onContinueInline)
                                        .padding(.vertical, -8)
                                }
                                CopyBlock(text: take.text, copiedAt: kept.copiedAt)
                                    .padding(.vertical, -8)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 28)
            content
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .contentShape(.rect)
        .contextMenu {
            if take.hasWords {
                Button { dictation.copy(take) } label: {
                    Label { Text("Copy") } icon: { Tool.image("ic-copy") }
                }
            }
            if dictation.canContinue(take) {
                Button { onContinueInDetail() } label: {
                    Label { Text("Continue Recording") } icon: { Sign.record.image(size: 18).renderingMode(.original) }
                }
            }
            if take.hasWords || store.audioURL(for: take) != nil {
                Button { onShare() } label: {
                    Label { Text("Share") } icon: { Tool.image("ic-share") }
                }
            }
        }
    }

    /// A written take says nothing beside its facts, unless it was just kept
    /// or has a continuation segment writing or waiting for retry.
    private var showsState: Bool {
        if take.pendingContinuation != nil { return true }
        if case .written = take.state { return kept != nil }
        return true
    }

    /// What the take is doing, beside its facts.
    @ViewBuilder private var state: some View {
        if dictation.isWritingContinuation(of: take.id) {
            WritingStatus(title: WritingLine.label(for: dictation.progress[take.id]))
        } else if take.pendingContinuation != nil {
            SignView(sign: .needsYou, size: sign)
            stateWord("Added")
        } else {
            switch take.state {
            case .written where kept != nil:
                SignView(sign: .done, size: sign)
                    .transition(reduceMotion ? .opacity : .scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                stateWord("Done")
            case .writing:
                WritingStatus(title: WritingLine.label(for: dictation.progress[take.id]))
            case .silent:
                stateWord("No speech detected", grey: true)
            case .failed:
                SignView(sign: .needsYou, size: sign)
                stateWord("Couldn’t write this dictation")
            case .written:
                EmptyView()
            }
        }
    }

    private func stateWord(_ word: LocalizedStringKey, grey: Bool = false) -> some View {
        stateWord(Text(word), grey: grey)
    }

    private func stateWord(_ word: Text, grey: Bool = false) -> some View {
        word
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(grey ? Bauspiel.Palette.grey : Bauspiel.Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch take.state {
        case .written:
            if take.voiceLockSuppressed == true {
                Text("Another voice")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            } else {
                Text(take.text)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .inItsOwnDirection(take.text)
                    .privacySensitive()
            }
        case .writing:
            // What the page showed when the take stopped, or arriving words
            // from a long file, in grey until the final words settle it.
            if let draft = dictation.drafts[take.id], !draft.isEmpty {
                Text(draft)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .inItsOwnDirection(draft)
            }
        case .silent:
            EmptyView()
        case .failed:
            HStack(alignment: .center, spacing: 12) {
                Text("Audio saved, not written yet.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                Spacer(minLength: 0)
                Button("Try again") { Task { await dictation.write(take.id) } }
                    .buttonStyle(.soft)
            }
            .padding(.top, 4)
        }
    }
}

/// Continues recording onto the just-kept take: the record sign
/// inside a matching soft square beside Copy.
struct ContinueBlock: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SignView(sign: .record, size: 16)
        }
        .buttonStyle(.iconBlock)
        .accessibilityLabel("Continue recording")
        .accessibilityHint("Records more audio onto the end of this take.")
    }
}

/// Copies a take's words; the done sign stands in the block for a
/// second after.
struct CopyBlock: View {
    let text: String
    var copiedAt: Date?
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            Clipboard.copy(text)
            show()
        } label: {
            ZStack {
                if copied {
                    SignView(sign: .done, size: 20)
                        .transition(reduceMotion ? .identity : .scale(scale: Bauspiel.Motion.doneScale))
                } else {
                    ToolImage(name: "ic-copy")
                }
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: copied)
        }
        .buttonStyle(.iconBlock)
        .accessibilityLabel(copied ? "Copied" : "Copy")
        .onAppear { if copiedAt != nil { show() } }
        .onChange(of: copiedAt) { _, at in if at != nil { show() } }
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
    }

    private func show() {
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
            copied = false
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

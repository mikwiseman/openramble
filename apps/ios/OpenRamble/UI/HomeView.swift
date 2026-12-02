import SwiftUI
import UniformTypeIdentifiers

/// The one page: everything you have said, newest at the bottom by your thumb,
/// and the Liquid Glass controls floating effortlessly above your words.
///
/// The page shows one thing at a time. At rest, your takes. While you speak,
/// only the words you are saying. While you search, only what was found.
struct HomeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path: [Take.ID] = []
    @State private var showsSettings = false
    @State private var choosesFile = false
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Namespace private var glass

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                if dictation.isRecording {
                    LivePage(live: dictation.live, levels: dictation.levels)
                        .transition(.opacity)
                } else if searching, !TakeSearch.terms(query).isEmpty {
                    SearchResults(query: query)
                        .transition(.opacity)
                } else {
                    TakeList()
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The glass floats over the words, which scroll beneath it. An
            // inset rather than a bar: a bar stays under the keyboard, and
            // the search field must ride above it.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 16) {
                    NoticeView()
                    if searching {
                        SearchBar(query: $query, focused: $searchFocused, glass: glass, close: endSearch)
                    } else {
                        RecordControls(
                            glass: glass,
                            search: beginSearch,
                            openFile: { choosesFile = true },
                            settings: { showsSettings = true }
                        )
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: dictation.isRecording)
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: searching)
            .background(Color(.systemBackground))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Take.ID.self) { id in
                TakeView(id: id)
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView()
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
            if recording { endSearch() }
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
}

/// The words of the take being spoken, as they are heard.
///
/// Before the first words the voice has the page to itself. When words come,
/// the voice moves down to make room, and the page rises line by line with the
/// newest words always just above it. Words that are settled are in full ink;
/// the ones still being heard are lighter and may change.
struct LivePage: View {
    let live: LiveWriting?
    let levels: [Float]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let settled = live?.settled ?? ""
        let tentative = live?.tentative ?? ""
        let hasWords = !settled.isEmpty || !tentative.isEmpty
        VStack(spacing: 0) {
            if hasWords {
                ScrollView {
                    Text(Self.words(settled: settled, tentative: tentative))
                        .font(Theme.words)
                        .lineSpacing(Theme.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.margin)
                        .padding(.vertical, 24)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .transition(.opacity)
            }
            VoiceView(levels: levels)
                .frame(height: hasWords ? 44 : 140)
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, hasWords ? 4 : 0)
                .frame(maxHeight: hasWords ? nil : .infinity)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: hasWords)
    }

    /// Settled words in full ink, the ones still being heard in light ink.
    static func words(settled: String, tentative: String) -> AttributedString {
        var kept = AttributedString(settled)
        kept.foregroundColor = .primary
        var heard = AttributedString((settled.isEmpty || tentative.isEmpty ? "" : " ") + tentative)
        heard.foregroundColor = .secondary
        return kept + heard
    }
}

/// Takes grouped by day, in the person's own serif words.
struct TakeList: View {
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var shown: [Take] {
        store.takes.filter { $0.id != dictation.recordingID }
    }

    var body: some View {
        let takes = shown
        if takes.isEmpty {
            EmptyPage()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 34) {
                    ForEach(Self.days(takes), id: \.day) { group in
                        VStack(alignment: .leading, spacing: 22) {
                            HStack(spacing: 10) {
                                Text(Self.title(for: group.day))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                Rectangle()
                                    .fill(Theme.hairline(for: colorScheme, increasedContrast: contrast == .increased))
                                    .frame(height: GlassTokens.Stroke.hairline)
                                    .accessibilityHidden(true)
                            }

                            ForEach(group.takes) { take in
                                NavigationLink(value: take.id) {
                                    TakeRow(take: take)
                                }
                                .buttonStyle(.plain)
                                .id(take.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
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

    nonisolated static func title(for day: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return day.formatted(sameYear
            ? .dateTime.weekday(.wide).day().month(.wide)
            : .dateTime.day().month(.wide).year())
    }
}

/// What a search found: each take around the first place the words are, with
/// the found words in full ink and the rest lighter. Newest first, from the
/// top, because the keyboard has the bottom.
struct SearchResults: View {
    @Environment(TakeStore.self) private var store
    let query: String

    var body: some View {
        let hits = TakeSearch.hits(for: query, in: store.takes)
        if hits.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Not in your takes.")
                    .font(Theme.display)
                Text("Every word you type has to be in the take, in any order.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, Theme.margin)
            .padding(.top, 32)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.takeSpacing) {
                    ForEach(hits) { hit in
                        NavigationLink(value: hit.take.id) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(Self.caption(hit.take))
                                    .font(Theme.caption)
                                    .foregroundStyle(.secondary)
                                Text(Self.marked(hit))
                                    .font(Theme.words)
                                    .lineSpacing(Theme.leading)
                                    .lineLimit(5)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(hit.snippet)
                    }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.vertical, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// "Monday, 9:41 PM · 0:12": a found take is not under its day's heading.
    static func caption(_ take: Take) -> String {
        let day = TakeList.title(for: Calendar.current.startOfDay(for: take.recordedAt))
        return "\(day), \(take.caption)"
    }

    static func marked(_ hit: TakeSearch.Hit) -> AttributedString {
        var text = AttributedString(hit.snippet)
        text.foregroundColor = .secondary
        for match in hit.matches {
            guard let lower = AttributedString.Index(match.lowerBound, within: text),
                  let upper = AttributedString.Index(match.upperBound, within: text) else { continue }
            text[lower..<upper].foregroundColor = .primary
        }
        return text
    }
}

/// Before the first take: serene typographic invitation.
struct EmptyPage: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsGuide = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "waveform")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                        .background(Theme.recessed(for: colorScheme), in: Circle())
                        .padding(.bottom, 4)
                        .accessibilityHidden(true)

                    Text("Say anything.")
                        .font(Theme.display)
                        .tracking(-0.7)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Tap the button and talk. Your words appear here as you say them, written on this iPhone, and are copied, ready to paste.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        showsGuide = true
                    } label: {
                        Label("Feature Guide", systemImage: "book.pages")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Theme.recessed(for: colorScheme), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
                .padding(.horizontal, Theme.margin)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .sheet(isPresented: $showsGuide) {
            IOSFeatureGuideSheet()
        }
    }
}

/// One take in the list: caption with one-tap Copy pill and editorial serif body.
struct TakeRow: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let take: Take
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                Text(take.caption)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if take.hasWords {
                    Button {
                        dictation.copy(take)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1200))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(copied ? Theme.success : .secondary)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 28, height: 28)
                            .background(
                                copied
                                    ? Theme.success.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                    : Theme.recessed(for: colorScheme),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy")
                }
            }

            content
                .transition(.arriving(reduceMotion: reduceMotion))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .animation(.smooth(duration: 0.45), value: take.state)
        .contextMenu {
            if take.hasWords {
                Button("Copy", systemImage: "doc.on.doc") { dictation.copy(take) }
                ShareLink(item: take.text) {
                    Label("Share Text", systemImage: "square.and.arrow.up")
                }
            }
            if let audio = store.audioURL(for: take) {
                ShareLink(item: audio, preview: SharePreview("OpenRamble · \(take.caption)")) {
                    Label("Share Audio", systemImage: "waveform")
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch take.state {
        case .written:
            Text(take.text)
                .font(Theme.words)
                .lineSpacing(Theme.leading)
                .lineLimit(8)
                .foregroundStyle(.primary)
        case .writing:
            if let draft = dictation.drafts[take.id] {
                // What the page showed when the take stopped, or arriving words
                // from a long file, in light ink until the final words settle it.
                VStack(alignment: .leading, spacing: 6) {
                    if let progress = dictation.progress[take.id] {
                        WritingLine(progress: progress)
                    }
                    Text(draft)
                        .font(Theme.words)
                        .lineSpacing(Theme.leading)
                        .lineLimit(8)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Writing. \(draft)")
                }
            } else {
                WritingLine(progress: dictation.progress[take.id])
            }
        case .silent:
            Text("No words heard.")
                .font(Theme.words.italic())
                .foregroundStyle(.tertiary)
        case .failed:
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Not written.")
                    .font(Theme.words.italic())
                    .foregroundStyle(.secondary)
                Button("Try again") { Task { await dictation.write(take.id) } }
                    .font(.callout.weight(.medium))
            }
        }
    }
}

/// "Writing", breathing quietly while the engine works.
struct WritingLine: View {
    var progress: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label = Self.label(for: progress)
        Text(label)
            .font(Theme.words.italic().monospacedDigit())
            .foregroundStyle(.secondary)
            .phaseAnimator([0.35, 0.9]) { view, opacity in
                view.opacity(reduceMotion ? 0.6 : opacity)
            } animation: { _ in
                .easeInOut(duration: 0.8)
            }
    }

    static func label(for progress: Double?) -> String {
        guard let progress, progress > 0 else { return "Writing…" }
        let percent = min(99, max(1, Int((progress * 100).rounded(.down))))
        return "Writing… \(percent)%"
    }
}

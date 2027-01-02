import DictationAudio
import DictationCore
import Foundation

/// A part of the list, with its name above it.
struct ListPart: Identifiable, Equatable {
    enum Kind: Hashable {
        case pinned, today, yesterday
        case day(Date)
        /// What comes close to a search, the closest first.
        case similar

        var title: String {
            switch self {
            case .pinned: L10n.tr("Pinned")
            case .today: L10n.tr("Today")
            case .yesterday: L10n.tr("Yesterday")
            case let .day(day): ListPart.name(of: day)
            case .similar: L10n.tr("Similar")
            }
        }
    }

    let kind: Kind
    var items: [LibraryItem]

    var id: Kind { kind }

    var title: String { kind.title }

    /// "Monday, 21 December", and the year where it is another one.
    static func name(of day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let isThisYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        let style = Date.FormatStyle.dateTime.day().month(.wide)
        let whole = isThisYear ? style.weekday(.wide) : style.year()
        return day.formatted(whole.locale(L10n.shared.language.locale))
    }
}

/// One row of the list: the name of a part, or something that was said.
///
/// The names are rows among the others and not headers of sections. Before
/// macOS 27 the table opens each section by itself, and each one costs more the
/// longer the list is: with a year of days the window came after seconds.
enum ListLine: Identifiable, Equatable {
    case heading(ListPart.Kind)
    case item(LibraryItem)

    enum ID: Hashable {
        case heading(ListPart.Kind)
        case item(UUID)
        case resultHeading(ListPart.Kind)
        case result(UUID)
    }

    /// A search result can return far down the list when the search ends.
    /// Moving the same row there makes the table reenter its delegate.
    var resultID: ID {
        switch self {
        case let .heading(kind): .resultHeading(kind)
        case let .item(item): .result(item.id)
        }
    }

    var id: ID {
        switch self {
        case let .heading(kind): .heading(kind)
        case let .item(item): .item(item.id)
        }
    }

    /// What is said, or `nil` for a heading.
    var item: LibraryItem? {
        if case let .item(item) = self { item } else { nil }
    }
}

/// What the list shows. It is worked out once and kept until something it is
/// made of changes: twenty thousand dictations are not sorted for a pointer
/// that moves.
struct ListContents: Equatable {
    var parts: [ListPart] = []
    /// Recordings that began in one minute with another. They say the second.
    var saysSeconds: Set<UUID> = []

    var isEmpty: Bool { parts.isEmpty }
    /// From the first row to the last.
    var order: [UUID] { parts.flatMap { $0.items.map(\.id) } }
    /// The same with the names of the parts, as the rows stand.
    var lines: [ListLine] { parts.flatMap { [.heading($0.kind)] + $0.items.map(ListLine.item) } }
}

/// The rules of the list.
enum ListIndex {
    /// Pinned first, then the days, the newest first, then what is similar to a
    /// search. A pinned dictation is not shown a second time under its day.
    /// - Parameter found: what holds the words of a search, or `nil` to show
    ///   everything.
    static func contents(
        dictations: [HistoryEntry],
        recordings: [MeetingRecordingMetadata],
        scope: LibraryScope = .all,
        found: Set<UUID>? = nil,
        similar: [UUID] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ListContents {
        var said = scope == .recordings ? [] : dictations
        var recorded = scope == .dictations ? [] : recordings
        let close = closest(similar, dictations: said, recordings: recorded)
        if let found {
            said = said.filter { found.contains($0.id) }
            recorded = recorded.filter { found.contains($0.id) }
        }
        said = newestFirst(said) { $0.date }
        recorded = newestFirst(recorded) { $0.startedAt }

        var pinned: [LibraryItem] = []
        var days: [ListPart] = []
        var startOfDay = Date.distantFuture
        for item in merged(said, recorded) {
            if case let .dictation(entry) = item, entry.isKept {
                pinned.append(item)
                continue
            }
            // The calendar is asked once for a day, not once for a row.
            if days.isEmpty || item.date < startOfDay {
                startOfDay = calendar.startOfDay(for: item.date)
                days.append(ListPart(kind: kind(of: startOfDay, now: now, calendar: calendar), items: []))
            }
            days[days.count - 1].items.append(item)
        }

        var contents = ListContents()
        if !pinned.isEmpty { contents.parts.append(ListPart(kind: .pinned, items: pinned)) }
        contents.parts += days
        if !close.isEmpty { contents.parts.append(ListPart(kind: .similar, items: close)) }
        contents.saysSeconds = ofOneMinute(recorded, calendar: calendar)
        return contents
    }

    private static func kind(of day: Date, now: Date, calendar: Calendar) -> ListPart.Kind {
        if calendar.isDate(day, inSameDayAs: now) { return .today }
        if let before = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: before) {
            return .yesterday
        }
        return .day(day)
    }

    /// The store keeps them in this order already, so mostly nothing is sorted.
    private static func newestFirst<Thing>(_ things: [Thing], _ date: (Thing) -> Date) -> [Thing] {
        let isInOrder = zip(things, things.dropFirst()).allSatisfy { date($0) >= date($1) }
        return isInOrder ? things : things.sorted { date($0) > date($1) }
    }

    private static func merged(_ said: [HistoryEntry], _ recorded: [MeetingRecordingMetadata]) -> [LibraryItem] {
        var items: [LibraryItem] = []
        items.reserveCapacity(said.count + recorded.count)
        var next = 0
        for entry in said {
            while next < recorded.count, recorded[next].startedAt > entry.date {
                items.append(.recording(recorded[next]))
                next += 1
            }
            items.append(.dictation(entry))
        }
        items += recorded[next...].map(LibraryItem.recording)
        return items
    }

    private static func closest(
        _ ids: [UUID], dictations: [HistoryEntry], recordings: [MeetingRecordingMetadata]
    ) -> [LibraryItem] {
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        var items: [UUID: LibraryItem] = [:]
        for entry in dictations where wanted.contains(entry.id) { items[entry.id] = .dictation(entry) }
        for recording in recordings where wanted.contains(recording.id) { items[recording.id] = .recording(recording) }
        return ids.compactMap { items[$0] }
    }

    /// They stand one after another, so only neighbours are compared.
    private static func ofOneMinute(_ recorded: [MeetingRecordingMetadata], calendar: Calendar) -> Set<UUID> {
        var same: Set<UUID> = []
        for (later, earlier) in zip(recorded, recorded.dropFirst())
        where calendar.isDate(later.startedAt, equalTo: earlier.startedAt, toGranularity: .minute) {
            same.insert(later.id)
            same.insert(earlier.id)
        }
        return same
    }

    // MARK: - Choosing

    /// The page for what was chosen in the list, or `nil` to stay. A list lets
    /// go of its choice when another page opens or a search leaves the row out,
    /// and neither is a wish to leave. Nor is the part of the choice that a
    /// table reports which has not made all its rows yet.
    static func page(choosing ids: Set<UUID>, from page: WindowPage, isFilling: Bool = false) -> WindowPage? {
        if isFilling, ids.isStrictSubset(of: page.chosen) { return nil }
        return ids.isEmpty || ids == page.chosen ? nil : .said(ids)
    }

    /// What a plain click on a row asks for beside opening it. The list says
    /// nothing of a second click, nor of one on the row that is open already.
    enum Click: Equatable {
        case name
        case putTheListAway
    }

    static func click(_ count: Int, on row: UUID, from page: WindowPage, isOverThePage: Bool) -> Click? {
        // There the first click takes the list away, and a second one has no
        // row to fall on.
        if isOverThePage { return row == page.open ? .putTheListAway : nil }
        return count == 2 ? .name : nil
    }

    /// Which of these the library holds no more.
    static func gone(
        _ ids: Set<UUID>, dictations: [HistoryEntry], recordings: [MeetingRecordingMetadata], live: UUID?
    ) -> Set<UUID> {
        var left = ids
        if let live { left.remove(live) }
        for recording in recordings where !left.isEmpty { left.remove(recording.id) }
        guard !left.isEmpty else { return left }
        for entry in dictations {
            left.remove(entry.id)
            if left.isEmpty { break }
        }
        return left
    }

    // MARK: - Words

    /// The start of what was said, in one line. A row has no room for more, and
    /// an hour of words is not laid out to show five of them.
    static func line(of text: String) -> String {
        text.prefix(160).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// How much of the row a covered line takes: longer words, a longer bar.
    static func coveredShare(of text: String) -> Double {
        let count = min(90, max(12, text.prefix(90).count))
        return min(0.92, 0.45 + Double(count) / 180)
    }

    /// What stands in the list when it has no rows, or `nil` where nothing has
    /// to be said.
    static func note(query: String, hasAnswer: Bool, isEmpty: Bool, scope: LibraryScope) -> String? {
        guard isEmpty else { return nil }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty {
            return scope == .recordings ? L10n.mac("No recordings yet") : L10n.tr("No dictations yet")
        }
        guard hasAnswer else { return nil }
        switch scope {
        case .all: return L10n.tr("Nothing found")
        case .dictations: return L10n.mac("No dictations with “%@”.", words)
        case .recordings: return L10n.mac("No recordings with “%@”.", words)
        }
    }
}

/// What a search finds beside what was said: a setting, or something the
/// dictionary writes.
enum ListFind: Hashable, Identifiable {
    /// An entry in Settings search opens either a setting or a named row of Help.
    enum Hit: Hashable {
        case row(Setting)
        case situation(Situation)

        var group: SettingsGroup {
            if case let .row(setting) = self { return setting.group }
            return .dictation
        }
        var title: String {
            switch self {
            case let .row(setting): setting.title
            case let .situation(item): item.title
            }
        }
    }
    case setting(Hit)
    static func setting(_ setting: Setting) -> Self { .setting(.row(setting)) }
    case word(String)

    var id: Self { self }

    var title: String {
        switch self {
        case let .setting(setting): setting.title
        case let .word(written): written
        }
    }

    /// Where it is.
    var place: String {
        switch self {
        case .setting(.situation): L10n.mac("Try it")
        case .setting(.row): L10n.tr("Settings")
        case .word: L10n.tr("Dictionary")
        }
    }

    /// So many stand above what was said, which is what a search is mostly for, until somebody asks
    /// for all of them.
    static let atFirst = 5

    /// Settings first, then the dictionary, and no more than `most`.
    static func matching(
        _ query: String, words: [DictionaryReplacement], snippets: [VoiceSnippet],
        scope: LibraryScope = .all,
        showsReadsMyLips: Bool = true,
        showsLearnMyLips: Bool = true,
        showsForgetLips: Bool = false,
        most: Int = atFirst
    ) -> [ListFind] {
        // A setting or a word is neither kind. Return should open a matching row.
        guard scope == .all else { return [] }
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return [] }
        func holds(_ text: String) -> Bool {
            text.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        var finds = Setting.matching(
            query,
            showsReadsMyLips: showsReadsMyLips,
            showsLearnMyLips: showsLearnMyLips,
            showsForgetLips: showsForgetLips
        ).prefix(most).map { ListFind.setting(.row($0)) }
        // Keep exact setting names first, and make a situation reachable without expanding the list.
        if wanted.count >= 2, most > 0 {
            let rows = Situation.rows(voices: true, systemAudio: SystemAudioAvailability.isSupported,
                                      controls: VoiceControlSheet.menuTitle(for: L10n.shared.language) != nil)
            let entries = rows.map { row in
                SettingsFinder.Entry(id: row, title: row.title, keywords: row.searchWords)
            }
            let matches = SettingsFinder.matching(wanted, in: entries)
            let offset = min(1, finds.count)
            finds.insert(contentsOf: matches.prefix(2).map { .setting(.situation($0)) }, at: offset)
            if finds.count > most { finds.removeLast(finds.count - most) }
        }
        var known = Set(finds)
        func add(_ written: String) {
            let find = ListFind.word(ListIndex.line(of: written))
            if known.insert(find).inserted { finds.append(find) }
        }
        for word in words where finds.count < most {
            if holds(word.written) || holds(word.spoken) { add(word.written) }
        }
        for snippet in snippets where finds.count < most {
            if holds(snippet.trigger) || holds(snippet.expansion) { add(snippet.expansion) }
        }
        return finds
    }
}

/// What one row says, on the screen and to a screen reader.
struct RowWords: Equatable {
    /// What was said, or the name of a recording. `nil` when a bar covers it.
    let head: String?
    /// The head is about the words and is not one of them.
    let isHeadQuiet: Bool
    /// The place a search found, with its words marked.
    let marks: RecallPassage?
    let time: String
    /// The app it went to, or how long a recording is.
    let place: String?
    let placeSymbol: String?
    /// It ended badly, or a side of it was never heard.
    let warning: String?
    let spokenName: String
    let spokenValue: String

    init(_ entry: HistoryEntry, passage: RecallPassage? = nil, isCovered: Bool) {
        let line = entry.text.isEmpty ? entry.wordlessTitle : ListIndex.line(of: entry.text)
        head = isCovered ? nil : line
        isHeadQuiet = entry.text.isEmpty
        marks = isCovered ? nil : passage
        time = Self.time(of: entry.date)
        let app = entry.appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        place = app.isEmpty ? nil : app
        placeSymbol = nil
        warning = nil
        spokenName = L10n.tr("Dictation")
        // Enough of the sentence to tell two rows apart, and not a word of it
        // aloud while the words are covered.
        let words = isCovered ? L10n.tr("Hidden dictation") : passage?.text ?? line
        spokenValue = Self.list([
            words,
            RecordingTime.moment(entry.date),
            Self.length(entry.durationSeconds).map { RecordingTime.spoken($0) },
            entry.isKept ? L10n.tr("Pinned") : nil,
            entry.isHeldForReview ? L10n.tr("Not pasted.") : nil,
            // The name of an app can be long, so it comes last.
            place,
        ])
    }

    init(
        _ recording: MeetingRecordingMetadata, passage: RecallPassage? = nil, isCovered: Bool,
        saysSeconds: Bool = false, importLine: String? = nil
    ) {
        let kind = RecordingsPlaceholder.kind(of: recording)
        // A name tells as much as the words do, so it is covered with them.
        let isNameCovered = isCovered && recording.title != nil
        head = isNameCovered ? nil : recording.title ?? kind
        isHeadQuiet = false
        // Found by its name alone, a recording has no place to show.
        marks = isCovered || passage?.matches.isEmpty != false ? nil : passage
        time = Self.time(of: recording.startedAt, saysSeconds: saysSeconds)
        place = RecordingTime.brief(recording.duration)
        placeSymbol = recording.captureKind == .screen ? "display" : "waveform"
        let endNote = RecordingsPlaceholder.endNote(for: recording.endReason)
        let lossNote = RecordingsPlaceholder.degradedNote(for: recording)
        warning = endNote ?? lossNote
        spokenName = isNameCovered ? RecordingTime.moment(recording.startedAt) : RecordingTime.title(of: recording)
        spokenValue = Self.list([
            kind,
            RecordingTime.spoken(recording.duration),
            RecordingTime.moment(recording.startedAt),
            importLine,
            marks?.text,
            endNote,
            lossNote,
        ])
    }

    /// How long a dictation was, where that is known.
    static func length(_ seconds: Double?) -> Double? {
        guard let seconds, seconds.isFinite, seconds > 0, seconds < Double(Int32.max) else { return nil }
        return max(1, seconds.rounded())
    }

    static func time(of date: Date, saysSeconds: Bool = false) -> String {
        let style = Date.FormatStyle.dateTime.hour().minute().locale(L10n.shared.language.locale)
        return date.formatted(saysSeconds ? style.second() : style).withSpacesInSight
    }

    private static func list(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.joined(separator: ", ")
    }
}

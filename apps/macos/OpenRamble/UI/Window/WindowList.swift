import AppKit
import Combine
import DictationCore
import SwiftUI

/// What the list shows now, and the name that is being written in it. A row
/// reads only what is about itself, so a pointer that moves draws two rows and
/// not the list.
@MainActor
@Observable
final class ListModel {
    private(set) var contents = ListContents()
    /// The rows of it, kept because the rows are asked for more often than the
    /// list is sorted.
    private(set) var lines: [ListLine] = []
    private(set) var showsResults = false
    private(set) var scope = LibraryScope.all

    func rowID(_ id: UUID) -> ListLine.ID { showsResults ? .result(id) : .item(id) }

    /// Where a search found its words, by item.
    private(set) var passages: [UUID: RecallPassage] = [:]
    private(set) var finds: [ListFind] = []
    /// It found more of them, which wait behind a button.
    private(set) var hidesFinds = false
    /// The search for which all of them are asked for.
    @ObservationIgnored private var asksForAll: String?

    func showAllFinds(_ state: AppState, _ window: WindowModel) {
        asksForAll = window.search.query
        lookBesideTheList(state, window)
    }

    /// The recording that is being named, and its name so far.
    private(set) var naming: UUID?
    /// Which naming this is. The same recording can be named again before the
    /// first field is gone, and that one ends only its own.
    private(set) var turn = 0
    var name = ""

    /// What the pointer is on.
    var hovered: UUID?
    var hoveredFind: ListFind?

    func forgetThePointer() {
        hovered = nil
        hoveredFind = nil
    }

    /// How often the table let go of what is chosen.
    private(set) var lapses = 0
    func keepTheChoice() { lapses += 1 }

    /// The rows of the table that are chosen, when it has `count` of them. What
    /// a search finds elsewhere, the recording that runs, and any note stand
    /// above the lines. Returns empty when the table has not yet expanded all
    /// chosen rows, so a partial choice cannot overwrite the page's selection.
    func rows(of chosen: Set<UUID>, live: UUID?, among count: Int, showsAllRows: Bool) -> IndexSet {
        let shown = showsAllRows ? lines.count : min(lines.count, 44)
        guard count >= shown else { return IndexSet() }
        let first = count - shown
        var rows = IndexSet()
        for index in 0..<shown {
            if let id = lines[index].item?.id, chosen.contains(id) { rows.insert(first + index) }
        }
        if let live, chosen.contains(live) {
            let liveRow = finds.isEmpty ? 0 : finds.count + (hidesFinds ? 2 : 1)
            if liveRow < count { rows.insert(liveRow) }
        }
        return rows.count == chosen.count ? rows : IndexSet()
    }

    /// The item the list itself opened: it is in sight already.
    @ObservationIgnored var openedHere: UUID?

    func sort(_ state: AppState, _ window: WindowModel) {
        scope = window.scope
        contents = window.listContents(of: state.history, state.recordings)
        lines = contents.lines
        let results = window.search.results
        showsResults = results != nil
        let matches = (results?.exact ?? []) + (results?.related ?? [])
        passages = Dictionary(matches.map { ($0.id, $0.passage) }, uniquingKeysWith: { first, _ in first })
        // A row that a search took away is not told that the pointer left it,
        // and it would come back lit.
        if let hovered, !contents.order.contains(hovered) { self.hovered = nil }
    }

    func lookBesideTheList(_ state: AppState, _ window: WindowModel) {
        let all = ListFind.matching(
            window.search.query,
            words: state.replacements,
            snippets: state.snippets,
            scope: window.scope,
            showsReadsMyLips: state.showsReadsMyLipsSetting,
            showsLearnMyLips: state.showsLearnMyLipsSetting,
            showsForgetLips: state.showsForgetLearnedLipsSetting,
            most: .max
        )
        finds = asksForAll == window.search.query ? all : Array(all.prefix(ListFind.atFirst))
        hidesFinds = finds.count < all.count
        if let hoveredFind, !finds.contains(hoveredFind) { self.hoveredFind = nil }
    }

    func beginNaming(_ recording: MeetingRecordingMetadata, in state: AppState) {
        guard naming != recording.id else { return }
        // The name that is being written elsewhere is kept, as after a click.
        finishNaming(turn, in: state)
        name = recording.title ?? ""
        naming = recording.id
        turn += 1
    }

    func finishNaming(_ turn: Int, in state: AppState) {
        // Escape took the field away, and with it the name.
        guard turn == self.turn, let id = naming else { return }
        naming = nil
        state.renameRecording(id, title: name)
    }

    func cancelNaming() { naming = nil }

    /// Return in the search field opens the first thing that was found, as a
    /// click on it does. Pressed before the answer is here, it waits for it.
    func openFirst(
        _ state: AppState, _ window: WindowModel, _ player: RecordingPlayer, then: @escaping @MainActor () -> Void
    ) {
        let from = window.page
        window.search.whenAnswered { [weak self] in
            // A choice made while the search was running takes precedence over Return.
            guard let self, window.page == from else { return }
            lookBesideTheList(state, window)
            if let find = finds.first {
                window.open(find)
            } else {
                sort(state, window)
                guard let id = contents.parts.first?.items.first?.id else { return }
                window.open(id)
                openWhereItWasSaid(state, window, player)
                then()
            }
            window.putListAway()
        }
    }

    /// A recording that was found by its words opens at them, ready to play.
    func openWhereItWasSaid(_ state: AppState, _ window: WindowModel, _ player: RecordingPlayer) {
        guard !state.coverHistoryText, let id = window.page.open, let start = passages[id]?.startSeconds,
              state.recordings.contains(where: { $0.id == id }), player.load(id, from: state)
        else { return }
        player.seek(to: start)
    }
}

extension RecordingPlayer {
    /// Loads the sound of what was said, unless it is loaded. False when there
    /// is nothing to play.
    func load(_ id: UUID, from state: AppState) -> Bool {
        guard id != state.liveRecording?.id else { return false }
        if let recording = state.recordings.first(where: { $0.id == id }) {
            load(
                id: id,
                url: state.recordingAudioURL(id),
                videoURL: recording.captureKind == .screen ? state.recordingVideoURL(id) : nil
            )
        } else if let entry = state.history.first(where: { $0.id == id }), let url = state.historyAudioURL(for: entry) {
            load(id: id, url: url)
        } else {
            return false
        }
        return duration > 0
    }
}

extension WindowModel {
    /// Whether Record lies at the foot of the list. Some pages have none, and on the page of the
    /// recording that runs it is the dock.
    func hasRecordOnTheList(_ state: AppState, _ shape: WindowShape) -> Bool {
        guard page.hasRecordButton else { return false }
        guard shape.isListBeside, let live = state.liveRecording?.id else { return true }
        return page.open != live
    }

    /// The list as the tabs and the search leave it.
    func listContents(of dictations: [HistoryEntry], _ recordings: [MeetingRecordingMetadata]) -> ListContents {
        ListIndex.contents(
            dictations: dictations,
            recordings: recordings,
            scope: scope,
            found: search.results.map { Set($0.exact.map(\.id)) },
            similar: search.results?.related.map(\.id) ?? []
        )
    }

    /// What is chosen and still in the list. One thing that is open is meant
    /// also when a search leaves it out; of several, only those in sight are.
    func shownChoice(in state: AppState) -> Set<UUID> {
        let chosen = page.chosen
        guard chosen.count > 1 else { return chosen }
        return chosen.intersection(listContents(of: state.history, state.recordings).order)
    }

    /// Deletes what was said. What stood next to it in the list takes its place
    /// on the sheet. Whatever could not be deleted stays there, and so does the
    /// recording that runs.
    func delete(_ ids: Set<UUID>, in state: AppState, player: RecordingPlayer) {
        let order = listContents(of: state.history, state.recordings).order
        state.deleteHistoryEntries(ids)
        let recordings = state.recordings.map(\.id).filter { ids.contains($0) && $0 != state.liveRecording?.id }
        if !recordings.isEmpty { state.trashRecordings(Set(recordings)) }

        if let heard = player.loadedID, !whatIsGone(of: [heard], from: state).isEmpty { player.unload() }
        forgetWhatIsGone(from: state, order: order)
    }

    /// What left the library leaves the sheet as well, whoever deleted it.
    /// `order` is the list as it was.
    func forgetWhatIsGone(from state: AppState, order: @autoclosure () -> [UUID]) {
        let gone = whatIsGone(of: page.chosen.union(place.before.chosen), from: state)
        guard !gone.isEmpty else { return }
        forget(gone, next: LibraryIndex.neighbour(to: gone, in: order()))
    }

    private func whatIsGone(of ids: Set<UUID>, from state: AppState) -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        return ListIndex.gone(ids, dictations: state.history, recordings: state.recordings, live: state.liveRecording?.id)
    }
}

/// Everything that was said, the running recording first. What a search finds
/// elsewhere in the window stands above it.
struct WindowList: View {
    /// Free at the end for Record, which reaches 64 points up from the edge, and for the air over it.
    static let end: CGFloat = 96
    /// The same where nothing lies there.
    static let bareEnd: CGFloat = 24

    var state: AppState
    let window: WindowModel
    let player: RecordingPlayer
    let list: ListModel
    let focus: FocusState<ListFocus?>.Binding
    @Environment(\.windowShape) private var shape

    // While the table refills after a filter change, it can report only part of a choice.
    private enum Contents: Equatable {
        case library(LibraryScope), matches(LibraryScope)
    }

    private var current: Contents? {
        guard !list.lines.isEmpty else { return nil }
        return list.showsResults ? .matches(list.scope) : .library(list.scope)
    }

    @State private var expanded: Contents?
    /// The table has these rows, and everything among them that is chosen. Before that it knows
    /// only a part of a choice.
    @State private var filled: Contents?

    var body: some View {
        let contents = current
        let showsAllRows = contents != nil && expanded == contents
        ScrollViewReader { reader in
            List(selection: Binding(get: { window.page.chosen }, set: { choose($0) })) {
                ListRows(state: state, window: window, player: player, list: list, showsAllRows: showsAllRows)
            }
            // It looks as .sidebar does here. With that one macOS goes through all
            // rows by itself, and a long list takes seconds to open.
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 10)
            // The table makes no row lower than 32 points, or 40 where the icons
            // of sidebars are large in System Settings. A heading is 34.
            .environment(\.sidebarRowSize, .small)
            .background(TendsTheTable(
                state: state, window: window, list: list,
                showsAllRows: showsAllRows, hasFilled: { filled = contents }
            ))
            .safeAreaInset(edge: .top, spacing: 0) { ListStart(state: state, list: list) }
            .safeAreaInset(edge: .bottom, spacing: 0) { ListEnd(state: state, window: window) }
            .mask { ListEdges(state: state, window: window) }
            // A row that goes away with the list is not told that the pointer
            // left it.
            .onHover { isOver in if !isOver { list.forgetThePointer() } }
            .onDisappear { list.forgetThePointer() }
            .focused(focus, equals: .list)
            .onKeyPress(keys: [.space], phases: [.down, .repeat]) { press in
                // Held down it is still one press, and no letter to search by.
                guard list.naming == nil else { return .ignored }
                return press.phase == .repeat || play() ? .handled : .ignored
            }
            .onKeyPress(.return) { list.naming == nil && nameWhatIsOpen(reader) ? .handled : .ignored }
            .onDeleteCommand(perform: deleteWhatIsChosen)
            .task(id: contents) { @MainActor in
                guard let contents else {
                    expanded = nil
                    filled = nil
                    return
                }
                if expanded != contents { filled = nil }
                await Task.yield()
                guard !Task.isCancelled else { return }
                expanded = contents
                if case .library = contents { show(window.page.open, reader) }
            }
            .onChange(of: window.page.open) { _, id in
                if id != list.openedHere { show(id, reader) }
            }
        }
        .modifier(KeepsTheList(state: state, window: window, list: list))
        .modifier(WatchesClicks(row: { list.hovered }, clicked: clicked))
        .accessibilityLabel(L10n.mac("Your dictations and recordings"))
    }

    private func choose(_ ids: Set<UUID>) {
        let isFilling = current == nil || expanded != current || filled != current
        guard let page = ListIndex.page(choosing: ids, from: window.page, isFilling: isFilling) else {
            // A click under the rows, or one with ⌘ on the only chosen row, lets
            // go of all in the table. The sheet keeps what is open.
            if ids.isEmpty, !window.page.chosen.isEmpty { list.keepTheChoice() }
            return
        }
        window.go(to: page)
        list.openedHere = window.page.open
        list.openWhereItWasSaid(state, window, player)
        makeRoom()
    }

    /// Over the page, the list goes when something was picked. The arrows and a
    /// choice of several still need it.
    private func makeRoom() {
        guard shape.isNarrow else { return }
        let event = NSApp.currentEvent
        let isAddingToTheChoice = event.map { !$0.modifierFlags.intersection([.shift, .command]).isEmpty } ?? false
        if event?.type != .keyDown, !isAddingToTheChoice { window.putListAway() }
    }

    /// Two clicks name a recording, as they do in the Finder.
    private func clicked(_ count: Int, on row: UUID) {
        guard list.naming == nil else { return }
        switch ListIndex.click(count, on: row, from: window.page, isOverThePage: shape.isNarrow) {
        case .name:
            guard let recording = state.recordings.first(where: { $0.id == row }) else { return }
            list.beginNaming(recording, in: state)
        case .putTheListAway: window.putListAway()
        case nil: break
        }
    }

    /// Plays what is open, and pauses it. False when it has no sound.
    private func play() -> Bool {
        guard !state.coverHistoryText, let id = window.page.open, player.load(id, from: state) else { return false }
        player.toggle()
        return true
    }

    /// The name is written in the row, so there has to be one.
    private func nameWhatIsOpen(_ reader: ScrollViewProxy) -> Bool {
        guard let id = window.page.open, let recording = state.recordings.first(where: { $0.id == id }),
              list.contents.order.contains(id)
        else { return false }
        reader.scrollTo(list.rowID(id))
        list.beginNaming(recording, in: state)
        return true
    }

    /// What a tab or a search leaves out of the list is not deleted from it.
    private func deleteWhatIsChosen() {
        guard list.naming == nil else { return }
        let ids = window.page.chosen.intersection(list.contents.order)
        if !ids.isEmpty { window.delete(ids, in: state, player: player) }
    }

    /// What was opened from elsewhere, such as a day on Home, may stand far
    /// down the list.
    private func show(_ id: UUID?, _ reader: ScrollViewProxy) {
        guard let id else { return }
        // The rows are there after this turn. In a new list the table has only
        // guessed how high they are, so the first jump ends too far up. By the
        // second one it has measured those around the row.
        Task { @MainActor in
            reader.scrollTo(list.rowID(id))
            await Task.yield()
            reader.scrollTo(list.rowID(id))
        }
    }
}

/// Hears a plain click as it passes, and leaves it to the list. A gesture on a
/// row would take it away: before macOS 27 the row then never opens.
private struct WatchesClicks: ViewModifier {
    /// What the pointer is on.
    let row: () -> UUID?
    let clicked: (Int, UUID) -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                    // A popover over the list is another window.
                    let isPlain = event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
                    if isPlain, event.window?.isMainWindow == true, let row = row() {
                        hear(event.clickCount, on: row)
                    }
                    return event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }

    /// The list gets the click first. On macOS 27 that can be as late as the
    /// button comes up, and then the list takes the keyboard: a name that is
    /// being written already would lose it.
    private func hear(_ count: Int, on row: UUID) {
        Task { @MainActor in
            while NSEvent.pressedMouseButtons & 1 != 0 { try? await Task.sleep(for: .milliseconds(10)) }
            try? await Task.sleep(for: .milliseconds(50))
            // Whoever pulled away with the button down meant no click.
            if self.row() == row { clicked(count, row) }
        }
    }
}

/// Sorts the list when something it is made of changes, and at no other time.
private struct KeepsTheList: ViewModifier {
    var state: AppState
    let window: WindowModel
    let list: ListModel

    func body(content: Content) -> some View {
        content
            .onAppear {
                list.sort(state, window)
                list.lookBesideTheList(state, window)
            }
            .onChange(of: state.history) { list.sort(state, window) }
            .onChange(of: state.recordings) { list.sort(state, window) }
            .onChange(of: window.scope) {
                list.sort(state, window)
                if !window.search.isBlank { list.lookBesideTheList(state, window) }
            }
            .onChange(of: window.search.results) { list.sort(state, window) }
            .onChange(of: window.search.query) {
                list.lookBesideTheList(state, window)
                if window.search.isBlank { state.forgetHistorySearch() }
            }
            .onChange(of: state.replacements) { list.lookBesideTheList(state, window) }
            .onChange(of: state.snippets) { list.lookBesideTheList(state, window) }
            .onChange(of: state.readsMyLips) { list.lookBesideTheList(state, window) }
            .onChange(of: state.learnsYourLipsSummary) { list.lookBesideTheList(state, window) }
            // At midnight Today becomes Yesterday.
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                list.sort(state, window)
            }
    }
}

/// The rows. They are apart from the list because the list is drawn again with
/// every choice, and twenty thousand rows must not be compared for that.
private struct ListRows: View {
    var state: AppState
    let window: WindowModel
    let player: RecordingPlayer
    let list: ListModel
    let showsAllRows: Bool

    var body: some View {
        found
        running
        if let note {
            emptyList(note)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, ListRow.inset)
                .padding(.vertical, 12)
                .selectionDisabled()
                .listRowSeparator(.hidden)
        }
        said
    }

    @ViewBuilder
    private func emptyList(_ note: String) -> some View {
        if list.scope != .all {
            HStack(spacing: 6) {
                // The field and the chosen word are both still in sight. On a
                // long search, leave them there and keep the way back whole.
                ViewThatFits(in: .horizontal) {
                    Text(note).fixedSize()
                    Text(L10n.tr("Nothing found")).fixedSize()
                }
                .written(WindowType.tiny, Bauspiel.Palette.secondary)
                .accessibilityLabel(note)
                Button { window.scope = .all } label: {
                    Text(L10n.tr("Show all")).underline().written(WindowType.tiny)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .layoutPriority(1)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(note).written(WindowType.row, Bauspiel.Palette.secondary)
                if !window.search.isBlank {
                    Text(L10n.mac("Try one word, or part of it.")).written(WindowType.tiny, Bauspiel.Palette.secondary)
                }
            }
        }
    }

    /// What the rows need is read here, once. Before macOS 26 the table asks for
    /// every row of the list, and where each of them reads something observed, a
    /// long list takes seconds.
    private var said: some View {
        let passages = list.passages, saysSeconds = list.contents.saysSeconds
        let identity: KeyPath<ListLine, ListLine.ID> = list.showsResults ? \.resultID : \.id
        // A long first layout reenters AppKit's table delegate, even for
        // plain text. Start with a screenful and append to those same rows.
        let lines = list.lines.prefix(showsAllRows ? list.lines.count : 44)
        return ForEach(lines, id: identity) { line in
            row(
                line,
                passage: line.item.flatMap { passages[$0.id] },
                saysSeconds: line.item.map { saysSeconds.contains($0.id) } ?? false
            )
        }
    }

    /// Settings and words of the dictionary that the search holds.
    @ViewBuilder
    private var found: some View {
        if !list.finds.isEmpty {
            ListHeading(title: L10n.mac("Settings and dictionary"))
                .selectionDisabled()
                .listRowInsets(ListHeading.room)
                .listRowSeparator(.hidden)
            ForEach(list.finds) { find in
                FindRow(find: find, window: window, list: list)
                    .selectionDisabled()
                    .listRowSeparator(.hidden)
                    .listRowBackground(FindGround(find: find, list: list))
            }
            if list.hidesFinds {
                Button(L10n.tr("Show all")) { list.showAllFinds(state, window) }
                    .buttonStyle(.pill(.quiet, height: WindowSize.row))
                    // Its word starts where the words above it start.
                    .padding(.leading, ListRow.inset - 16)
                    .selectionDisabled()
                    .listRowSeparator(.hidden)
            }
        }
    }

    @ViewBuilder
    private var running: some View {
        if let live = state.liveRecording {
            LiveRow(state: state, window: window, id: live.id, started: live.startedAt)
                .tag(live.id)
                .listRowSeparator(.hidden)
                .listRowBackground(RowGround(id: live.id, window: window, list: list))
        }
    }

    /// A heading has everything that a row has, so that every line is a view of
    /// one kind and the table can count them without making them. It just can't
    /// be chosen.
    private func row(_ line: ListLine, passage: RecallPassage?, saysSeconds: Bool) -> some View {
        let item = line.item
        return LineRow(
            line: line, passage: passage, saysSeconds: saysSeconds,
            state: state, window: window, player: player, list: list
        )
        .tag(item?.id ?? Self.nothing)
        .selectionDisabled(item == nil)
        .listRowInsets(item == nil ? ListHeading.room : nil)
        .listRowSeparator(.hidden)
        .listRowBackground(LineGround(id: item?.id, window: window, list: list))
    }

    /// What a heading stands for in the choice, where it never comes.
    private static let nothing = UUID()

    private var note: String? {
        let isSearching = !window.search.isBlank
        // The recording that runs is something to see.
        if !isSearching, state.liveRecording != nil { return nil }
        return ListIndex.note(
            query: window.search.query,
            hasAnswer: window.search.hasAnswer,
            isEmpty: list.contents.isEmpty && list.finds.isEmpty,
            scope: list.scope
        )
    }
}

/// A heading or something that was said, in one container for both.
private struct LineRow: View {
    let line: ListLine
    let passage: RecallPassage?
    let saysSeconds: Bool
    var state: AppState
    let window: WindowModel
    let player: RecordingPlayer
    let list: ListModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch line {
            case let .heading(kind):
                ListHeading(title: kind.title)
            case let .item(item):
                ListRow(
                    item: item, passage: passage, saysSeconds: saysSeconds,
                    state: state, window: window, player: player, list: list
                )
            }
        }
    }
}

private struct LineGround: View {
    let id: UUID?
    let window: WindowModel
    let list: ListModel

    var body: some View {
        if let id { RowGround(id: id, window: window, list: list) } else { Color.clear }
    }
}

private struct ListHeading: View {
    static let room = EdgeInsets()

    let title: String

    var body: some View {
        Text(title)
            // As grey as the times under it, and a little stronger: it names what follows.
            .bauspiel(WindowType.tiny, weight: .medium)
            .foregroundStyle(Bauspiel.Palette.secondary)
            .textCase(nil)
            .padding(.leading, ListRow.inset)
            // With the room a row keeps round its words, 24 points from those above and 8 from
            // those below.
            .padding(.top, 16)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A heading brings the air over itself. A recording that runs does not, nor does a note, and at
/// the very top they would stand in the fade.
private struct ListStart: View {
    var state: AppState
    let list: ListModel

    var body: some View {
        let hasHeading = !list.finds.isEmpty || !list.lines.isEmpty && state.liveRecording == nil
        Color.clear
            .frame(height: hasHeading ? 0 : 12)
            .allowsHitTesting(false)
    }
}

/// The last row can be scrolled free of Record, where that lies on the list.
private struct ListEnd: View {
    var state: AppState
    let window: WindowModel
    @Environment(\.windowShape) private var shape

    var body: some View {
        Color.clear
            .frame(height: window.hasRecordOnTheList(state, shape) ? WindowList.end : WindowList.bareEnd)
            .allowsHitTesting(false)
    }
}

/// The rows go away without a hard edge: at the top they are gone before they touch what stands
/// there, and at the bottom over Record. Behind its glass they are only a trace: words that are cut
/// in half there would still be read.
private struct ListEdges: View {
    /// The first words of a list that stands at its top begin right under this.
    private static let top: CGFloat = 24

    var state: AppState
    let window: WindowModel
    @Environment(\.windowShape) private var shape

    var body: some View {
        let hasRecord = window.hasRecordOnTheList(state, shape)
        VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.2),
                    .init(color: .black.opacity(0.35), location: 0.6),
                    .init(color: .black, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: Self.top)
            Color.black
            // Gone where Record begins: the paper it lies on would let a pale line through.
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .clear, location: hasRecord ? 1 - (DockSize.foot + DockSize.height) / WindowList.end : 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: hasRecord ? WindowList.end : WindowList.bareEnd)
        }
    }
}

/// What SwiftUI leaves undone in the table under the list. It is apart from the
/// list, so a part that comes or goes does not draw the list again.
private struct TendsTheTable: View {
    var state: AppState
    let window: WindowModel
    let list: ListModel
    let showsAllRows: Bool
    let hasFilled: @MainActor () -> Void

    var body: some View {
        TableProbe(
            parts: list.contents.parts.map(\.id),
            hasFinds: !list.finds.isEmpty,
            isRecording: state.liveRecording != nil,
            showsAllRows: showsAllRows,
            lapses: list.lapses,
            restoreChoice: restoreChoice,
            hasFilled: hasFilled
        ) { count in
            list.rows(
                of: window.page.chosen, live: state.liveRecording?.id,
                among: count, showsAllRows: showsAllRows
            )
        }
    }

    /// On opening and after a search, the table selects only the rows it has
    /// drawn. Several selected items can be pages apart.
    /// - Returns: Whether the table had the whole choice already, or needs none.
    private func restoreChoice(in table: NSTableView) -> Bool {
        let choice = window.page.chosen
        guard choice.count > 1, window.search.isBlank, !list.showsResults, list.finds.isEmpty else { return true }
        let live = state.liveRecording?.id, first = live == nil ? 0 : 1
        guard table.numberOfRows == list.lines.count + first else { return false }
        var rows = IndexSet()
        if let live, choice.contains(live) { rows.insert(0) }
        for (index, line) in list.lines.enumerated() {
            if let id = line.item?.id, choice.contains(id) { rows.insert(first + index) }
        }
        // A partial choice could replace the page's full choice in the binding.
        // A different kind won't come back until the person chooses All.
        guard rows.count == choice.count else { return list.scope != .all }
        guard rows != table.selectedRowIndexes else { return true }
        table.selectRowIndexes(rows, byExtendingSelection: false)
        return false
    }
}

/// The table keeps choosing, by click and by key, and stops painting its own
/// mark, so the rows can draw the raised ground.
///
/// It also guesses how high a row is before the row is there. When a part comes
/// into a list that stands, it often keeps the guess: the heading is cut off
/// and a dictation has no time under it. So it is asked to look again.
///
/// Before macOS 27 it holds what is in sight where it is, also at its very top.
/// The first words of a day then came in above the edge, with "Today" out of
/// sight. A list that stands at its top stays there.
///
/// And it lets go of its choice where the sheet keeps it: the next arrow would
/// begin at the top. SwiftUI does not put it back, for it saw nothing change.
private struct TableProbe: NSViewRepresentable {
    let parts: [ListPart.Kind]
    let hasFinds: Bool
    let isRecording: Bool
    let showsAllRows: Bool
    let lapses: Int
    let restoreChoice: @MainActor (NSTableView) -> Bool
    let hasFilled: @MainActor () -> Void
    /// The rows that are chosen, of so many.
    let chosen: @MainActor (Int) -> IndexSet

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ probe: Probe, context: Context) {
        let before = probe.shown
        let changed = before.map(isTheSame) != true
        let filled = showsAllRows && before?.showsAllRows != true
        probe.shown = self
        if let before, before.lapses != lapses {
            DispatchQueue.main.async { [weak probe] in probe?.chooseAgain() }
        }
        guard changed || filled else { return }
        // The table has the new rows one turn later.
        let standing = changed ? probe.tables.filter(\.isAtItsTop) : []
        DispatchQueue.main.async { [weak probe] in
            standing.forEach { $0.goBackToItsTop() }
            if changed { probe?.measureRowsInSight() }
            if filled { probe?.takeTheWholeChoice() }
        }
    }

    private func isTheSame(as shown: TableProbe) -> Bool {
        shown.parts == parts && shown.hasFinds == hasFinds && shown.isRecording == isRecording
    }

    final class Probe: NSView {
        var shown: TableProbe?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                self?.tables.forEach { $0.selectionHighlightStyle = .none }
            }
        }

        /// The rows can come a few turns after they were asked for, and the table may once more tell
        /// of a part. So it is over when the whole choice has stood there for a turn.
        func takeTheWholeChoice(turns: Int = 10) {
            guard let shown, shown.showsAllRows else { return }
            let tables = tables
            if turns == 0 || tables.count == 1 && shown.restoreChoice(tables[0]) { return shown.hasFilled() }
            DispatchQueue.main.async { [weak self] in self?.takeTheWholeChoice(turns: turns - 1) }
        }

        func chooseAgain() {
            for table in tables where table.selectedRowIndexes.isEmpty {
                guard let rows = shown?.chosen(table.numberOfRows), !rows.isEmpty else { continue }
                table.selectRowIndexes(rows, byExtendingSelection: false)
            }
        }

        func measureRowsInSight() {
            for table in tables {
                guard let rows = Range(table.rows(in: table.visibleRect)), !rows.isEmpty else { continue }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: rows))
                }
            }
        }

        /// The nearest table: the list this probe sits behind.
        fileprivate var tables: [NSTableView] {
            var ancestor = superview
            while let view = ancestor {
                let tables = Self.tables(in: view)
                if !tables.isEmpty { return tables }
                ancestor = view.superview
            }
            return []
        }

        private static func tables(in view: NSView) -> [NSTableView] {
            if let table = view as? NSTableView { return [table] }
            return view.subviews.flatMap { tables(in: $0) }
        }
    }
}

private extension NSTableView {
    var isAtItsTop: Bool {
        guard numberOfRows > 0, let list = enclosingScrollView else { return false }
        return list.contentView.bounds.minY <= 0.5 - list.contentInsets.top
    }

    func goBackToItsTop() {
        guard !isAtItsTop, let list = enclosingScrollView else { return }
        list.contentView.scroll(to: NSPoint(x: list.contentView.bounds.minX, y: -list.contentInsets.top))
        list.reflectScrolledClipView(list.contentView)
    }
}

import AppKit
import DictationCore
import SwiftUI
import XCTest

/// A list that stands gives a row the room that the same list has when it opens
/// that way. When a part came into a short list, its heading and its first row
/// often stayed as low as the table had guessed them: the heading was cut off,
/// and a dictation had no time under it.
@MainActor
final class ListHeightsTests: XCTestCase {
    /// macOS draws nothing in a window that nobody sees.
    private final class Seen: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override var occlusionState: NSWindow.OcclusionState { .visible }
        /// A table takes no click in a window that is not in front.
        var isFront = false
        override var isKeyWindow: Bool { isFront || super.isKeyWindow }
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    }

    private var harness: AppHarness!
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now) ?? .now

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    /// Whether the table keeps its guess depends on how busy the Mac is, so the
    /// heights can be right by luck. What puts them right is that the table is
    /// asked again for every row in sight, once it has the new ones.
    func testAPartThatComesOrGoesAsksTheTableAgain() async throws {
        let state = harness.makeState(), today = said(3, daysAgo: 0)
        state.history = today
        let window = shown(state)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        AskedAgain.begin()
        defer { AskedAgain.end() }

        for (what, next, count) in [("Pin", pinning(1, of: today), 5), ("Unpin", today, 4)] {
            AskedAgain.asked = []
            state.history = next
            for _ in 0..<1_200 where !AskedAgain.asked.contains(count) { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(table.numberOfRows, count, what)
            XCTAssertTrue(AskedAgain.asked.contains(count), "\(what): asked for \(AskedAgain.asked) rows")
        }
    }

    func testAPartThatAppearsHasTheRoomItNeeds() async throws {
        let today = said(3, daysAgo: 0), before = said(3, daysAgo: 1), one = said(1, daysAgo: 0)
        for (what, from, to) in [
            ("Pin", today, pinning(1, of: today)),
            ("Pin the last", today, pinning(2, of: today)),
            ("Pin the only one of all", one, pinning(0, of: one)),
            ("the first of a day", before, one + before),
        ] {
            let opened = try await heights(of: to), stood = try await heights(of: from, then: to)
            XCTAssertEqual(stood, opened, what)
        }
    }

    /// Before macOS 27 the table holds what is in sight where it is, also at its
    /// very top: the first words of a day came in above the edge, and "Today"
    /// with them.
    func testAListAtItsTopShowsWhatComesIn() async throws {
        let before = said(30, daysAgo: 1)
        for (what, comes) in [
            ("the first of a day", { $0.history = self.said(1, daysAgo: 0) + before }),
            ("Pin", { $0.history = self.pinning(29, of: before) }),
            ("a recording", { $0.startNewRecording() }),
        ] as [(String, (AppState) -> Void)] {
            let state = harness.makeState()
            state.history = before
            let window = shown(state)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(900))
            let table = try XCTUnwrap(self.table(in: window.contentView))
            let list = try XCTUnwrap(table.enclosingScrollView), rows = table.numberOfRows
            XCTAssertEqual(list.contentView.bounds.minY, -list.contentInsets.top, accuracy: 1, what)
            comes(state)
            for _ in 0..<1_200 where table.numberOfRows == rows { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertGreaterThan(table.numberOfRows, rows, what)
            // A recording has no heading over it, so there is more air over the list than before.
            XCTAssertEqual(list.contentView.bounds.minY, -list.contentInsets.top, accuracy: 1, what)
            XCTAssertEqual(table.rows(in: table.visibleRect).location, 0, what)
        }
    }

    /// The same on a Mac whose own table stays at its top, also when what is open
    /// leaves the sight by that.
    func testATableThatHoldsItsPlaceGoesBackToItsTop() async throws {
        let before = said(30, daysAgo: 1)
        for open in [nil, 0, 3] as [Int?] {
            let state = harness.makeState(), model = WindowModel()
            state.history = before
            if let open { model.open(before[open].id) }
            let window = shown(state, model)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(900))
            let table = try XCTUnwrap(self.table(in: window.contentView) as? NSOutlineView)
            HoldsItsPlace.begin(table)
            defer { HoldsItsPlace.end() }
            state.history = said(1, daysAgo: 0) + before
            try await Task.sleep(for: .milliseconds(700))
            if #available(macOS 27, *) { XCTAssertTrue(HoldsItsPlace.hasMoved) }
            XCTAssertEqual(table.rows(in: table.visibleRect).location, 0, "\(open.map(String.init) ?? "nothing") is open")
        }
    }

    /// The few rows that were found stand at the top. When all the others come
    /// back, what is open is far down among them.
    func testASearchThatEndsShowsWhatIsOpen() async throws {
        let state = harness.makeState(), model = WindowModel()
        state.history = said(3, daysAgo: 0) + said(40, daysAgo: 1)
        let window = shown(state, model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        model.search.query = "Words 30"
        for _ in 0..<1_200 where table.numberOfRows > 40 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertLessThan(table.numberOfRows, 40)
        model.open(state.history[33].id)
        try await Task.sleep(for: .milliseconds(300))
        model.search.query = ""
        for _ in 0..<1_200 where table.numberOfRows < 45 { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(table.selectedRow, 35)
        XCTAssertTrue(NSLocationInRange(35, table.rows(in: table.visibleRect)))
    }

    /// The choice can predate a search and outlive a search which finds nothing.
    func testASearchKeepsAnEarlierChoice() async throws {
        let state = harness.makeState(), model = WindowModel()
        state.history = said(3, daysAgo: 0) + said(40, daysAgo: 1)
        let id = state.history[33].id
        model.open(id)
        let window = shown(state, model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        XCTAssertEqual(table.selectedRow, 35)

        for (query, hit) in [("Words 30", true), ("zeppelin", false)] {
            model.search.query = query
            for _ in 0..<1_200 where model.search.results == nil { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(model.search.results?.isEmpty, !hit)
            try await Task.sleep(for: .milliseconds(300))
            let rows = model.listContents(of: state.history, state.recordings).lines
            let match = rows.firstIndex { $0.item?.id == id }
            XCTAssertEqual(match != nil, hit)
            XCTAssertEqual(model.page.chosen, [id])
            XCTAssertEqual(table.selectedRow, match ?? -1)

            model.search.query = ""
            for _ in 0..<1_200 where table.numberOfRows < 45 { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(table.numberOfRows, 45)
            XCTAssertEqual(model.page.chosen, [id])
            XCTAssertEqual(table.selectedRow, 35)
            XCTAssertTrue(NSLocationInRange(35, table.rows(in: table.visibleRect)))
        }
    }

    /// A multi-selection has no single open row to scroll to. The table still
    /// needs the whole choice when only one of the selected rows is in sight.
    func testClearingSearchKeepsAllSelectedRows() async throws {
        let state = harness.makeState(), model = WindowModel()
        var history = said(3, daysAgo: 0) + said(40, daysAgo: 1)
        let matches = [3, 33, 34]
        for i in matches {
            history[i] = HistoryEntry(date: history[i].date, text: "Lighthouse \(i).", audioFileName: nil)
        }
        state.history = history
        let ids = Set(matches.map { history[$0].id })
        let window = shown(state, model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        model.search.query = "Lighthouse"
        for _ in 0..<1_200 where table.numberOfRows != 4 { try await Task.sleep(for: .milliseconds(50)) }
        guard table.numberOfRows == 4 else { return XCTFail("Expected one heading and three matches") }
        table.selectRowIndexes(IndexSet([1, 2, 3]), byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.page.chosen, ids)
        XCTAssertNil(model.page.open)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet([1, 2, 3]))

        model.search.query = ""
        for _ in 0..<1_200 where table.numberOfRows != 45 { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(table.numberOfRows, 45)
        XCTAssertEqual(model.page.chosen, ids)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet([5, 35, 36]))
    }

    /// Whoever looks at older words is not taken away from them.
    func testAListThatWasScrolledStaysWhereItIs() async throws {
        let state = harness.makeState(), before = said(30, daysAgo: 1)
        state.history = before
        let window = shown(state)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView)), list = try XCTUnwrap(table.enclosingScrollView)
        list.contentView.scroll(to: NSPoint(x: 0, y: 600))
        list.reflectScrolledClipView(list.contentView)
        try await Task.sleep(for: .milliseconds(200))
        state.history = said(1, daysAgo: 0) + before
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(table.numberOfRows, 33)
        XCTAssertGreaterThan(list.contentView.bounds.minY, 550)
    }

    /// A heading is as high as its words and the air over them, also for a person who has large
    /// icons in sidebars: there the table by itself makes no row lower than 40.
    func testAHeadingIsNoHigherThanItsWords() async throws {
        let state = harness.makeState()
        state.history = said(2, daysAgo: 0) + said(1, daysAgo: 1)
        for icons in [SidebarRowSize.small, .medium, .large] {
            let window = shown(state, icons: icons)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(900))
            let table = try XCTUnwrap(self.table(in: window.contentView))
            XCTAssertEqual(heights(in: table), [34, 52, 52, 34, 52], "\(icons) icons")
        }
    }

    /// Filling the rest of the sidebar should keep the same table and
    /// leave the first choice to the user.
    func testOpeningALargeLibraryBeforeAChoice() async throws {
        let state = harness.makeState(), all = said(300, daysAgo: 0)
        state.history = all
        let model = WindowModel()
        let window = shown(state, model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        XCTAssertEqual(table.numberOfRows, 301)
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertTrue(model.page.chosen.isEmpty)
        model.open(all[150].id)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertTrue(self.table(in: window.contentView) === table)
        XCTAssertEqual(model.page.chosen, [all[150].id])
        XCTAssertEqual(table.selectedRow, 151)
        XCTAssertTrue(NSLocationInRange(151, table.rows(in: table.visibleRect)))
    }

    /// The table guesses how high a row is that it never made, and a jump down a
    /// new list ended above the row that is open.
    func testAWindowThatOpensShowsWhatIsOpenInIt() async throws {
        let state = harness.makeState(), all = said(300, daysAgo: 0)
        state.history = all
        for index in [0, 40, 150, 299] {
            let model = WindowModel()
            model.open(all[index].id)
            let window = shown(state, model)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(900))
            let table = try XCTUnwrap(self.table(in: window.contentView))
            let list = try XCTUnwrap(table.enclosingScrollView)
            let sight = table.convert(list.contentView.bounds, from: list.contentView), row = table.rect(ofRow: table.selectedRow)
            XCTAssertEqual(table.selectedRow, index + 1)
            XCTAssertGreaterThanOrEqual(row.minY, sight.minY + list.contentInsets.top - 1, "\(index) is above the list")
            XCTAssertLessThanOrEqual(row.maxY, sight.maxY - list.contentInsets.bottom + 1, "\(index) is below the list")
        }
    }

    /// Several selected items can straddle the first screen when the
    /// sidebar opens. Only native selection survives keyboard navigation.
    func testOpeningALargeLibraryKeepsTheWholeChoice() async throws {
        let state = harness.makeState(), model = WindowModel()
        let all = said(300, daysAgo: 0)
        state.history = all
        let ids = Set([2, 150, 299].map { all[$0].id })
        model.go(to: .said(ids))
        let window = shown(state, model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        XCTAssertEqual(table.numberOfRows, 301)
        XCTAssertEqual(model.page.chosen, ids)
        let rows = IndexSet([3, 151, 300])
        XCTAssertEqual(table.selectedRowIndexes, rows)
        XCTAssertTrue(NSLocationInRange(3, table.rows(in: table.visibleRect)))

        model.search.query = "neverappearsinthislibrary"
        for _ in 0..<1_200 where model.search.results?.exact.isEmpty != true || table.numberOfRows != 1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.search.results?.exact.count, 0)
        guard table.numberOfRows == 1 else { return XCTFail("Expected only the empty search message") }
        model.search.query = ""
        for _ in 0..<1_200 where table.numberOfRows != 301 || table.selectedRowIndexes != rows {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(table.numberOfRows, 301)
        XCTAssertEqual(model.page.chosen, ids)
        XCTAssertEqual(table.selectedRowIndexes, rows)
    }

    /// Returning to a long list also needs the last page after a search.
    func testALargeLibraryRestoresADistantHit() async throws {
        let state = harness.makeState(), model = WindowModel()
        var all = said(300, daysAgo: 0)
        all[150] = HistoryEntry(date: all[150].date, text: "Lighthouse.", audioFileName: nil)
        state.history = all
        let window = shown(state, model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        XCTAssertEqual(table.numberOfRows, 301)
        model.search.query = "Lighthouse"
        for _ in 0..<1_200 where table.numberOfRows != 2 { try await Task.sleep(for: .milliseconds(50)) }
        guard table.numberOfRows == 2 else { return XCTFail("Expected one match and a heading") }
        model.open(all[150].id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(table.selectedRow, 1)
        model.search.query = ""
        for _ in 0..<1_200 where table.numberOfRows != 301 { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(self.table(in: window.contentView) === table)
        XCTAssertEqual(table.numberOfRows, 301)
        XCTAssertEqual(model.page.chosen, [all[150].id])
        XCTAssertEqual(table.selectedRow, 151)
        XCTAssertTrue(NSLocationInRange(151, table.rows(in: table.visibleRect)))
    }

    /// Before macOS 27 the table opens each section by itself, and a year of days
    /// held the window back for seconds. So a heading is a row, and only what
    /// was said can be chosen.
    func testAHeadingIsARowThatNobodyChooses() async throws {
        let state = harness.makeState(), model = WindowModel()
        state.history = (0..<3).flatMap { said(2, daysAgo: $0) }
        let window = shown(state, model)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))
        XCTAssertEqual(table.numberOfRows, 9)
        if let outline = table as? NSOutlineView {
            XCTAssertEqual((0..<9).filter { outline.isExpandable(outline.item(atRow: $0)) }, [], "nothing to open")
        }

        table.selectAll(nil)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(table.selectedRowIndexes, IndexSet([1, 2, 4, 5, 7, 8]))
        XCTAssertEqual(model.page.chosen, Set(state.history.map(\.id)))

        // The arrows go over the heading, down and up.
        table.selectRowIndexes([2], byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(200))
        for (key, letter, row) in [(125, NSDownArrowFunctionKey, 4), (126, NSUpArrowFunctionKey, 2)] {
            let arrow = String(UnicodeScalar(UInt32(letter))!)
            table.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: UInt16(key)
            )))
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: row))
        }
    }

    /// The table lets go of its choice when somebody clicks under the rows, or
    /// with ⌘ on the only chosen one. What is open stays open, so the next arrow
    /// has to begin there and not at the top.
    func testAClickOnNothingKeepsTheChoice() async throws {
        let state = harness.makeState(), model = WindowModel()
        state.history = said(4, daysAgo: 0)
        model.open(state.history[1].id)
        let window = shown(state, model, isFront: true)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        let table = try XCTUnwrap(self.table(in: window.contentView))

        func click(_ y: CGFloat, _ keys: NSEvent.ModifierFlags = []) async throws {
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: table.convert(NSPoint(x: 140, y: y), to: nil), modifierFlags: keys,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ))
            }
            // The table waits for the button to come up.
            NSApp.postEvent(try mouse(.leftMouseUp), atStart: false)
            table.mouseDown(with: try mouse(.leftMouseDown))
            try await Task.sleep(for: .milliseconds(200))
        }

        // The clicks of this test arrive.
        try await click(table.rect(ofRow: 4).midY)
        XCTAssertEqual(model.page.chosen, [state.history[3].id])

        let under = table.rect(ofRow: table.numberOfRows - 1).maxY + 40, row = table.rect(ofRow: 2).midY
        for (what, place, keys) in [("under the rows", under, NSEvent.ModifierFlags()), ("with command", row, .command)] {
            model.open(state.history[1].id)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 2))
            try await click(place, keys)
            XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 2), what)
            XCTAssertEqual(model.page.open, state.history[1].id, what)

            let arrow = String(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!)
            table.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 125
            )))
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 3), what)
            XCTAssertEqual(model.page.chosen, [state.history[2].id], what)
        }

        // Home has nothing chosen, and the table follows.
        model.go(to: .home)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(table.selectedRowIndexes, IndexSet())
    }

    private func said(_ count: Int, daysAgo: Int) -> [HistoryEntry] {
        (0..<count).map {
            HistoryEntry(date: noon.addingTimeInterval(-86_400 * Double(daysAgo) - 60 * Double($0)), text: "Words \($0).", audioFileName: nil)
        }
    }

    private func pinning(_ index: Int, of entries: [HistoryEntry]) -> [HistoryEntry] {
        var all = entries
        all[index].isKept = true
        return all
    }

    /// The heights of the rows, once the list has come to rest.
    private func heights(of first: [HistoryEntry], then next: [HistoryEntry]? = nil) async throws -> [Int] {
        let state = harness.makeState()
        state.history = first
        let window = shown(state)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(900))
        if let next {
            state.history = next
            try await Task.sleep(for: .milliseconds(700))
        }
        return heights(in: try XCTUnwrap(self.table(in: window.contentView)))
    }

    private func heights(in table: NSTableView) -> [Int] {
        (0..<table.numberOfRows).map { Int(table.rect(ofRow: $0).height.rounded()) }
    }

    /// Use the same private root and detached placement as WindowPicturesTests.
    private func shown(
        _ state: AppState, _ model: WindowModel = WindowModel(), icons: SidebarRowSize? = nil, isFront: Bool = false
    ) -> NSWindow {
        let view = RambleWindow(state: state, window: model)
            .environment(\.homeFolder, harness.root)
            .transformEnvironment(\.sidebarRowSize) { if let icons { $0 = icons } }
        let window = Seen(contentViewController: NSHostingController(rootView: view))
        window.isFront = isFront
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1_000, height: 700))
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        window.layoutIfNeeded()
        return window
    }

    private func table(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        return view as? NSTableView ?? view.subviews.lazy.compactMap { self.table(in: $0) }.first
    }
}

/// How many rows the table had each time it was asked to measure all of them again.
@MainActor
private enum AskedAgain {
    static var asked: [Int] = []

    static func begin() { exchange() }
    static func end() { exchange() }

    private static func exchange() {
        guard let own = class_getInstanceMethod(NSTableView.self, #selector(NSTableView.noteHeightOfRows(withIndexesChanged:))),
              let told = class_getInstanceMethod(NSTableView.self, #selector(NSTableView.tellsThatItIsAsked(withIndexesChanged:))) else { return }
        method_exchangeImplementations(own, told)
    }
}

/// Holds what is in sight where it is when rows come in above, as the table of
/// macOS 15 and 26 does by itself.
@MainActor
private enum HoldsItsPlace {
    private static var held: (table: NSOutlineView, item: Any?, above: CGFloat)?
    static var hasMoved = false

    static func begin(_ table: NSOutlineView) {
        let first = table.rows(in: table.visibleRect).location
        held = (table, table.item(atRow: first), table.rect(ofRow: first).minY - (table.superview?.bounds.minY ?? 0))
        hasMoved = false
        exchange()
    }

    static func end() {
        exchange()
        held = nil
    }

    static func rowsCame(in table: NSTableView) {
        guard let held, held.table === table, let list = table.enclosingScrollView else { return }
        let row = held.table.row(forItem: held.item), sight = list.contentView
        guard row >= 0, abs(table.rect(ofRow: row).minY - held.above - sight.bounds.minY) > 1 else { return }
        sight.scroll(to: NSPoint(x: sight.bounds.minX, y: table.rect(ofRow: row).minY - held.above))
        list.reflectScrolledClipView(sight)
        hasMoved = true
    }

    private static func exchange() {
        guard let own = class_getInstanceMethod(NSOutlineView.self, #selector(NSTableView.endUpdates)),
              let held = class_getInstanceMethod(NSOutlineView.self, #selector(NSTableView.endsUpdatesAndHoldsItsPlace)) else { return }
        method_exchangeImplementations(own, held)
    }
}

extension NSTableView {
    @objc fileprivate func endsUpdatesAndHoldsItsPlace() {
        endsUpdatesAndHoldsItsPlace()
        HoldsItsPlace.rowsCame(in: self)
    }

    @objc fileprivate func tellsThatItIsAsked(withIndexesChanged rows: IndexSet) {
        if rows == IndexSet(integersIn: 0..<numberOfRows) { AskedAgain.asked.append(numberOfRows) }
        tellsThatItIsAsked(withIndexesChanged: rows)
    }
}

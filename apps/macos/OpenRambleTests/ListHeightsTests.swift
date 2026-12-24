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
        override var occlusionState: NSWindow.OcclusionState { .visible }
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
            for _ in 0..<40 where !AskedAgain.asked.contains(count) { try await Task.sleep(for: .milliseconds(50)) }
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
            let sight = try XCTUnwrap(table.enclosingScrollView?.contentView), top = sight.bounds.minY, rows = table.numberOfRows
            comes(state)
            for _ in 0..<40 where table.numberOfRows == rows { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertGreaterThan(table.numberOfRows, rows, what)
            XCTAssertEqual(sight.bounds.minY, top, accuracy: 1, what)
            XCTAssertEqual(table.rows(in: table.visibleRect).location, 0, what)
        }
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

    /// A heading is as high as its words need, and all but the first keep 13
    /// points from the part above. The table would make no row lower than 32, or
    /// 40 for a person who has large icons in sidebars.
    func testAHeadingIsNoHigherThanItsWords() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("The table keeps its least height there, 28 to 32 points.") }
        let state = harness.makeState()
        state.history = said(2, daysAgo: 0) + said(1, daysAgo: 1)
        for icons in [SidebarRowSize.small, .medium, .large] {
            let window = shown(state, icons: icons)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(900))
            let table = try XCTUnwrap(self.table(in: window.contentView))
            XCTAssertEqual(heights(in: table), [26, 62, 62, 39, 62], "\(icons) icons")
        }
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

    /// One point of it is on the screen, at the edge: elsewhere macOS lays out nothing.
    private func shown(_ state: AppState, _ model: WindowModel = WindowModel(), icons: SidebarRowSize? = nil) -> NSWindow {
        let view = RambleWindow(state: state, window: model)
            .transformEnvironment(\.sidebarRowSize) { if let icons { $0 = icons } }
        let window = Seen(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1_000, height: 700))
        window.ignoresMouseEvents = true
        if let screen = NSScreen.main { window.setFrameOrigin(NSPoint(x: screen.frame.maxX - 1, y: screen.frame.minY + 40)) }
        window.orderFrontRegardless()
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

extension NSTableView {
    @objc fileprivate func tellsThatItIsAsked(withIndexesChanged rows: IndexSet) {
        if rows == IndexSet(integersIn: 0..<numberOfRows) { AskedAgain.asked.append(numberOfRows) }
        tellsThatItIsAsked(withIndexesChanged: rows)
    }
}

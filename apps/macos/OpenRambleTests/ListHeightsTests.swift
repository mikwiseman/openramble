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
        let table = try XCTUnwrap(self.table(in: window.contentView))
        return (0..<table.numberOfRows).map { Int(table.rect(ofRow: $0).height.rounded()) }
    }

    /// One point of it is on the screen, at the edge: elsewhere macOS lays out nothing.
    private func shown(_ state: AppState) -> NSWindow {
        let window = Seen(contentViewController: NSHostingController(rootView: RambleWindow(state: state, window: WindowModel())))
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

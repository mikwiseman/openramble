import AppKit
import DictationCore
import SwiftUI
import XCTest

@MainActor
final class NewDayProbe: XCTestCase {
    private final class Seen: NSWindow {
        override var occlusionState: NSWindow.OcclusionState { isVisible ? .visible : [] }
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    }

    private var harness: AppHarness!
    private let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now) ?? .now
    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testWhereTheNewOnesStand() async throws {
        for count in [3, 40] {
            let before = said(count, daysAgo: 1) + (count > 3 ? said(20, daysAgo: 2) : [])
            for isAway in [false, true] {
                let state = harness.makeState()
                state.history = before
                let window = shown(state)
                try await Task.sleep(for: .milliseconds(900))
                let name = "\(count) before, window \(isAway ? "closed" : "open")"
                report(name, "at rest", window)
                if isAway { window.orderOut(nil); try await Task.sleep(for: .milliseconds(400)) }
                for turn in 1...4 {
                    state.history = today(turn) + before
                    try await Task.sleep(for: .milliseconds(700))
                    if !isAway { report(name, "today \(turn)", window) }
                }
                if isAway {
                    window.orderFrontRegardless()
                    try await Task.sleep(for: .milliseconds(900))
                    report(name, "opened with 4 of today", window)
                    state.history = today(5) + before
                    try await Task.sleep(for: .milliseconds(700))
                    report(name, "today 5", window)
                }
                window.close()
            }
        }
    }

    /// Row 0 is the heading of the first day, row 1 the newest dictation.
    private func report(_ name: String, _ what: String, _ window: NSWindow) {
        guard let table = table(in: window.contentView), let clip = table.enclosingScrollView?.contentView else { return print("PROBE no table") }
        let top = clip.bounds.minY + (table.enclosingScrollView?.contentInsets.top ?? 0)
        let rows = (0..<min(6, table.numberOfRows)).map { row in
            let place = table.rect(ofRow: row)
            return "\(row): \(Int(place.minY - top))…\(Int(place.maxY - top))"
        }
        print("PROBE \(name) | \(what) | scrolled \(Int(clip.bounds.minY)) | \(rows.joined(separator: ", "))")
        guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: picture)
        let file = "\(name) \(what)".replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ",", with: "")
        try? FileManager.default.createDirectory(atPath: "/tmp/probe-out", withIntermediateDirectories: true)
        try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/tmp/probe-out/\(file).png"))
    }

    private func today(_ count: Int) -> [HistoryEntry] {
        (0..<count).map { HistoryEntry(date: noon.addingTimeInterval(60 * Double(count - $0)), text: "Today, number \(count - $0).", audioFileName: nil) }
    }

    private func said(_ count: Int, daysAgo: Int) -> [HistoryEntry] {
        (0..<count).map {
            HistoryEntry(date: noon.addingTimeInterval(-86_400 * Double(daysAgo) - 60 * Double($0)), text: "Words \($0) of \(daysAgo) days ago.", audioFileName: nil)
        }
    }

    private func shown(_ state: AppState) -> NSWindow {
        let window = Seen(contentViewController: NSHostingController(rootView: RambleWindow(state: state, window: WindowModel())))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1_000, height: 700))
        window.setFrameOrigin(NSPoint(x: 0, y: 40))
        window.orderFrontRegardless()
        return window
    }

    private func table(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        return view as? NSTableView ?? view.subviews.lazy.compactMap { self.table(in: $0) }.first
    }
}

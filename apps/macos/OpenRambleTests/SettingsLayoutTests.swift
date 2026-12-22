import AppKit
import SwiftUI
import XCTest

@MainActor
final class SettingsLayoutTests: XCTestCase {
    /// General keeps what changes how dictation behaves; everything you do
    /// once to make it work — the model, both permissions, the command-line
    /// tool — is one "Setup" pane, the same three things onboarding asks for.
    /// What you said is not a setting: dictations live in the Library, next
    /// to recordings, and Settings keeps only how many to keep.
    func testSetupIsItsOwnPane() {
        XCTAssertEqual(
            SettingsView.Pane.allCases.map(\.title),
            ["General", "Voice Lock", "Dictionary", "Shortcuts", "Integrations", "Privacy", "About"]
        )
        XCTAssertEqual(SettingsView.Pane.voiceLock.symbol, "voice-lock")
        XCTAssertEqual(SettingsView.Pane.privacy.symbol, "eye.slash")
    }

    func testEveryPaneStaysInsideTheWindow() async throws {
        try await checkLayout(historyCount: 0)
    }

    /// A long history used to push the window past its bounds. It has left
    /// Settings, and a full one must not come back through General's rows.
    func testAFullHistoryKeepsSettingsInsideTheWindow() async throws {
        try await checkLayout(historyCount: 5)
    }

    /// Every pane is a page that scrolls inside the window: whatever its
    /// content needs, the window keeps the size the person gave it and the
    /// page stays within it.
    private func checkLayout(historyCount: Int) async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let store = DictationHistoryStore(directory: try AppPaths(root: harness.root).support().appending(path: "History"))
        for index in 0..<historyCount {
            _ = try store.record(text: "Take \(index). " + String(repeating: "A longer dictation to scroll. ", count: 40), audio: nil, limit: 5)
        }
        let state = harness.makeState()
        XCTAssertEqual(state.history.count, historyCount)
        if historyCount > 0 {
            state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинатор")
            state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинейтор")
            state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинейтер")
            state.addDictionaryWord(written: "Wai Combinator", heardAs: "вай комбинетр")
            state.addDictionaryWord(written: "Wai Combinator", heardAs: "way combinator")
            state.addDictionaryWord(written: "Wai Combinator", heardAs: "why combinator")
            state.addDictionaryWord(written: "Antigravity")
            state.addDictionaryWord(written: "Моспроект")
        }

        for pane in SettingsView.Pane.allCases {
            let controller = NSHostingController(rootView: SettingsView(state: state, pane: pane))
            let window = NSWindow(contentViewController: controller)
            defer { window.close() }
            for size in [NSSize(width: 720, height: 540), NSSize(width: 1000, height: 720)] {
                window.setContentSize(size)
                window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(200))
                controller.view.layoutSubtreeIfNeeded()

                XCTAssertEqual(window.contentLayoutRect.width, size.width, accuracy: 1, "\(pane) must not widen the window")
                XCTAssertLessThanOrEqual(window.frame.height, size.height + 80, "\(pane) must not grow the window")
                let page = try XCTUnwrap(
                    descendants(of: controller.view).compactMap { $0 as? NSScrollView }.first,
                    "\(pane) is a page that scrolls"
                )
                let frame = controller.view.convert(page.bounds, from: page)
                XCTAssertLessThanOrEqual(frame.height, controller.view.bounds.height + 1, "\(pane)")
                XCTAssertGreaterThanOrEqual(frame.minY, -1, "\(pane)")
                XCTAssertLessThanOrEqual(frame.maxX, controller.view.bounds.maxX + 1, "\(pane)")
            }
        }
    }

    /// Three buttons in a narrow window once left the words beside them the
    /// width of one letter. The words keep room to be read, or the buttons go
    /// under them.
    func testAControlNeverSqueezesTheWordsBesideIt() {
        XCTAssertTrue(RowLayout.isBeside(words: 400, control: 54, in: 332))
        XCTAssertTrue(RowLayout.isBeside(words: 100, control: 200, in: 332), "short words need only their own width")
        XCTAssertFalse(RowLayout.isBeside(words: 160, control: 290, in: 332))

        func height(_ width: CGFloat) -> CGFloat {
            let row = BlockRow(title: "Dictations and their audio", symbol: "folder") {
                Color.clear.frame(width: 290, height: 28)
            }
            let host = NSHostingView(rootView: row.frame(width: width))
            return host.fittingSize.height
        }
        XCTAssertEqual(height(540), 48, accuracy: 1, "one line, side by side")
        XCTAssertLessThan(height(404), 90, "the title in one line and the buttons under it")
        XCTAssertGreaterThan(height(404), 60)
    }

    /// A line that fitted by a hair was measured as two and drawn as one, which
    /// left a gap under it.
    func testALineThatJustFitsTakesNoRoomForASecond() {
        let row = RowLayout {
            Text(verbatim: "While you hold the key, a pause is never treated as the end.").fixedSize(horizontal: false, vertical: true)
            Color.clear.frame(width: 54, height: 10)
        }
        let own = NSHostingView(rootView: row).fittingSize
        for less in [0, 0.1, 0.2, 0.3, 0.4] {
            let size = NSHostingController(rootView: row).sizeThatFits(in: NSSize(width: own.width - less, height: 1_000))
            XCTAssertEqual(size.height, own.height, accuracy: 1, "\(less) narrower")
        }
    }

    /// "⌘ rechts" and "Leertaste" once hung over both edges of a cap that had
    /// given up its own width.
    func testAKeyCapKeepsRoomForItsName() {
        let own = NSHostingView(rootView: KeyCap(title: "Leertaste")).fittingSize.width
        let offered = NSHostingController(rootView: KeyCap(title: "Leertaste"))
            .sizeThatFits(in: NSSize(width: 10, height: 40)).width
        XCTAssertEqual(offered, own, accuracy: 0.5)
        XCTAssertGreaterThan(own, 60)
    }

    /// A long "heard as" once pushed the whole page out of the window.
    func testAPieceWiderThanTheLineFoldsIntoIt() {
        let flow = WordFlowLayout {
            Text(verbatim: "short")
            Text(verbatim: "a phrase that is much longer than the line it has to share with the others")
        }
        let size = NSHostingController(rootView: flow).sizeThatFits(in: NSSize(width: 160, height: 1_000))
        XCTAssertLessThanOrEqual(size.width, 160.5)
        XCTAssertGreaterThan(size.height, 40)
    }

    /// The live words grow to two lines and stay there, whatever is said.
    func testLiveWordsTakeTwoLinesAtMost() {
        func height(_ words: String) -> CGFloat {
            let lines = LastLines {
                Text(verbatim: words)
                Text(verbatim: "–\n–").hidden()
                Text(verbatim: "…")
            }
            return NSHostingController(rootView: lines).sizeThatFits(in: NSSize(width: 200, height: 1_000)).height
        }
        let one = height("Hello")
        XCTAssertGreaterThan(one, 0)
        XCTAssertEqual(height(String(repeating: "and one more word ", count: 40)), one * 2, accuracy: 3)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

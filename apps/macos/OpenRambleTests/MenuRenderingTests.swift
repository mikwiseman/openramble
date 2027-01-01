import AppKit
import DictationCore
import SwiftUI
import XCTest

/// The menu as AppKit receives it: the rows SwiftUI makes of `MenuContent`,
/// read without opening anything on screen.
///
/// Which rows exist is `MenuSections`' business and has its own tests. This
/// pins what only the real menu shows: that a chord is printed in the
/// shortcut column, that a take has a Copy twin for the Option key, and which
/// rows print no shortcut.
@MainActor
final class MenuRenderingTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    private func settle() async {
        for _ in 0..<40 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func dictate(_ words: String, _ state: AppState) async throws {
        let before = state.history.count
        harness.transcription.text = words
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.history.count == before || state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private struct Row: Equatable, CustomStringConvertible {
        var title: String
        var shortcut: String
        var isAlternate = false
        var description: String { "\(isAlternate ? "⌥ " : "")\(title)\(shortcut.isEmpty ? "" : "  [\(shortcut)]")" }
    }

    private func shortcut(of item: NSMenuItem) -> String {
        // An alternate with no chord of its own carries a NUL key: AppKit
        // needs one to pair it with its row, and prints nothing for it.
        guard let scalar = item.keyEquivalent.unicodeScalars.first, scalar.value != 0 else { return "" }
        var text = ""
        let mask = item.keyEquivalentModifierMask
        if mask.contains(.control) { text += "⌃" }
        if mask.contains(.option) { text += "⌥" }
        if mask.contains(.shift) { text += "⇧" }
        if mask.contains(.command) { text += "⌘" }
        return text + item.keyEquivalent.uppercased()
    }

    @available(macOS 14.4, *)
    private func rows(_ state: AppState) -> [Row] {
        let menu = NSHostingMenu(rootView: MenuContent(state: state) { _ in })
        menu.update()
        return menu.items.filter { !$0.isSeparatorItem }.map {
            Row(title: $0.title, shortcut: shortcut(of: $0), isAlternate: $0.isAlternate)
        }
    }

    func testTheMenuPrintsOnlyShortcutsThatWorkFromAnyApp() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("needs a menu built from SwiftUI") }
        try harness.installModelMarker()
        harness.permissions.accessibilityGranted = true
        harness.permissions.microphoneGranted = true
        let state = harness.makeState()
        await state.refreshModelState()
        state.refreshPermissions()
        for words in ["First thought.", "Second thought.", "Third thought.", "Fourth thought."] {
            try await dictate(words, state)
        }

        let all = rows(state)
        print("MENU", all.map(\.description).joined(separator: " | "))
        let shown = all.filter { !$0.isAlternate }

        // Zero dictated words anywhere in the menu, and no row for words that landed.
        XCTAssertFalse(shown.contains { $0.title == "Paste last dictation" }, "\(shown)")
        for secret in ["First thought", "Second thought", "Third thought", "Fourth thought"] {
            XCTAssertFalse(
                all.contains { $0.title.contains(secret) },
                "dictated words must never appear in the menu: \(all)"
            )
        }
        XCTAssertFalse(shown.contains { $0.title == "Copy" }, "no verb row: Option-click copies")

        // Recording, with its chord in the column and not in its name.
        let record = try XCTUnwrap(shown.firstIndex(of: Row(title: L10n.tr("Record"), shortcut: "⌃⌘R")))
        XCTAssertEqual(shown.dropFirst(record + 1).first, Row(title: L10n.mac("Record the screen…"), shortcut: "⌃⇧⌘R"))

        // No key opens the window from another app, so none is printed. ⌘Q is
        // the one every Mac menu prints.
        XCTAssertEqual(Array(shown.suffix(2)), [
            Row(title: "Open Ramble", shortcut: ""),
            Row(title: "Quit", shortcut: "⌘Q"),
        ])
        XCTAssertFalse(shown.contains { $0.title == "Settings…" }, "a page of the window: \(shown)")

        XCTAssertEqual(all.filter(\.isAlternate), [])
    }

    /// Grey until there is something to copy. The first row, without a key of
    /// its own, and a click puts the words on the clipboard.
    func testTheLastDictationCanBeCopied() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("needs a menu built from SwiftUI") }
        // Without an application no menu item sends its action.
        _ = NSApplication.shared
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        func menu() -> NSMenu {
            let menu = NSHostingMenu(rootView: MenuContent(state: state) { _ in })
            menu.update()
            return menu
        }

        let before = menu()
        let place = try XCTUnwrap(before.items.firstIndex { $0.title == "Copy last dictation" })
        XCTAssertEqual(before.items[place + 1].title, "Record")
        XCTAssertFalse(before.items[place].isEnabled)

        try await dictate("Words worth having twice.", state)
        let after = menu()
        let row = after.indexOfItem(withTitle: "Copy last dictation")
        XCTAssertTrue(try XCTUnwrap(after.item(at: row)).isEnabled)
        XCTAssertEqual(shortcut(of: after.items[row]), "")
        after.performActionForItem(at: row)
        await settle()
        XCTAssertEqual(harness.copied, ["Words worth having twice."])
    }

    /// A chord the person cleared is not printed, and one they chose is.
    func testTheMenuFollowsTheChosenShortcuts() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("needs a menu built from SwiftUI") }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        func record() throws -> Row { try XCTUnwrap(rows(state).first { !$0.isAlternate && $0.title == "Record" }) }
        state.recordingShortcut = nil
        XCTAssertEqual(try record().shortcut, "")
        state.recordingShortcut = KeyCombination(keyCode: 0x69, modifiers: []) // F13
        XCTAssertFalse(try record().shortcut.isEmpty, "a bare function key is printed too")

        func screen() throws -> Row {
            try XCTUnwrap(rows(state).first { !$0.isAlternate && $0.title == L10n.mac("Record the screen…") })
        }
        state.screenRecordingShortcut = nil
        XCTAssertEqual(try screen().shortcut, "")
        state.screenRecordingShortcut = .controlCommandR
        XCTAssertEqual(try screen().shortcut, "⌃⌘R")
    }

    /// Hovering the microphone must reveal the device list directly, not a second
    /// nested Microphone submenu.
    func testMicrophoneSubmenuListsDevicesDirectlyWithoutDoubleNesting() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("needs a menu built from SwiftUI") }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        let menu = NSHostingMenu(rootView: MenuContent(state: state) { _ in })
        menu.update()
        let micItem = try XCTUnwrap(menu.items.first { $0.title == "Microphone" }, "\(menu.items.map(\.title))")
        let submenu = try XCTUnwrap(micItem.submenu)
        submenu.update()
        let directTitles = submenu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertTrue(
            directTitles.contains("System default"),
            "Microphone submenu should list devices directly, got: \(directTitles)"
        )
        XCTAssertFalse(
            submenu.items.contains { $0.submenu != nil },
            "Microphone submenu must not contain a redundant nested Microphone submenu"
        )
    }
}

import AppKit
import DictationCore
import SwiftUI
import XCTest

/// The Library keeps its content inside its window.
@MainActor
final class LibraryLayoutTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testFocusedHistoryRowSpeaksAnExcerptAndRetention() {
        let sentence = "The train leaves at nine."
        let entry = HistoryEntry(date: Date(), text: sentence, audioFileName: nil, isKept: true)
        // Covered by default: VoiceOver keeps dictated words private while speaking retention.
        let covered = DictationRow(entry: entry).accessibilityValue
        XCTAssertFalse(covered.contains(sentence))
        XCTAssertTrue(covered.contains(L10n.tr("Kept")))
        // Uncovered: VoiceOver speaks the excerpt and retention.
        let spoken = DictationRow(entry: entry, isTextCovered: false).accessibilityValue
        XCTAssertTrue(spoken.hasPrefix(sentence))
        XCTAssertTrue(spoken.contains(L10n.tr("Kept")))
        let veryLong = HistoryEntry(date: Date(), text: String(repeating: sentence, count: 40), audioFileName: nil)
        XCTAssertLessThan(DictationRow(entry: veryLong, isTextCovered: false).accessibilityValue.count, 200)
        let empty = HistoryEntry(date: Date(), text: "", audioFileName: nil)
        XCTAssertTrue(DictationRow(entry: empty, isTextCovered: false).accessibilityValue.contains(L10n.tr("Nothing recognized")))
    }

    func testHistorySpeaksSavedMetadataAndLeavesMissingFieldsOut() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        let optional = HistoryEntry(date: Date(), text: "First", audioFileName: nil, durationSeconds: 0, appName: "  ")
        let earlier = HistoryEntry(date: optional.date, text: optional.text, audioFileName: nil)
        XCTAssertEqual(DictationRow(entry: optional).accessibilityValue, DictationRow(entry: earlier).accessibilityValue)

        let name = String(repeating: "A long app name ", count: 8) + "Editor"
        let entry = HistoryEntry(date: Date(), text: "Second", audioFileName: nil, durationSeconds: 4, appName: name)
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let row = DictationRow(entry: entry)
            XCTAssertTrue(row.accessibilityValue.contains(RecordingTime.spoken(4)))
            XCTAssertTrue(row.accessibilityValue.contains(name))
            let host = NSHostingController(rootView: row.followingInterfaceLanguage())
            let size = host.sizeThatFits(in: CGSize(width: 212, height: 100))
            XCTAssertLessThanOrEqual(size.width, 212, "\(language)")
            XCTAssertLessThanOrEqual(size.height, 60, "\(language)")
        }
    }

    func testAllFiltersFitTheNarrowestSidebarInEveryLanguage() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        // The narrowest 248 pt sidebar allows 12 pt on each side.
        let width: CGFloat = 248 - 2 * 12
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            for scope in LibraryScope.allCases {
                let view = LibraryScopePicker(selection: .constant(scope)).followingInterfaceLanguage()
                let host = NSHostingController(rootView: view)
                let size = host.sizeThatFits(in: CGSize(width: width, height: 100))
                XCTAssertGreaterThan(size.height, 0)
                XCTAssertLessThanOrEqual(size.width, width, "\(language) \(scope)")
            }
        }
    }

    /// The split view's frame inside a window of the size the app opens,
    /// after the window has laid itself out the way it does on screen.
    private func splitFrame(_ state: AppState) async throws -> (split: CGRect, window: CGRect) {
        let controller = NSHostingController(rootView: RecordingsWindow(state: state))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1000, height: 660))
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        controller.view.layoutSubtreeIfNeeded()
        let split = try XCTUnwrap(descendants(of: controller.view).compactMap { $0 as? NSSplitView }.first)
        return (controller.view.convert(split.bounds, from: split), controller.view.bounds)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// A waiting take is pinned on top of the detail. Asked for its smallest
    /// size, a split view proposes no width at all, and the pin's wrapping
    /// text then reported one word per line: the column claimed thousands of
    /// points, and the whole content slid out from under the toolbar. Seen
    /// in a screenshot, as a window with nothing in it.
    func testAPinnedWaitingTakeDoesNotPushTheLibraryOutOfItsWindow() async throws {
        try harness.installModelMarker()
        harness.typingProtection = TypingProtection(isOn: true, holder: "Terminal")
        harness.transcription.text = "The deploy passed. Let's ship the menu bar fix on Monday, right after the release notes are reviewed."
        let state = harness.makeState()
        await state.refreshModelState()

        await harness.inserter.setError(.secureInputActive)
        harness.monitor.onPress?()
        try await Task.sleep(for: .milliseconds(150))
        harness.monitor.onRelease?()
        for _ in 0..<400 where state.waitingWords == nil || state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNotNil(state.waitingWords?.lastingFix, "the tallest pin: reason, words and the lasting fix")

        let frames = try await splitFrame(state)
        XCTAssertLessThanOrEqual(frames.split.height, frames.window.height + 1, "the list and the detail fit the window")
        XCTAssertGreaterThanOrEqual(frames.split.minY, -1, "and none of it has slid out of sight")
        XCTAssertLessThanOrEqual(frames.split.maxY, frames.window.maxY + 1)
    }

    /// The notes above the list wrap too: measured at no width, they once took
    /// the search, the list and the page out of the window with them.
    func testNotesAboveTheListDoNotPushTheLibraryOutOfItsWindow() async throws {
        let fault = try AppPaths(root: harness.root).takes().appending(path: ".openramble-recovery-storage-fault")
        try Data("openramble-recovery-storage-fault-v1\n".utf8).write(to: fault)
        let state = harness.makeState()
        for _ in 0..<200 where !state.recordingRecoveryStorageFaulted {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(state.recordingRecoveryStorageFaulted)
        state.pendingRecoveryDrafts = [CrashRecoveryDraft(
            startedAt: .now, lastCheckpointAt: .now, activeSpeechDuration: 12,
            partialTranscript: "The second page is still missing the prices.", status: .interrupted
        )]

        let frames = try await splitFrame(state)
        XCTAssertLessThanOrEqual(frames.split.height, frames.window.height + 1, "the list and the detail fit the window")
        XCTAssertGreaterThanOrEqual(frames.split.minY, -1, "and none of it has slid out of sight")
        XCTAssertLessThanOrEqual(frames.split.maxY, frames.window.maxY + 1)
    }

    func testSavedRecordingHasExactlyOneActionsMenu() async throws {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .english
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let recording = MeetingRecordingMetadata(
            startedAt: .now, duration: 12, title: "Planning", systemAudio: SystemAudioSummary(wasRequested: true),
            endReason: .stoppedByUser
        )
        try store.write(recording)
        let state = harness.makeState()
        state.coverHistoryText = false
        let controller = NSHostingController(rootView: RecordingsWindow(state: state))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 1000, height: 660))
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(state.recordings.first?.id, recording.id)
        let menus = (window.toolbar?.items ?? []).filter { item in
            item.label.localizedCaseInsensitiveContains("More")
                || item.view?.accessibilityIdentifier() == "history-more"
                || item.view?.accessibilityLabel()?.localizedCaseInsensitiveContains("More") == true
        }
        XCTAssertEqual(menus.count, 1)
    }

    /// History keeps its toolbar to two focused groups: Voice Lock and Record on one side,
    /// and Copy · eye · More on the other (Settings lives in the app menu and ⌘,).
    func testHistoryToolbarUsesTwoFocusedGroups() async throws {
        let state = harness.makeState()
        let controller = NSHostingController(rootView: RecordingsWindow(state: state))
        let window = NSWindow(contentViewController: controller)
        defer { window.close() }
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 1000, height: 660))
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(250))

        let toolbarItems = window.toolbar?.items ?? []
        let hasRecordMenu = toolbarItems.contains { item in
            item.label.localizedCaseInsensitiveContains("Record")
                || item.view?.accessibilityIdentifier() == "import-audio"
                || item.view?.accessibilityLabel()?.localizedCaseInsensitiveContains("Record") == true
        }
        let hasMoreMenu = toolbarItems.contains { item in
            item.label.localizedCaseInsensitiveContains("More")
                || item.view?.accessibilityIdentifier() == "history-more"
                || item.view?.accessibilityLabel()?.localizedCaseInsensitiveContains("More") == true
        }
        XCTAssertTrue(hasRecordMenu, "History toolbar should include the Record menu")
        XCTAssertTrue(hasMoreMenu, "History toolbar should include the More menu")
    }

    /// Pins the macOS 27 SwiftUI `AccessibilityNode.accessibilityLabel()`
    /// re-entrancy guard: same-instance recursion terminates cleanly with `nil`,
    /// while normal calls and nested traversal across distinct instances keep
    /// returning their full labels.
    func testAccessibilityLabelRecursionGuardBreaksSameInstanceCyclesOnly() {
        final class MockAccessibilityNode: NSObject {
            var child: MockAccessibilityNode?
            var labelText: String?
            var recurseIntoSelf = false
            var callCount = 0

            @objc dynamic func accessibilityLabel() -> String? {
                callCount += 1
                if recurseIntoSelf {
                    // Mirrors SwiftUI's `platformElement.valueForAttribute(.description)`
                    // re-entering `@objc AccessibilityNode.accessibilityLabel()`.
                    if callCount > 5 { return "runaway" }
                    return perform(NSSelectorFromString("accessibilityLabel"))?.takeUnretainedValue() as? String
                }
                if let child {
                    let childLabel = child.perform(NSSelectorFromString("accessibilityLabel"))?.takeUnretainedValue() as? String
                    return [labelText, childLabel].compactMap { $0 }.joined(separator: " ")
                }
                return labelText
            }
        }

        // Before installing the guard, self-recursion spirals past depth 1.
        let unguarded = MockAccessibilityNode()
        unguarded.recurseIntoSelf = true
        XCTAssertEqual(unguarded.accessibilityLabel(), "runaway")
        XCTAssertGreaterThan(unguarded.callCount, 5)

        // Install the guard on the class (and verify SwiftUI.AccessibilityNode is guardable too).
        XCTAssertTrue(AccessibilityLabelRecursionGuard.install(on: MockAccessibilityNode.self))
        AccessibilityLabelRecursionGuard.install()

        // Same-instance re-entry now returns nil immediately on the nested call.
        let cyclic = MockAccessibilityNode()
        cyclic.recurseIntoSelf = true
        XCTAssertNil(cyclic.accessibilityLabel())
        XCTAssertEqual(cyclic.callCount, 1)

        // Distinct instances (parent -> child) continue to resolve normally.
        let child = MockAccessibilityNode()
        child.labelText = "Recordings"
        let parent = MockAccessibilityNode()
        parent.labelText = "History"
        parent.child = child
        XCTAssertEqual(parent.accessibilityLabel(), "History Recordings")
    }
}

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

    /// Reopening the app via its icon lands on History; Settings stays one click
    /// away right in the History toolbar.
    func testHistoryToolbarIncludesSettingsButton() async throws {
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
        let hasSettings = toolbarItems.contains { item in
            item.label.localizedCaseInsensitiveContains("Settings")
                || item.toolTip?.localizedCaseInsensitiveContains("Settings") == true
                || item.view?.accessibilityIdentifier() == "open-settings"
                || item.view?.accessibilityLabel()?.localizedCaseInsensitiveContains("Settings") == true
        }
        XCTAssertTrue(hasSettings, "History toolbar should include a Settings button")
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

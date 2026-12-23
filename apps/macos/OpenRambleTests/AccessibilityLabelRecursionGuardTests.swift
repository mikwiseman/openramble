import AppKit
import XCTest

@MainActor
final class AccessibilityLabelRecursionGuardTests: XCTestCase {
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

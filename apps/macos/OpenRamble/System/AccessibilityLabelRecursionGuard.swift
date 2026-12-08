import Foundation
import ObjectiveC

/// Breaks an infinite-recursion crash in macOS 27's SwiftUI accessibility bridge.
///
/// On macOS 27 (`SwiftUI 8.0.84`), `AccessibilityNode.applyProperties(to:)`
/// installs an AppKit `AXDescription` override on platform-backed views that
/// calls `@objc AccessibilityNode.accessibilityLabel()`. When `labelsToResolve`
/// evaluates to `nil` (for example on `AXStaticText` or `AXMenuButton`),
/// `accessibilityLabel()` falls back to querying `AXDescription` on the same
/// platform element, re-entering the override closure until thread 0 overflows
/// its stack (`SIGSEGV`).
///
/// Same-instance re-entry into `accessibilityLabel()` on a single thread is
/// always a cycle; returning `nil` on the re-entrant call breaks the loop while
/// leaving normal calls — including parent-to-child traversal across distinct
/// nodes — untouched.
@MainActor
enum AccessibilityLabelRecursionGuard {
    private typealias LabelIMP = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?

    private final class ActiveNodes {
        var pointers = Set<UInt>()
    }

    private static var guardedClasses = Set<ObjectIdentifier>()
    private static let threadKey = "is.waiwai.dictation.activeAccessibilityLabelNodes"
    private static let labelSelector = sel_registerName("accessibilityLabel")

    /// Installs the re-entrancy guard on `SwiftUI.AccessibilityNode` once per process.
    static func install() {
        guard let nodeClass: AnyClass = NSClassFromString("SwiftUI.AccessibilityNode") else {
            return
        }
        install(on: nodeClass)
    }

    /// Installs the re-entrancy guard on `targetClass`.
    @discardableResult
    static func install(on targetClass: AnyClass) -> Bool {
        let classID = ObjectIdentifier(targetClass)
        guard !guardedClasses.contains(classID) else { return true }
        guard let method = class_getInstanceMethod(targetClass, labelSelector) else {
            return false
        }
        guardedClasses.insert(classID)

        let selector = labelSelector
        let key = threadKey
        let original = unsafeBitCast(method_getImplementation(method), to: LabelIMP.self)

        let replacement: @convention(block) (AnyObject) -> AnyObject? = { object in
            let dict = Thread.current.threadDictionary
            let active: ActiveNodes
            if let existing = dict[key] as? ActiveNodes {
                active = existing
            } else {
                active = ActiveNodes()
                dict[key] = active
            }
            let pointer = UInt(bitPattern: Unmanaged.passUnretained(object).toOpaque())
            guard active.pointers.insert(pointer).inserted else {
                return nil
            }
            defer { active.pointers.remove(pointer) }
            return original(object, selector)?.takeUnretainedValue()
        }

        method_setImplementation(method, imp_implementationWithBlock(replacement))
        return true
    }
}

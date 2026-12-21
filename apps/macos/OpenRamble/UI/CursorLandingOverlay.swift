import AppKit
import ApplicationServices
import DictationCore
import SwiftUI

/// Pure geometry mapping Accessibility top-left caret rectangles onto AppKit's
/// bottom-left screen coordinate space with safe edge clamping.
public enum CursorLandingGeometry {
    /// Computes the bottom-left AppKit origin for a minimal dot anchored beside the focused caret.
    /// Returns `nil` when `axCaretBounds` is empty or invalid so callers cleanly fall back to the capsule.
    public static func dotOrigin(
        axCaretBounds: CGRect,
        primaryScreenHeight: CGFloat,
        visibleScreenFrame: CGRect,
        dotSize: CGFloat = 10,
        horizontalGap: CGFloat = 4
    ) -> CGPoint? {
        guard axCaretBounds.height > 0,
              axCaretBounds.origin.x.isFinite,
              axCaretBounds.origin.y.isFinite,
              axCaretBounds.width.isFinite,
              axCaretBounds.height.isFinite,
              primaryScreenHeight > 0,
              visibleScreenFrame.width > dotSize,
              visibleScreenFrame.height > dotSize
        else { return nil }

        // Accessibility uses top-left origin relative to the primary display.
        let appKitBottomY = primaryScreenHeight - axCaretBounds.origin.y - axCaretBounds.height
        let centeredY = appKitBottomY + (axCaretBounds.height - dotSize) / 2
        let desiredX = axCaretBounds.maxX + horizontalGap

        let minX = visibleScreenFrame.minX + 4
        let maxX = visibleScreenFrame.maxX - dotSize - 4
        let minY = visibleScreenFrame.minY + 4
        let maxY = visibleScreenFrame.maxY - dotSize - 4

        let clampedX = min(max(desiredX, minX), maxX)
        let clampedY = min(max(centeredY, minY), maxY)
        return CGPoint(x: clampedX, y: clampedY)
    }
}

/// Visual state shown by the minimal cursor landing indicator.
public enum CursorLandingVisualState: Sendable, Equatable {
    case hidden
    case recording(isTargetLocked: Bool)
    case paused(isTargetLocked: Bool)
}

@MainActor
public protocol CursorLandingPresenting: AnyObject {
    func update(state: CursorLandingVisualState, target: TargetApplication?)
    func hide()
}

/// Minimal non-activating `NSPanel` anchoring a crisp 10 pt Bauspiel dot beside the
/// focused Accessibility caret (`kAXBoundsForRangeParameterizedAttribute`), falling back
/// cleanly to hiding itself (leaving the capsule as feedback) whenever caret bounds are unavailable.
@MainActor
public final class CursorLandingOverlay: CursorLandingPresenting {
    private let dotSize: CGFloat = 12
    private var panel: NSPanel?
    private let model = CursorLandingModel()

    public init() {}

    public func update(state: CursorLandingVisualState, target: TargetApplication?) {
        switch state {
        case .hidden:
            hide()
        case let .recording(locked):
            model.isPaused = false
            model.isTargetLocked = locked
            showNearCaret(for: target)
        case let .paused(locked):
            model.isPaused = true
            model.isTargetLocked = locked
            showNearCaret(for: target)
        }
    }

    public func hide() {
        panel?.orderOut(nil)
    }

    private func showNearCaret(for target: TargetApplication?) {
        guard let axRect = Self.focusedCaretBounds(for: target),
              let primaryHeight = NSScreen.screens.first?.frame.height
        else {
            hide()
            return
        }
        let approxAppKitPoint = CGPoint(
            x: axRect.origin.x,
            y: primaryHeight - axRect.origin.y - axRect.height
        )
        let screen = NSScreen.screens.first { $0.frame.contains(approxAppKitPoint) } ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame,
              let origin = CursorLandingGeometry.dotOrigin(
                  axCaretBounds: axRect,
                  primaryScreenHeight: primaryHeight,
                  visibleScreenFrame: visibleFrame,
                  dotSize: dotSize
              )
        else {
            hide()
            return
        }

        let panel = ensurePanel()
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: dotSize, height: dotSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isReleasedWhenClosed = false
        created.isFloatingPanel = true
        created.level = .statusBar
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = false
        created.ignoresMouseEvents = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: CursorLandingDotView(model: model))
        hosting.frame = NSRect(x: 0, y: 0, width: dotSize, height: dotSize)
        created.contentView = hosting
        self.panel = created
        return created
    }

    /// Reads the focused text caret bounding rect using `kAXBoundsForRangeParameterizedAttribute`.
    /// Never reads text content; returns `nil` cleanly when an app does not expose caret geometry.
    private static func focusedCaretBounds(for target: TargetApplication?) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let rootElement: AXUIElement
        if let pid = target?.processIdentifier, pid > 0 {
            rootElement = AXUIElementCreateApplication(pid)
        } else {
            rootElement = AXUIElementCreateSystemWide()
        }
        AXUIElementSetMessagingTimeout(rootElement, 0.04)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            rootElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        ) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }
        let element = focusedRef as! AXUIElement

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success,
              let rangeRef,
              CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else { return nil }

        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeRef,
            &boundsRef
        ) == .success,
              let boundsRef,
              CFGetTypeID(boundsRef) == AXValueGetTypeID()
        else { return nil }

        var rect = CGRect.zero
        guard AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }
}

@MainActor
private final class CursorLandingModel: ObservableObject {
    @Published var isPaused = false
    @Published var isTargetLocked = false
}

private struct CursorLandingDotView: View {
    @ObservedObject var model: CursorLandingModel

    var body: some View {
        ZStack {
            if model.isTargetLocked {
                Circle()
                    .strokeBorder(Bauspiel.Palette.ink.opacity(0.65), lineWidth: 1.5)
                    .frame(width: 12, height: 12)
            }
            Circle()
                .fill(model.isPaused ? Bauspiel.Palette.grey : Bauspiel.Palette.live)
                .frame(width: 8, height: 8)
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

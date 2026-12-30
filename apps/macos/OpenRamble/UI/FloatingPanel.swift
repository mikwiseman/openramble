import AppKit
import SwiftUI

/// The windows for what floats over other apps: clear, so that only the glass in them is seen, and
/// never in the way of the keyboard.
@MainActor
enum FloatingPanel {
    /// Round the glass, for its shadow. The edge of the window would cut it off.
    static let margin: CGFloat = 24
    /// Over other apps. The tests put theirs under the desktop picture: they run on Macs where
    /// somebody works, who would take them for a broken Ramble.
    static var level = NSWindow.Level.statusBar

    /// - Parameter hasButtons: whether it is there to be clicked. Then it takes the clicks on its glass, and no others.
    static func make(hasButtons: Bool = false) -> NSPanel {
        let place = NSRect(x: 0, y: 0, width: 244, height: Bauspiel.Size.capsuleHeight)
        let style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        let panel: NSPanel = hasButtons
            ? ButtonsPanel(contentRect: place, styleMask: style, backing: .buffered, defer: false)
            : NSPanel(contentRect: place, styleMask: style, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        // What goes is gone at once: while macOS fades a window out, the next one is there already.
        panel.animationBehavior = .none
        panel.level = level
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // The glass brings its own.
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    /// Makes the window as large as `view` and its shadow. A sentence that takes a second line in a
    /// longer language makes it taller.
    static func fill(_ panel: NSPanel, with view: some View) {
        let host = FloatingHost(rootView: view.padding(margin).followingInterfaceLanguage())
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
    }

    /// Where notices stand on a Mac: in the upper corner, away from the small window.
    static func moveToCorner(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(
            NSPoint(
                x: frame.maxX - panel.frame.width - 18 + margin,
                y: frame.maxY - panel.frame.height - 16 + margin
            )
        )
    }
}

/// Round its glass the window goes on, for the shadow, and macOS gives it every click there. Those are for the app below.
final class ButtonsPanel: NSPanel {
    private let pointer = OverlayPointer()

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        pointer.onMove = { [weak self] _ in self?.pointerMoved(to: NSEvent.mouseLocation) }
        pointer.start()
        pointerMoved(to: NSEvent.mouseLocation)
    }

    override func orderOut(_ sender: Any?) {
        pointer.stop()
        super.orderOut(sender)
    }

    func pointerMoved(to place: CGPoint) {
        ignoresMouseEvents = !frame.insetBy(dx: FloatingPanel.margin, dy: FloatingPanel.margin).contains(place)
    }
}

/// Takes the shadow from the window it comes into, whoever made that window: the glass has one.
final class FloatingHost<Content: View>: NSHostingView<Content> {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.hasShadow = false
    }
}

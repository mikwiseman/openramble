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

    static func make() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 244, height: Bauspiel.Size.capsuleHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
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

/// Takes the shadow from the window it comes into, whoever made that window: the glass has one.
final class FloatingHost<Content: View>: NSHostingView<Content> {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.hasShadow = false
    }
}

import AppKit
import DictationCore
import QuartzCore
import SwiftUI
import XCTest

/// That the reeds reach the screen. How they look is tested in DictationCore.
@MainActor
final class ReedsViewTests: XCTestCase {
    /// A test program reads no events, so the system never tells it that a
    /// window of it is seen. One point of this one lies on the screen, which a
    /// display link needs to run.
    private final class SeenWindow: NSWindow {
        var isSeen = true
        override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    }

    private func show(_ view: some View) throws -> (window: SeenWindow, field: FieldLayer) {
        guard let screen = NSScreen.main else { throw XCTSkip("this machine has no screen") }
        let window = SeenWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.styleMask = [.borderless]
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: screen.frame.maxX - 1, y: screen.frame.minY + 40))
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in
            window.close()
            window.contentViewController = nil
        }
        window.layoutIfNeeded()
        func field(in view: NSView?) -> FieldLayer? {
            guard let view else { return nil }
            return view as? FieldLayer ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        return (window, try XCTUnwrap(field(in: window.contentView), "the view has no field"))
    }

    /// Counts how often the screen asks a view for a picture.
    @MainActor
    private final class ScreenClock: NSObject {
        private(set) var turns = 0
        private var link: CADisplayLink?

        init(of view: NSView) {
            super.init()
            link = view.displayLink(target: self, selector: #selector(turn))
            link?.add(to: .main, forMode: .common)
        }

        /// The link keeps this object until then.
        func stop() { link?.invalidate() }

        @objc private func turn() { turns += 1 }
    }

    private func until(_ done: () -> Bool) async throws -> Bool {
        for _ in 0..<500 {
            if done() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return done()
    }

    func testAFieldThatIsSeenHasPicturesAndKeepsMoving() async throws {
        let motion = ReedMotion(size: .capsule)
        let view = ReedsView(motion: motion, phase: .listening) { 0.8 }
            .frame(width: ReedsView.small.width, height: ReedsView.small.height)
        let (window, field) = try show(view)
        let clock = ScreenClock(of: field)
        defer { clock.stop() }

        var pictures: [ObjectIdentifier] = []
        func hasMoved() -> Bool {
            // A new picture is laid when the system draws the window. It leaves
            // out one that it takes for unseen, as a rented machine does here.
            window.displayIfNeeded()
            if let picture = field.layer?.contents as AnyObject?, pictures.last != ObjectIdentifier(picture) {
                pictures.append(ObjectIdentifier(picture))
            }
            return pictures.count >= 3
        }
        var moves = try await until(hasMoved)
        // Its screen may ask nobody for a picture either. Then the field is asked
        // here, as the pictures of the window do it.
        if !moves, clock.turns < 3 {
            moves = try await until {
                NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
                return hasMoved()
            }
        }
        XCTAssertTrue(moves, "the field showed \(pictures.count) pictures, and the screen asked \(clock.turns) times")
    }

    /// The shortest line has just the room it needs, and in the middle of this
    /// row the layout takes a part of a point from it.
    func testTheShortestLineHasItsPictureAtOnce() throws {
        let view = LineView(wind: (0..<ReedLine.short).map { UInt8($0 * 5 % 256) }).frame(width: 200)
        let (_, field) = try show(view)
        // The first update of the screen.
        CATransaction.flush()
        XCTAssertNotNil(field.layer?.contents)
    }

    /// A recording goes on for an hour behind other windows.
    func testAFieldThatNobodySeesIsNotPainted() async throws {
        let motion = ReedMotion(size: .capsule)
        let view = ReedsView(motion: motion, phase: .listening) { 0.8 }
            .frame(width: ReedsView.small.width, height: ReedsView.small.height)
        let (window, field) = try show(view)
        let isShown = try await until { field.layer?.contents != nil }
        XCTAssertTrue(isShown)

        window.isSeen = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        try await Task.sleep(for: .milliseconds(100))
        let time = motion.field?.time
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(motion.field?.time, time)
    }
}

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
        let window = try show(in: NSHostingController(rootView: view))
        func field(in view: NSView?) -> FieldLayer? {
            guard let view else { return nil }
            return view as? FieldLayer ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        return (window, try XCTUnwrap(field(in: window.contentView), "the view has no field"))
    }

    private func show(in page: NSViewController) throws -> SeenWindow {
        guard let screen = NSScreen.main else { throw XCTSkip("this machine has no screen") }
        let window = SeenWindow(contentViewController: page)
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
        return window
    }

    /// A field in a steady wind. With Reduce Motion the reeds of `ReedsView`
    /// stand, and GitHub's Macs are set to it, so this one is asked past it.
    private func blown(_ motion: ReedMotion) -> some View {
        FieldSurface(ink: Bauspiel.Palette.ink) {
            motion.turn(to: .listening)
            return motion.pace().picturesPerSecond
        } picture: { width, height, time in
            motion.level = 0.8
            motion.move(width: width, height: height, at: time)
            return motion.field
        }
        .frame(width: ReedsView.small.width, height: ReedsView.small.height)
    }

    private func until(_ done: () -> Bool) async throws -> Bool {
        for _ in 0..<6_000 {
            if done() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return done()
    }

    func testAFieldThatIsSeenHasPicturesAndKeepsMoving() async throws {
        let motion = ReedMotion(size: .capsule)
        let (_, field) = try show(blown(motion))

        var pictures: [ObjectIdentifier] = []
        let moves = try await until {
            if let picture = field.layer?.contents as AnyObject?, pictures.last != ObjectIdentifier(picture) {
                pictures.append(ObjectIdentifier(picture))
            }
            return pictures.count >= 3
        }
        XCTAssertTrue(moves, "the layer of the field showed \(pictures.count) pictures in five seconds")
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
        let (window, field) = try show(blown(motion))
        let isShown = try await until { field.layer?.contents != nil }
        XCTAssertTrue(isShown)

        window.isSeen = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        // It stands with one last picture, and on a busy Mac that one comes late.
        // One that went on would be somewhere else after each of these pauses.
        var stands = false
        for _ in 0..<5 where !stands {
            let time = motion.field?.time
            try await Task.sleep(for: .milliseconds(300))
            stands = motion.field?.time == time
        }
        XCTAssertTrue(stands, "the field still moves although nobody sees it")
    }

    // MARK: - The talking face of the voice game

    /// A page that counts how often it is laid out.
    private final class CountedPage: NSHostingView<FaceView> {
        private(set) var layouts = 0
        override func layout() {
            layouts += 1
            super.layout()
        }
    }

    /// How often the face has asked for the loudness: once for each picture.
    private final class Asked { var times = 0 }

    private func talkingFace() throws -> (window: SeenWindow, page: CountedPage, asked: Asked) {
        // With Reduce Motion the face stands, and there is nothing to count.
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "this machine reduces motion")
        let asked = Asked()
        let page = CountedPage(rootView: FaceView(.talks) {
            asked.times += 1
            return 0.5
        })
        let controller = NSViewController()
        controller.view = page
        return (try show(in: controller), page, asked)
    }

    /// Reading aloud takes minutes, and the recorder works meanwhile. A mouth
    /// that lays out the window for each picture takes the whole main thread.
    func testTheTalkingFaceMovesWithoutLayingOutItsPage() async throws {
        let (window, page, asked) = try talkingFace()
        let begins = try await until { asked.times >= 5 }
        XCTAssertTrue(begins, "the face asked for \(asked.times) pictures in five seconds")

        let layouts = page.layouts, times = asked.times
        let goesOn = try await until { asked.times >= times + 30 }
        XCTAssertTrue(goesOn, "the face stopped after \(asked.times) pictures")
        XCTAssertLessThan(page.layouts - layouts, 10, "layouts of the page during \(asked.times - times) pictures")
        withExtendedLifetime(window) {}
    }

    /// The story goes on behind other windows, and in a window that was closed.
    func testTheTalkingFaceRestsWhenNobodySeesIt() async throws {
        let (window, _, asked) = try talkingFace()
        let begins = try await until { asked.times >= 5 }
        XCTAssertTrue(begins, "the face asked for \(asked.times) pictures in five seconds")

        window.isSeen = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        var stands = false
        for _ in 0..<5 where !stands {
            let times = asked.times
            try await Task.sleep(for: .milliseconds(300))
            stands = asked.times == times
        }
        XCTAssertTrue(stands, "the face still moves although nobody sees it")
    }
}

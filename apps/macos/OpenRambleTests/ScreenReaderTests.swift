import AppKit
import DictationCore
import SwiftUI
import XCTest

/// What a screen reader finds in the window, and what its press does.
///
/// SwiftUI makes its elements only for the accessibility interface, so the
/// question goes there and not to the views. A program that asks about itself is
/// answered on the thread that asks: always ask on the main one.
@MainActor
final class ScreenReaderTests: XCTestCase {
    private struct Found {
        let role: String, name: String, element: AXUIElement
    }

    private var harness: AppHarness!
    private var window: NSWindow?

    override class func setUp() {
        super.setUp()
        // Before this a test program does not answer the interface.
        MainActor.assumeIsolated { NSApplication.shared.finishLaunching() }
    }

    override func setUp() async throws { harness = try AppHarness() }

    override func tearDown() async throws {
        window?.close()
        window = nil
        harness.tearDown()
    }

    /// A menu whose whole label is hidden is not there for a screen reader, and
    /// its icon hides itself.
    func testMoreIsThereOnThePagesOfWhatWasSaid() async throws {
        let sentence = "Leave the keys on the table."
        let short = try dictate(sentence), long = try dictate(Array(repeating: sentence, count: 60).joined(separator: " "))
        let recording = MeetingRecordingMetadata(
            startedAt: Date(), duration: 5, title: "Plans", systemAudio: SystemAudioSummary(wasRequested: false)
        )
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        try store.write(recording)
        try store.write(
            MeetingTranscript(utterances: [MeetingUtterance(channel: .microphone, start: 0, end: 5, text: sentence)]),
            for: recording.id
        )
        let model = try await open()

        for (id, what, count) in [
            (short, "a short dictation", 1), (long, "a long one: beside Copy and beside the tabs", 2), (recording.id, "a recording", 1),
        ] {
            model.open(id)
            try await wait("the menus on the page of \(what)") {
                self.found().filter { $0.role == kAXMenuButtonRole && $0.name == L10n.tr("More") }.count == count
            }
        }
    }

    /// The way to put a word right, also far down a long text, whose lines are
    /// made only when they come into sight.
    func testAWordOpensItsMenuWhereverItStands() async throws {
        let few = (0..<12).map { "short\($0)" }, many = (0..<1_500).map { "word\($0)" }
        let short = try dictate(few.joined(separator: " ")), long = try dictate(many.joined(separator: " "))
        let model = try await open()
        ReadMenu.begin()
        defer { ReadMenu.end() }

        for (id, words, part, what) in [
            (short, few, 0.0, "a short dictation"), (long, many, 0.0, "the start of a long one"), (long, many, 0.7, "far down a long one"),
        ] {
            model.open(id)
            let known = Set(words)
            try await wait("the words of \(what)") { self.found().contains { known.contains($0.name) } }
            if part > 0 { try await scroll(to: part) }
            let word = try XCTUnwrap(found().last { known.contains($0.name) && $0.role == kAXButtonRole }, what)
            if part > 0 { XCTAssertGreaterThan(Int(word.name.dropFirst(4)) ?? 0, 800, "a word from there") }
            ReadMenu.rows = nil
            XCTAssertEqual(AXUIElementPerformAction(word.element, kAXPressAction as CFString), .success, what)
            try await wait("the menu of a word, \(what)") { ReadMenu.rows != nil }
            XCTAssertEqual(ReadMenu.rows, [L10n.mac("Fix it, and remember…")], what)
        }
    }

    /// The group hint must work before typing in other apps has been allowed.
    func testGroupCanReachSpeakerSettingsBeforeTyping() async throws {
        let world = try await WindowWorld(.ordinary)
        defer { world.close() }
        world.harness.permissions.accessibilityGranted = false
        let state = world.state, model = WindowModel()
        state.refreshPermissions()
        XCTAssertFalse(state.accessibilityGranted)
        XCTAssertTrue(state.isVoiceLockActive)
        _ = show(state, model)
        let settings = L10n.tr("Settings…")
        func button() -> Found? { found().last { $0.role == kAXButtonRole && $0.name == settings } }
        XCTAssertTrue(state.revisitHomeExample(.recording))
        try await wait("speaker settings for a group") { button() != nil }
        let action = try XCTUnwrap(button())
        XCTAssertEqual(AXUIElementPerformAction(action.element, kAXPressAction as CFString), .success)
        try await wait("the dictation page") { model.page == .settings }
        XCTAssertEqual(model.settingsGroup, .dictation)
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertEqual(state.meetingState, .idle)
    }

    /// The reeds of the first page grow with the download, up behind Start.
    /// Grown, they took the click from it. Start is found by its name, because
    /// every row above it moves it.
    func testStartAnswersInFrontOfTheGrownReeds() async throws {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        try harness.installModelMarker()
        let state = harness.makeState(), model = WindowModel()
        await state.refreshModelState()
        XCTAssertTrue(state.modelState.isReady)
        model.go(to: .welcome)
        let window = show(state, model)
        XCTAssertEqual(model.page, .welcome)
        XCTAssertTrue(state.accessibilityGranted && state.microphoneGranted, "Start waits for nothing")

        func start() -> Found? { found().last { $0.role == kAXButtonRole && $0.name == L10n.tr("Start") } }
        try await wait("Start") { start() != nil }
        // The page comes to rest before its place is read.
        try await Task.sleep(for: .milliseconds(400))
        let place = try place(of: XCTUnwrap(start()), in: window)
        // Near its lower edge, which the reeds reach first.
        try click(at: NSPoint(x: place.midX, y: place.minY + 6), in: window)
        try await wait("a click on Start goes on") { model.page == .home }
        XCTAssertTrue(state.hasCompletedOnboarding)
    }

    // MARK: What a person would do

    private func dictate(_ text: String) throws -> UUID {
        let directory = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: directory)
        _ = try store.record(text: text, audio: nil, limit: 0)
        return try XCTUnwrap(store.load().first { $0.text == text }).id
    }

    private func open() async throws -> WindowModel {
        let state = harness.makeState(), model = WindowModel()
        state.coverHistoryText = false
        state.reloadHistoryForTests()
        _ = show(state, model)
        return model
    }

    private func show(_ state: AppState, _ model: WindowModel) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: RambleWindow(state: state, window: model)))
        window.isReleasedWhenClosed = false
        window.title = "Screen reader"
        window.setContentSize(NSSize(width: 1_200, height: 800))
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        self.window = window
        return window
    }

    private func scroll(to part: CGFloat) async throws {
        func scrolls(_ view: NSView?) -> [NSScrollView] {
            guard let view else { return [] }
            return ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrolls($0) }
        }
        let page = try XCTUnwrap(scrolls(window?.contentView).filter { !($0.documentView is NSTableView) }.max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
        for step in 1...10 {
            let end = (page.documentView?.frame.height ?? 0) - page.contentView.bounds.height
            page.contentView.scroll(to: NSPoint(x: 0, y: end * part * CGFloat(step) / 10))
            page.reflectScrolledClipView(page.contentView)
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    // MARK: What the interface says

    private func found() -> [Found] {
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func all(_ element: AXUIElement) -> [Found] {
            let name = [kAXDescriptionAttribute, kAXTitleAttribute].lazy.compactMap { value(element, $0) as? String }.first { !$0.isEmpty }
            let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return [Found(role: value(element, kAXRoleAttribute) as? String ?? "", name: name ?? "", element: element)]
                + children.flatMap(all)
        }
        let windows = value(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.filter { value($0, kAXTitleAttribute) as? String == window?.title }.flatMap(all)
    }

    /// Where it stands in the window, counted from below as for a click.
    private func place(of one: Found, in window: NSWindow) throws -> NSRect {
        func value(_ name: String) throws -> AXValue {
            var value: CFTypeRef?
            XCTAssertEqual(AXUIElementCopyAttributeValue(one.element, name as CFString, &value), .success, name)
            return try XCTUnwrap(value) as! AXValue
        }
        var corner = CGPoint.zero, size = CGSize.zero
        XCTAssertTrue(AXValueGetValue(try value(kAXPositionAttribute), .cgPoint, &corner))
        XCTAssertTrue(AXValueGetValue(try value(kAXSizeAttribute), .cgSize, &size))
        // The interface counts from the top of the first screen.
        let top = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        return window.convertFromScreen(NSRect(origin: NSPoint(x: corner.x, y: top - corner.y - size.height), size: size))
    }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until isTrue: () -> Bool
    ) async throws {
        for _ in 0..<60 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }
}

/// Reads the rows of a menu that would open. An open one holds the program until
/// a hand closes it.
@MainActor
private enum ReadMenu {
    static var rows: [String]?

    static func begin() { exchange() }
    static func end() { exchange() }

    private static func exchange() {
        guard let own = class_getInstanceMethod(NSMenu.self, #selector(NSMenu.popUp(positioning:at:in:))),
              let read = class_getInstanceMethod(NSMenu.self, #selector(NSMenu.isReadAndNotOpened(positioning:at:in:))) else { return }
        method_exchangeImplementations(own, read)
    }
}

extension NSMenu {
    /// Closed again, and nothing was chosen.
    @MainActor @objc fileprivate func isReadAndNotOpened(positioning item: NSMenuItem?, at place: NSPoint, in view: NSView?) -> Bool {
        ReadMenu.rows = items.map(\.title)
        return false
    }
}

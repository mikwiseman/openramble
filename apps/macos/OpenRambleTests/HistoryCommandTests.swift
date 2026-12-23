import AppKit
import Carbon.HIToolbox
import DictationAudio
import DictationCore
import SwiftUI
import XCTest

/// The keys that work while History is in front. Each one does something a
/// person can see, or says why it does not.
@MainActor
final class HistoryCommandTests: XCTestCase {
    private var harness: AppHarness!
    private var window: NSWindow?

    override func setUp() async throws {
        harness = try AppHarness()
        harness.permissions.microphoneGranted = true
    }

    override func tearDown() async throws {
        window?.close()
        window = nil
        harness.tearDown()
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }

    private func notice(_ message: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if await harness.overlay.notices.last?.message == message { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("nobody said: \(message)", file: file, line: line)
    }

    private var store: MeetingStore {
        get throws { MeetingStore(root: try AppPaths(root: harness.root).recordings()) }
    }

    private func recording(_ words: String, before: TimeInterval = 0, sound: TimeInterval? = nil) throws -> UUID {
        let recording = MeetingRecordingMetadata(
            startedAt: Date().addingTimeInterval(-before), duration: sound ?? 5, title: "Plans",
            systemAudio: SystemAudioSummary(wasRequested: false)
        )
        let store = try store
        try store.write(recording)
        try store.write(
            MeetingTranscript(utterances: [MeetingUtterance(channel: .microphone, start: 0, end: 5, text: words)]),
            for: recording.id
        )
        if let sound {
            let writer = MeetingWriter(directory: store.directory(for: recording.id))
            let silence = [Float](repeating: 0, count: Int(sound * 16_000))
            try writer.open()
            try writer.append(microphone: silence, system: silence)
            try writer.finish()
        }
        return recording.id
    }

    private func dictate(_ texts: [String]) throws -> [HistoryEntry] {
        let directory = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: directory)
        for text in texts { _ = try store.record(text: text, audio: nil, limit: 0) }
        return store.load()
    }

    // MARK: ⌘N

    /// The key Mik pressed in History, and nothing happened.
    func testNewStartsARecordingOfThisVoice() async throws {
        let state = harness.makeState()
        state.startNewRecording()
        try await waitUntil({ state.meetingState == .recording }, "a recording")
        XCTAssertEqual(harness.meetingCapture.startCount, 1)
        XCTAssertEqual(state.liveRecording?.isMeeting, false, "what the round button records")
        XCTAssertFalse(state.isSystemAudioIntroPresented, "nothing to explain: only the microphone is heard")
    }

    /// "New" never ends anything: the running recording is shown.
    func testNewWhileRecordingShowsTheOneThatRuns() async throws {
        let state = harness.makeState()
        state.startNewRecording()
        try await waitUntil({ state.meetingState == .recording }, "a recording")
        state.startNewRecording()
        XCTAssertEqual(state.meetingState, .recording)
        XCTAssertEqual(harness.meetingCapture.startCount, 1)
        XCTAssertEqual(state.takeHistoryRequest(), .showLiveRecording)
        XCTAssertNil(state.takeHistoryRequest(), "asked once, done once")
    }

    // MARK: ⌃⌘M

    func testTheFlagChordFlagsTheRunningRecording() async throws {
        let state = harness.makeState()
        state.startNewRecording()
        try await waitUntil({ state.liveRecording != nil && state.meetingState == .recording }, "a recording")
        let id = try XCTUnwrap(state.liveRecording?.id)
        harness.momentFlagMonitor.onPress?()
        XCTAssertEqual(state.momentFlags(for: id).count, 1)
        XCTAssertNil(state.historyRequest)
    }

    /// The system takes the chord before the window sees it, so the button
    /// beside the player never heard the keys its own hint named.
    func testTheFlagChordReachesTheRecordingOpenInHistory() {
        let state = harness.makeState()
        state.isHistoryInFront = { true }
        harness.momentFlagMonitor.onPress?()
        XCTAssertEqual(state.historyRequest, .flagPlayback)
    }

    func testTheFlagChordSaysThatNothingIsRecording() async throws {
        let state = harness.makeState()
        state.isHistoryInFront = { false }
        harness.momentFlagMonitor.onPress?()
        XCTAssertNil(state.historyRequest)
        try await notice(L10n.tr("No recording is running"))
    }

    /// It runs already as far as the person knows, so "no recording" is wrong.
    func testTheFlagChordSaysThatTheRecordingIsStillStarting() async throws {
        let state = harness.makeState()
        state.isHistoryInFront = { false }
        state.startNewRecording()
        XCTAssertEqual(state.meetingState, .starting)
        harness.momentFlagMonitor.onPress?()
        try await notice(L10n.tr("Starting recording"))
    }

    func testTheHintNamesTheChordThatIsSet() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .english
        XCTAssertEqual(RecordingTransport.flagHelp(.controlCommandM), "Flag this moment (⌃⌘M)")
        XCTAssertEqual(RecordingTransport.flagHelp(nil), "Flag this moment")
        L10n.shared.language = .hebrew
        XCTAssertTrue(RecordingTransport.flagHelp(.controlCommandM).hasSuffix("(\u{2066}⌃⌘M\u{2069})"))
    }

    // MARK: Space

    /// Held down, Space would pause and go on many times a second. Its repeats
    /// share the answer to the press, and never reach the document either.
    func testSpaceHeldDownIsOnePress() {
        var space = HeldSpacebar()
        var asked = 0
        XCTAssertTrue(space.takes(isRepeat: false) { asked += 1; return true })
        XCTAssertTrue(space.takes(isRepeat: true) { asked += 1; return true })
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(space.takes(isRepeat: false) { false }, "nothing to pause: a space is typed")
        XCTAssertFalse(space.takes(isRepeat: true) { true }, "and so are its repeats")
    }

    // MARK: ⌘C

    func testCopyTakesEverythingChosenOldestFirst() throws {
        let entries = try dictate(["First words.", "Second words."])
        let older = try recording("Said long before.", before: 3600)
        let state = harness.makeState()
        state.reloadHistoryForTests()
        state.reloadRecordings()
        XCTAssertEqual(state.history.count, 2)

        XCTAssertTrue(state.copyItems(Set(entries.map(\.id) + [older])))
        let copied = try XCTUnwrap(harness.copied.last)
        let places = try ["Said long before.", "First words.", "Second words."].map {
            try XCTUnwrap(copied.range(of: $0)).lowerBound
        }
        XCTAssertEqual(places, places.sorted())
        XCTAssertNil(state.loadedTranscripts[older], "read for the copy, and nothing on the page is replaced")

        XCTAssertFalse(state.copyItems([UUID()]), "nothing chosen has words, so nothing is said to be copied")
        XCTAssertEqual(harness.copied.count, 1)
    }

    // MARK: The window itself

    private func open(_ state: AppState) async throws -> NSWindow { try await open(RecordingsWindow(state: state)) }

    private func open(_ view: some View, inFront: Bool = false) async throws -> NSWindow {
        let content = NSHostingController(rootView: view)
        let window = inFront ? WindowInFront(contentViewController: content) : NSWindow(contentViewController: content)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1000, height: 660))
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        self.window = window
        try await Task.sleep(for: .milliseconds(400))
        return window
    }

    private func press(
        _ characters: String, _ key: Int, _ modifiers: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false, in window: NSWindow
    ) throws {
        for type in isRepeat ? [NSEvent.EventType.keyDown] : [.keyDown, .keyUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: UInt16(key)
            )))
        }
    }

    /// Through the app's own queue, as a click of a person comes: the window
    /// alone would keep it from everyone who listens for clicks.
    private func click(row: Int, of table: NSTableView, in window: NSWindow) async throws {
        let place = table.rect(ofRow: row)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: table.convert(NSPoint(x: place.midX, y: place.midY), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            )), atStart: false)
        }
        while let event = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp], until: nil, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    /// The list has the keyboard when History opens, without a click.
    func testTheListAnswersToTheKeyboardAtOnce() async throws {
        let entries = try dictate(["First words.", "Second words."])
        let state = harness.makeState()
        state.coverHistoryText = false
        state.reloadHistoryForTests()
        let window = try await open(state)
        XCTAssertTrue(window.firstResponder is NSTableView, "\(String(describing: window.firstResponder))")

        XCTAssertTrue(window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true)
        try await waitUntil({ self.harness.copied.last == "Second words." }, "the newest is chosen, and copied")

        try press("\u{F701}", kVK_DownArrow, in: window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true)
        try await waitUntil({ self.harness.copied.last == "First words." }, "the arrow moved the choice")
        XCTAssertEqual(entries.count, 2)
    }

    /// Covered words are not copied by a key either.
    func testCoveredWordsAreNotCopied() async throws {
        _ = try dictate(["First words."])
        let state = harness.makeState()
        state.coverHistoryText = true
        state.reloadHistoryForTests()
        let window = try await open(state)
        _ = window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(harness.copied, [])
    }

    /// ⌘F asks through the menu, ⌘K in the window. Both put the caret into the
    /// field, the second time as well.
    func testSearchTakesTheKeyboardEveryTime() async throws {
        _ = try dictate(["First words."])
        let state = harness.makeState()
        state.reloadHistoryForTests()
        let window = try await open(state)
        for turn in 1...2 {
            state.historyRequest = .search
            try await waitUntil({ window.firstResponder is NSTextView }, "the search field, turn \(turn)")
            XCTAssertNil(state.historyRequest)
            window.makeFirstResponder(nil)
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Back in the list with a word in the field, ⌘F returns to that word.
    func testSearchKeepsWhatWasTyped() async throws {
        _ = try dictate(["First words."])
        let state = harness.makeState()
        state.coverHistoryText = false
        state.reloadHistoryForTests()
        let window = try await open(state)
        let list = try XCTUnwrap(window.firstResponder as? NSTableView)
        state.historyRequest = .search
        try await waitUntil({ window.firstResponder is NSTextView }, "the search field")
        (window.firstResponder as? NSTextView)?.insertText("words", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(window.makeFirstResponder(list))
        state.historyRequest = .search
        try await waitUntil({ (window.firstResponder as? NSTextView)?.string == "words" }, "the word that was typed")
    }

    /// ⌘F from Settings, with History closed: the search has the keyboard, not
    /// the list. Opened without a request, the list has it.
    func testSearchAskedBeforeTheWindowOpensWins() async throws {
        _ = try dictate(["First words."])
        let state = harness.makeState()
        state.reloadHistoryForTests()
        state.historyRequest = .search
        let window = try await open(state)
        XCTAssertTrue(window.firstResponder is NSTextView, "\(String(describing: window.firstResponder))")
        XCTAssertNil(state.historyRequest)
    }

    /// After Return, a new name and Return the arrows still work, and after
    /// Escape as well.
    func testTheListHasTheKeyboardAfterARename() async throws {
        let id = try recording("We ship on Friday.")
        _ = try recording("The older one.", before: 600)
        let state = harness.makeState()
        state.coverHistoryText = false
        let window = try await open(state)
        let list = try XCTUnwrap(window.firstResponder as? NSTableView)
        let row = list.selectedRow

        try press("\r", kVK_Return, in: window)
        try await waitUntil({ window.firstResponder is NSTextView }, "the name field")
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        field.insertText("New plans", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try press("\r", kVK_Return, in: window)
        try await waitUntil({ window.firstResponder === list }, "the list, after Return")
        XCTAssertEqual(state.recordings.first { $0.id == id }?.title, "New plans")

        try press("\r", kVK_Return, in: window)
        try await waitUntil({ window.firstResponder is NSTextView }, "the name field again")
        try press("\u{1B}", kVK_Escape, in: window)
        try await waitUntil({ window.firstResponder === list }, "the list, after Escape")
        XCTAssertEqual(state.recordings.first { $0.id == id }?.title, "New plans")

        try press("\u{F701}", kVK_DownArrow, in: window)
        try await waitUntil({ list.selectedRow == row + 1 }, "the arrow moved the choice")
    }

    /// Search, then a click on what was found: Space and ⌘C mean the row, also
    /// when it was chosen before. The name of a day is not a row to choose.
    func testAClickOnARowTakesTheKeyboardOutOfTheSearch() async throws {
        _ = try dictate(["First words.", "Second words."])
        let state = harness.makeState()
        state.coverHistoryText = false
        state.reloadHistoryForTests()
        // macOS leaves the caret in the search only in the window in front.
        let window = try await open(RecordingsWindow(state: state), inFront: true)
        let list = try XCTUnwrap(window.firstResponder as? NSTableView)
        let chosen = list.selectedRow

        for row in [chosen, chosen + 1] {
            state.historyRequest = .search
            try await waitUntil({ window.firstResponder is NSTextView }, "the search field")
            try await click(row: 0, of: list, in: window)
            XCTAssertTrue(window.firstResponder is NSTextView, "the name of a day leaves the caret where it is")
            try await click(row: row, of: list, in: window)
            try await waitUntil({ window.firstResponder === list }, "the list, after a click on row \(row)")
        }
    }

    /// Space plays what is chosen, and no letter search in the table takes it
    /// first. Held down it is still one press.
    func testSpaceReachesThePlayerBeforeTheTable() async throws {
        let entries = try dictate(["First words."])
        let state = harness.makeState()
        state.reloadHistoryForTests()
        var played = 0
        let list = RecordingsList(
            state: state,
            selection: .constant(Set(entries.map(\.id))),
            days: LibraryIndex.days(dictations: state.history, recordings: [], scope: .all, found: nil),
            onRename: { _, _ in },
            onDelete: { _ in },
            onPlay: {
                played += 1
                return true
            }
        )
        // A sidebar, as in the window: alone, a list does not take the keyboard.
        let window = try await open(NavigationSplitView { list } detail: { EmptyView() })
        XCTAssertTrue(window.firstResponder is NSTableView, "\(String(describing: window.firstResponder))")
        try press(" ", kVK_Space, in: window)
        try await waitUntil({ played == 1 }, "it plays")
        for _ in 0..<3 { try press(" ", kVK_Space, isRepeat: true, in: window) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(played, 1)
    }

    /// The flag lands on the recording that is open, at the moment it stands at.
    func testTheFlagChordFlagsTheOpenRecording() async throws {
        let id = try recording("We ship on Friday.", sound: 4)
        let state = harness.makeState()
        state.coverHistoryText = false
        state.isHistoryInFront = { true }
        _ = try await open(state)
        harness.momentFlagMonitor.onPress?()
        try await waitUntil({ state.momentFlags(for: id).count == 1 }, "a flag")
    }
}

/// The window a person works in. A test never is in front.
private final class WindowInFront: NSWindow {
    override var isKeyWindow: Bool { true }
}

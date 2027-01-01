import AppKit
import AVFoundation
import Carbon.HIToolbox
import DictationAudio
import DictationCore
import SwiftUI
import XCTest

/// Stays where it is put, in the size it is given. AppKit brings a titled window
/// onto the screen even when it is ordered to the back, and cuts it to the
/// height of the screen. There it would lie behind the windows of whoever runs
/// the tests, and a slow Mac would draw it again and again.
private class SizedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Says that it is in front, where a test never brings a window: anywhere else a
/// list may take the first click without choosing.
private final class FrontWindow: SizedWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// The keys that work while the window is in front. Each one does something a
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
        for _ in 0..<12_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }

    private func notice(_ message: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<12_000 {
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

    /// The key Mik pressed in the window, and nothing happened.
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
    func testTheFlagChordReachesTheRecordingOpenInTheWindow() {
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
        XCTAssertEqual(FlagHint.text(.controlCommandM), "Bookmark this moment (⌃⌘M)")
        XCTAssertEqual(FlagHint.text(nil), "Bookmark this moment")
        L10n.shared.language = .hebrew
        XCTAssertTrue(FlagHint.text(.controlCommandM).hasSuffix("(\u{2066}⌃⌘M\u{2069})"))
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

    /// Whoever reads the translation copies that, with ⌘C as with the button.
    func testCopyTakesTheVersionThatIsRead() async throws {
        let entries = try dictate(["We ship on Friday."])
        let state = harness.makeState()
        state.reloadHistoryForTests()
        let entry = try XCTUnwrap(state.history.first)
        state.recordTranslatedText("Wir liefern am Freitag.", in: "de", for: entry.id)
        XCTAssertTrue(state.copyItems(Set(entries.map(\.id))))
        XCTAssertEqual(harness.copied.last, "Wir liefern am Freitag.")
    }

    func testCopyInTheWindowTakesTheOpenRecordingTab() async throws {
        let id = try recording("The full conversation.")
        let state = harness.makeState(), model = WindowModel()
        state.coverHistoryText = false
        state.reloadRecordings()
        var saved = try XCTUnwrap(state.recordings.first { $0.id == id })
        let summary = MeetingSummary(overview: "A short account.", actionItems: [])
        saved.summary = summary
        try store.write(saved)
        state.reloadRecordings()
        let window = try await open(state, at: id, model: model)
        model.recordingTab = .summary
        XCTAssertTrue(window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true)
        try await waitUntil({ !self.harness.copied.isEmpty }, "the summary is copied")
        XCTAssertEqual(harness.copied.last, summary.markdown)

        state.dropMomentFlag(label: "Opening", at: 1, itemID: id)
        XCTAssertTrue(state.copyItems([id], recordingTab: .moments))
        XCTAssertTrue(try XCTUnwrap(harness.copied.last).contains("Opening"))
        XCTAssertTrue(state.copyItems([id], recordingTab: .notes))
        XCTAssertEqual(harness.copied.last, state.plainTranscript(id), "there is no Notes tab")
    }

    /// A short solo voice note hides the speaker's name on screen, so Copy and ⌘C omit it too.
    func testCopyOfAShortVoiceNoteOmitsTheSpeakerName() throws {
        let note = MeetingRecordingMetadata(
            startedAt: Date(), duration: 5, title: nil,
            systemAudio: SystemAudioSummary(wasRequested: false)
        )
        let store = try store
        try store.write(note)
        try store.write(
            MeetingTranscript(utterances: [MeetingUtterance(channel: .microphone, start: 0, end: 5, text: "Pick up bread.")]),
            for: note.id
        )
        let state = harness.makeState()
        state.reloadRecordings()
        let saved = try XCTUnwrap(state.recordings.first { $0.id == note.id })

        XCTAssertTrue(state.copyItems([note.id]))
        XCTAssertEqual(harness.copied.last, "00:00:00\nPick up bread.")
        XCTAssertTrue(state.copyRecording(saved, tab: .said))
        XCTAssertEqual(harness.copied.last, "00:00:00\nPick up bread.")

        // The Mac's sound is somebody else: then a copy says who said what.
        try store.write(
            MeetingTranscript(utterances: [
                MeetingUtterance(channel: .microphone, start: 0, end: 2, text: "Pick up bread."),
                MeetingUtterance(channel: .system, start: 2, end: 5, text: "And milk."),
            ]),
            for: note.id
        )
        let again = harness.makeState()
        again.reloadRecordings()
        XCTAssertTrue(again.copyItems([note.id]))
        XCTAssertEqual(harness.copied.last, "You · 00:00:00\nPick up bread.\n\nOthers · 00:00:02\nAnd milk.")
    }

    // MARK: The window itself

    /// The window with one thing open in it, or on Home.
    private func open(
        _ state: AppState, at id: UUID? = nil, player: RecordingPlayer = RecordingPlayer(),
        model: WindowModel = WindowModel(), size: NSSize = NSSize(width: 1000, height: 660),
        inFront: Bool = false
    ) async throws -> NSWindow {
        if let id { model.open(id) }
        let content = NSHostingController(rootView: RambleWindow(state: state, window: model, player: player))
        let window = inFront ? FrontWindow(contentViewController: content) : SizedWindow(contentViewController: content)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        self.window = window
        try await Task.sleep(for: .milliseconds(400))
        // The list or the search has the keyboard some 40 ms after the window is
        // there. On a Mac that stands still it took up to five seconds, and a key
        // pressed before that went nowhere. The first page has neither.
        if !model.page.isAlone {
            try await waitUntil({ window.firstResponder is NSTableView || window.firstResponder is NSTextView }, "the keyboard")
        }
        XCTAssertEqual(window.contentView?.frame.size, size, "on \(NSScreen.screens.map(\.frame))")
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

    /// An ordinary click in the middle of a row, given to the view that lies
    /// there: before macOS 27 one through the queue chooses nothing in a window
    /// that is not really in front.
    private func click(_ row: Int, of table: NSTableView, in window: NSWindow) throws {
        let area = table.rect(ofRow: row)
        let place = table.convert(NSPoint(x: area.midX, y: area.midY), to: nil)
        let view = try XCTUnwrap(window.contentView?.superview?.hitTest(place))
        // The table reads the end of the click from the queue.
        NSApp.postEvent(try mouse(.leftMouseUp, at: place, in: window), atStart: false)
        view.mouseDown(with: try mouse(.leftMouseDown, at: place, in: window))
    }

    /// Before macOS 27 a gesture on a row, also one for a double click, takes the
    /// ordinary click from the list, and the recording stays shut. The click of a
    /// test does not go that way, so this looks at what a row is made of.
    func testNoGestureStandsOnARow() {
        let row = String(reflecting: ListRow.Body.self)
        XCTAssertTrue(row.contains("ContextMenu"), "the whole row is named here, down to its menu: \(row)")
        XCTAssertFalse(row.contains("Gesture"), row)
    }

    /// A click opens a recording as it opens a dictation.
    func testAClickOpensWhateverTheRowHolds() async throws {
        let newer = try recording("We ship on Friday.", before: 2)
        let older = try recording("The older one.", before: 4)
        let said = try XCTUnwrap(try dictate(["First words."]).first)
        let state = harness.makeState()
        state.coverHistoryText = false
        state.reloadHistoryForTests()
        let model = WindowModel()
        let window = try await open(state, at: newer, model: model, inFront: true)
        let list = try XCTUnwrap(window.firstResponder as? NSTableView)
        let row = list.selectedRow

        try click(row + 1, of: list, in: window)
        try await waitUntil({ model.page.open == older }, "a click on a recording opens it")
        try click(row - 1, of: list, in: window)
        try await waitUntil({ model.page.open == said.id }, "a click on a dictation opens it")
        try click(row, of: list, in: window)
        try await waitUntil({ model.page.open == newer }, "and back to a recording")
    }

    /// Clicks the title of a recording's page, and gives the field that opens.
    private func openTitle(of id: UUID, in state: AppState, model: WindowModel) async throws -> NSTextView {
        let window = try await open(state, at: id, model: model)
        // The first line of the page, right of the list.
        try click(at: NSPoint(x: WindowShape.listWidth + 80, y: 660 - 82), in: window)
        try await waitUntil({ window.firstResponder is NSTextView }, "a click on the title opens a field")
        return try XCTUnwrap(window.firstResponder as? NSTextView)
    }

    /// On macOS 26 the caret went to the search field, and the name with it.
    func testAClickOnTheTitleWritesThere() async throws {
        let id = try recording("We ship on Friday.")
        let state = harness.makeState()
        state.coverHistoryText = false
        let field = try await openTitle(of: id, in: state, model: WindowModel())
        XCTAssertEqual(field.string, "Plans", "the title, not the search")

        field.insertText("New plans", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try press("\r", kVK_Return, in: try XCTUnwrap(window))
        try await waitUntil({ state.recordings.first { $0.id == id }?.title == "New plans" }, "the new name")
    }

    /// The title stood open, and the recording got its name elsewhere.
    func testAnUntouchedTitleWritesNoName() async throws {
        let id = try recording("We ship on Friday.")
        let state = harness.makeState()
        state.coverHistoryText = false
        let model = WindowModel()
        _ = try await openTitle(of: id, in: state, model: model)
        state.renameRecording(id, title: "Named in the list")
        try await Task.sleep(for: .milliseconds(100))

        model.go(to: .home)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(state.recordings.first { $0.id == id }?.title, "Named in the list")
    }

    /// The list has the keyboard when the window opens, without a click.
    func testTheListAnswersToTheKeyboardAtOnce() async throws {
        let entries = try dictate(["First words.", "Second words."])
        let newest = try XCTUnwrap(entries.first { $0.text == "Second words." })
        let state = harness.makeState()
        state.coverHistoryText = false
        state.reloadHistoryForTests()
        let window = try await open(state, at: newest.id)
        XCTAssertTrue(window.firstResponder is NSTableView, "\(String(describing: window.firstResponder))")

        XCTAssertTrue(window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true)
        try await waitUntil({ self.harness.copied.last == "Second words." }, "what is open is chosen, and copied")

        try press("\u{F701}", kVK_DownArrow, in: window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true)
        try await waitUntil({ self.harness.copied.last == "First words." }, "the arrow moved the choice")
    }

    /// Covered words are not copied by a key either.
    func testCoveredWordsAreNotCopied() async throws {
        let entries = try dictate(["First words."])
        let state = harness.makeState()
        state.coverHistoryText = true
        state.reloadHistoryForTests()
        let window = try await open(state, at: entries.first?.id)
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

    func testAnOpenSearchFollowsCorrectionsAndChangesBehindThePage() async throws {
        let id = try recording("Lighthouse")
        let state = harness.makeState(), model = WindowModel()
        state.coverHistoryText = false
        state.reloadRecordings()
        let window = try await open(state, at: id, model: model)
        let line = try XCTUnwrap(state.transcript(for: id).first)
        model.search.query = "lighthouse"
        try await waitUntil({ model.search.results?.exact.first?.id == id }, "the recording")
        state.fixWordInRecording(recordingID: id, utteranceID: line.id, WordCorrection(
            wordIndex: 0, spoken: "Lighthouse", written: "Harbour", replaceAll: false, always: false
        ))
        try await waitUntil({ model.search.results?.exact.isEmpty == true }, "the old passage is gone")

        model.isListHidden = true
        try await waitUntil({ !(window.firstResponder is NSTableView) }, "the sidebar is hidden")
        let entry = HistoryEntry(date: Date(), text: "Lighthouse", audioFileName: nil)
        state.history = [entry]
        try await waitUntil({ model.search.results?.exact.first?.id == entry.id }, "a match while the list is hidden")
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

    /// ⌘F with the window closed: the search has the keyboard, not the list.
    /// Opened without a request, the list has it.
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
        let window = try await open(state, at: id)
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
        // In the first minutes of a day the older one was made yesterday, and
        // the name of that day stands between the two.
        try await waitUntil({ list.selectedRow > row }, "the arrow moved the choice")
    }

    /// ⌘F while a name is written: the name is kept, and the caret stays in the
    /// search.
    func testSearchKeepsTheKeyboardWhenANameWasBeingWritten() async throws {
        let id = try recording("We ship on Friday.")
        let state = harness.makeState()
        state.coverHistoryText = false
        let window = try await open(state, at: id)
        try press("\r", kVK_Return, in: window)
        try await waitUntil({ window.firstResponder is NSTextView }, "the name field")
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        field.insertText("New plans", replacementRange: NSRange(location: 0, length: field.string.utf16.count))

        state.historyRequest = .search
        try await waitUntil({ state.recordings.first { $0.id == id }?.title == "New plans" }, "the name is kept")
        try await Task.sleep(for: .milliseconds(200))
        let search = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(search.string, "", "the search, not the name")
    }

    /// Escape leads from an opened page of Settings back to the first one, whether the list or
    /// nothing has the keyboard.
    func testEscapeLeadsBackFromAnOpenedPageOfSettings() async throws {
        let model = WindowModel()
        let window = try await open(harness.makeState(), model: model, size: NSSize(width: 1_280, height: 800))
        for hasTheList in [true, false] {
            model.openSettings(.privacy)
            try await Task.sleep(for: .milliseconds(400))
            if !hasTheList { window.makeFirstResponder(window.contentView) }
            try press("\u{1B}", kVK_Escape, in: window)
            try await waitUntil({ model.settingsGroup == .dictation }, "the first page of Settings")
            XCTAssertEqual(model.page, .settings)
        }
    }

    /// Space plays the chosen recording, and no letter search in the table
    /// takes it first. Held down it is still one press. Nobody hears it: the
    /// player renders into nothing.
    func testSpaceReachesThePlayerBeforeTheTable() async throws {
        let id = try recording("We ship on Friday.", sound: 4)
        let state = harness.makeState()
        state.coverHistoryText = false
        let engine = AVAudioEngine()
        let player = RecordingPlayer(engine: engine)
        let stereo = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 1_024)
        defer { player.unload() }
        let window = try await open(state, at: id, player: player)
        XCTAssertTrue(window.firstResponder is NSTableView)
        XCTAssertFalse(player.isPlaying)

        try press(" ", kVK_Space, in: window)
        try await waitUntil({ player.isPlaying }, "Space plays")
        XCTAssertEqual(player.loadedID, id)
        for _ in 0..<3 {
            try press(" ", kVK_Space, isRepeat: true, in: window)
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertTrue(player.isPlaying, "held down it is one press")
        }
        try press(" ", kVK_Space, in: window)
        try await waitUntil({ !player.isPlaying }, "Space pauses")
    }

    /// The flag lands on the recording that is open, at the moment it stands at.
    func testTheFlagChordFlagsTheOpenRecording() async throws {
        let id = try recording("We ship on Friday.", sound: 4)
        let state = harness.makeState()
        state.coverHistoryText = false
        state.isHistoryInFront = { true }
        _ = try await open(state, at: id)
        harness.momentFlagMonitor.onPress?()
        try await waitUntil({ state.momentFlags(for: id).count == 1 }, "a flag")
    }

    /// With the list folded away there is no table holding focus, so Escape on an opened
    /// Settings sub-page still needs its own `.cancelAction` shortcut to return to the first page.
    func testEscapeLeavesASettingsSubPageWhenTheListIsHidden() async throws {
        let state = harness.makeState(), model = WindowModel()
        let window = try await open(state, model: model)
        model.isListHidden = true
        model.openSettings(.shortcuts)
        try await waitUntil({ !(window.firstResponder is NSTableView) }, "the list is hidden")
        try await Task.sleep(for: .milliseconds(150))

        try press("\u{1B}", kVK_Escape, in: window)
        try await waitUntil({ model.settingsGroup == .dictation }, "Escape returns to the first page of Settings")
        XCTAssertEqual(model.page, .settings)
    }
}

@MainActor
extension XCTestCase {
    /// An ordinary click through this program's own queue, as AppKit reads it.
    func click(at place: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try mouse(type, at: place, in: window), atStart: false)
        }
        // Waits for the end of the click and not for a pause: a slow Mac draws
        // the page for longer than any pause, and the click stayed in the queue.
        let end = try XCTUnwrap(NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: 0, data1: 0x636C_6963, data2: 0
        ))
        NSApp.postEvent(end, atStart: false)
        let limit = Date(timeIntervalSinceNow: 20)
        while let event = NSApp.nextEvent(matching: .any, until: limit, inMode: .default, dequeue: true) {
            if event.type == end.type, event.data1 == end.data1 { return }
            NSApp.sendEvent(event)
        }
        XCTFail("the click was not read in 20 seconds")
    }

    func mouse(_ type: NSEvent.EventType, at place: NSPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: place, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        ))
    }
}

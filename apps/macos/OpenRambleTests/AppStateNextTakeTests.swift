import AppKit
import DictationCore
import XCTest

/// The person presses the key again while their last words are still being
/// written. What the key, Escape and the block do then.
@MainActor
final class AppStateNextTakeTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        harness.transcription.delay = .milliseconds(300)
        harness.inserter.frontmost = app("Letter")
    }

    override func tearDown() async throws { harness.tearDown() }

    private func app(_ name: String) -> TargetApplication {
        TargetApplication(bundleIdentifier: "test.\(name)", processIdentifier: 7, localizedName: name)
    }

    private func until(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool
    ) async throws {
        for _ in 0..<1_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("waited in vain for \(what)", file: file, line: line)
        throw CancellationError()
    }

    /// The first take is said and not written yet.
    private func firstTakeIsBeingWritten() async throws -> AppState {
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        harness.monitor.onPress?()
        try await until("the microphone") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until("the recognizer") { state.dictationState == .transcribing }
        // The microphone is free again.
        try await until("the microphone to close") { await harness.capture.stopCount == 1 }
        return state
    }

    private func pressAgain() async throws {
        harness.monitor.onPress?()
        try await until("the second microphone") { await harness.capture.startCount == 2 }
    }

    func testBothTakesLandInTheirOwnWindows() async throws {
        let state = try await firstTakeIsBeingWritten()
        harness.inserter.frontmost = app("Chat")
        try await pressAgain()
        XCTAssertEqual(state.dictationState, .transcribing)
        harness.monitor.onRelease?()
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let destinations = await harness.inserter.destinations
        XCTAssertEqual(destinations.map { $0?.localizedName }, ["Letter", "Chat"])
        let isRecording = await harness.capture.isRecording
        XCTAssertFalse(isRecording)
    }

    /// Words that go to the app they were started in go there take by take:
    /// the app of the take being written is not the next one's.
    func testTheAppOfTheFirstTakeIsNotTheNextOnes() async throws {
        let state = try await firstTakeIsBeingWritten()
        // Turned on while the first take runs, or before it: the same.
        state.targetAppLockEnabled = true
        state.lockOriginTargetIfNeeded(app("Letter"))
        harness.inserter.frontmost = app("Chat")
        try await pressAgain()
        harness.monitor.onRelease?()
        // The person looks at a third window before either text is there.
        harness.inserter.frontmost = app("Reading")
        try await until("the second to be the one that runs") {
            state.lockedOriginTarget?.localizedName != "Letter" && state.lockedOriginTarget != nil
        }
        XCTAssertEqual(state.lockedOriginTarget?.localizedName, "Chat")
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let destinations = await harness.inserter.destinations
        XCTAssertEqual(destinations.map { $0?.localizedName }, ["Letter", "Chat"])
    }

    /// Right ⌘ and Return, pressed long enough after the first take for a
    /// microphone to be open.
    func testAShortcutDropsOnlyWhatItsKeyBegan() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onAbortShortcut?()
        try await until("the first") { state.dictationState == .idle }
        let (inserted, isRecording) = await (harness.inserter.insertedTexts, harness.capture.isRecording)
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertFalse(isRecording)
    }

    func testEscapeTakesBackTheTakeSaidLast() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onEscape?()
        XCTAssertEqual(state.dictationState, .transcribing)
        XCTAssertEqual(state.lastNotice?.message, L10n.tr("Dictation cancelled."))
        try await until("the first") { state.dictationState == .idle }
        let (inserted, isRecording) = await (harness.inserter.insertedTexts, harness.capture.isRecording)
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertFalse(isRecording)
    }

    func testADoubleTapListensHandsFree() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onDoubleTap?()
        XCTAssertTrue(state.isHandsFreeActive)
        XCTAssertTrue(harness.monitor.isHandsFreeActive, "the next press has to stop it")
        try await until("the second to be the one that runs") { state.dictationState == .listening }
        XCTAssertTrue(harness.monitor.isHandsFreeActive)
        harness.monitor.onSingleTapWhileHandsFree?()
        XCTAssertFalse(harness.monitor.isHandsFreeActive, "the next press is a new take")
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
    }

    /// The release never comes on a Mac that sleeps, and the microphone must
    /// not stay on.
    func testSleepEndsTheTakeThatIsBeingSaid() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await until("both") { await harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let isRecording = await harness.capture.isRecording
        XCTAssertFalse(isRecording)
    }

    /// The first words cannot land while the second take is on its way. Nobody
    /// has seen them, so the block shows them when that one is over.
    func testWordsThatCouldNotLandMeanwhileAreShownAfterwards() async throws {
        await harness.inserter.setError(.pasteNotRead)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the first to fail") { state.recoveredText != nil }
        await harness.inserter.setError(nil)
        harness.transcription.text = "Second take"
        try await until("the second") { await harness.inserter.insertedTexts.count == 1 && state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.recoveredText, "Ping test")
        XCTAssertEqual(Set(state.history.map(\.text)), ["Ping test", "Second take"])
    }
}

extension AppStateNextTakeTests {
    func testDeletingAContinuedRowCancelsTheRetryOfItsLastSegment() async throws {
        let state = try await firstTakeIsBeingWritten()
        try await until("the first row") { state.dictationState == .idle && !state.history.isEmpty }
        let first = try XCTUnwrap(state.history.first)
        harness.transcription.text = "Blue lantern"
        await harness.inserter.setError(.clipboardWriteFailed)
        state.beginContinueLastTake(entry: first)
        try await until("the continuation") { state.dictationState == .listening }
        state.controller?.stopHandsFree()
        try await until("the failed paste") { state.dictationState == .idle && state.waitingWords != nil }
        let joined = try XCTUnwrap(state.history.first)
        XCTAssertEqual(joined.id, first.id)
        XCTAssertTrue(joined.text.hasSuffix("Blue lantern"))
        XCTAssertEqual(state.recoveredText, "Blue lantern")

        await harness.inserter.setError(nil)
        state.retryRecoveredText()
        state.deleteHistoryEntry(joined)
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.lastTakeText)
        XCTAssertFalse(state.isRecoveryOperationActive)
        XCTAssertEqual(state.dictationState, .idle)
    }
}

extension AppStateNextTakeTests {
    func testRestoredCardAndPasteLastUseTheirOwnWords() async throws {
        await harness.inserter.setError(.clipboardWriteFailed)
        let state = try await firstTakeIsBeingWritten()
        try await pressAgain()
        harness.monitor.onRelease?()
        try await until("the failed paste") { state.recoveredText != nil }
        await harness.inserter.setError(nil)
        harness.transcription.text = "Later take"
        try await until("the later take") { state.dictationState == .idle && state.lastDictation != nil }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.lastTakeText, "Later take")
        state.pasteLastTake()
        try await until("the shortcut") { state.dictationState == .idle }
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        state.performWaitingAction()
        try await until("the card") { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Later take", "Later take", "Ping test"])
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(state.lastTakeText, "Later take")
    }
}

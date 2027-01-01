import AppKit
import DictationCore
import os
import XCTest

/// The block AppState drives while words wait, recorded.
@MainActor
final class RecordingWaitingOverlay: OverlayPresenting, WaitingWordsPresenting {
    var onWaitingAction: (() -> Void)?
    var onWaitingLater: (() -> Void)?
    var onWaitingHoverChange: ((Bool) -> Void)?
    private(set) var shown: [WaitingWords?] = []
    private(set) var outcomes: [TakeOutcome] = []
    private(set) var keyDown: [Bool] = []
    private(set) var key: DictationHotkey?

    nonisolated func present(_ state: DictationState, elapsed: TimeInterval) async {}
    nonisolated func dismiss() async {}
    nonisolated func presentNotice(_ notice: DictationNotice) async {}

    func setWaiting(_ waiting: WaitingWords?, key: DictationHotkey) {
        shown.append(waiting)
        self.key = key
    }

    func showOutcome(_ outcome: TakeOutcome) { outcomes.append(outcome) }
    func setKeyDown(_ down: Bool) { keyDown.append(down) }
}

/// Words that could not land wait where the person works.
///
/// One tap of the dictation key pastes them, or copies them while typing is
/// protected. Later keeps them in History, one chord away. Holding the key
/// starts a new take. Nothing sends anyone to the menu bar.
@MainActor
final class AppStateWaitingWordsTests: XCTestCase {
    private var harness: AppHarness!
    private var block: RecordingWaitingOverlay!

    override func setUp() async throws {
        harness = try AppHarness()
        block = RecordingWaitingOverlay()
        harness.overlayOverride = block
        harness.inserter.frontmost = TargetApplication(
            bundleIdentifier: "com.apple.Notes", processIdentifier: 42, localizedName: "Notes"
        )
        // A press here is a tap however slow the machine is. A loaded runner
        // once took longer than a short limit between press and release, and
        // the tap became a hold. The tests about a hold set their own limit.
        harness.waitingTapLimit = .seconds(30)
    }

    override func tearDown() async throws { harness.tearDown() }

    private func settle(_ iterations: Int = 30) async {
        for _ in 0..<iterations {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The block draws the dictation key, so it has to know the one that is
    /// set from the start, and every change, whether or not words wait. It
    /// used to learn the key only when words waited, and drew the default
    /// Right ⌘ for anyone who had chosen another.
    func testTheBlockKnowsTheChosenKeyFromTheStart() async throws {
        harness.defaults.set(DictationHotkey.rightOption.rawValue, forKey: "hotkey")
        let state = harness.makeState()
        await settle()
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.key, .rightOption)

        state.hotkey = .fn
        XCTAssertEqual(block.key, .fn, "a change reaches it with nothing waiting")
    }

    /// A take whose paste fails with `failure`, at rest again.
    private func takeThatCannotLand(
        _ failure: TextInsertionError, inRamble: Bool = false
    ) async throws -> AppState {
        try harness.installModelMarker()
        let state = harness.makeState()
        state.isHistoryInFront = { inRamble }
        await state.refreshModelState()
        await harness.inserter.setError(failure)
        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.waitingWords == nil || state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        return state
    }

    /// A take whose paste fails with `failure` while clipboard writing also
    /// fails, exercising the uncopied interactive fallback block.
    private func takeThatWaitsUncopied(_ failure: TextInsertionError) async throws -> AppState {
        harness.copyFailure = TextInsertionError.clipboardWriteFailed
        let state = try await takeThatCannotLand(failure)
        harness.copyFailure = nil
        return state
    }

    private func tap() async {
        harness.monitor.onPress?()
        await settle(4)
        harness.monitor.onRelease?()
        await settle()
    }

    // MARK: Words Voice Lock left out

    /// A take the lock left without a word, and what another voice said in it.
    /// Somebody talks, in bursts and over a soft hiss. Only a voice can be refused.
    private static let somebody: [Float] = {
        var chance = MadeUpVoice.Chance(seed: 7)
        var last = 0.0
        return (0..<32_000).map { i in
            let white = 2 * chance.next() - 1
            let hiss = white - 0.65 * last
            last = white
            let turn = 2 * Double.pi * Double(i) / 16_000
            let burst = pow(max(0, sin(turn * 1.3)), 2)
            let folds = sin(turn * 150) + 0.5 * sin(turn * 300) + 0.02 * sin(turn * 2_100)
            return Float((0.0004 + 0.01 * burst) * hiss + 0.05 * burst * folds)
        }
    }()

    private func takeOfAnotherVoice(
        keeping retention: HistoryRetention = .forever, sound: [Float] = AppStateWaitingWordsTests.somebody,
        whileRecording: () -> Void = {}
    ) async throws -> AppState {
        try harness.installModelMarker()
        // The lock can only tell voices apart with its own model.
        try harness.installDiarizationModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        await harness.capture.setBufferedSamples(sound)
        let state = harness.makeState()
        state.historyRetention = retention
        await state.refreshModelState()
        for _ in 0..<12_000 where !state.isEngineReady { try await Task.sleep(for: .milliseconds(5)) }
        await recognizer.setNextSamples([
            ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true),
            ASRResult(text: "see you on friday", audioDuration: 2, processingDuration: 0),
        ])
        harness.monitor.onPress?()
        await settle()
        whileRecording()
        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        return state
    }

    func testVoiceLockNeverOffersOtherSpeechForTheNextTap() async throws {
        let state = try await takeOfAnotherVoice()
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.lastTakeText)
        XCTAssertTrue(state.menuTakes.isEmpty)
        XCTAssertEqual(state.history.map(\.text), [""], "History keeps the sound and none of the words")
        XCTAssertTrue(harness.copied.isEmpty)
        XCTAssertTrue(block.shown.compactMap { $0 }.isEmpty)
        let typed = await harness.inserter.insertedTexts
        XCTAssertTrue(typed.isEmpty)
    }

    /// The lock can miss its own person. With History off they are told, and
    /// the sound stays until Ramble quits, not for recovery at the next start.
    func testATakeOfAnotherVoiceStaysUntilQuitWhenHistoryIsOff() async throws {
        let state = try await takeOfAnotherVoice(keeping: .never)
        let paths = AppPaths(root: harness.root)
        for _ in 0..<12_000 where try !recordings(in: paths.takes()).isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(try recordings(in: paths.takes()), [])
        XCTAssertEqual(try recordings(in: paths.audioRecovery()), [])
        XCTAssertNil(state.waitingWords)
        for _ in 0..<12_000 where state.lastNotice == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.lastNotice?.topic, .notYou)
        let held = try XCTUnwrap(state.history.first)
        XCTAssertEqual(state.history.map(\.text), [""])
        XCTAssertNotNil(held.voiceLockDeviceKey, "recognized again, it still belongs to the same voice")
        let sound = try XCTUnwrap(state.historyAudioURL(for: held))

        state.forgetWhatStaysUntilQuit()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sound.path))
        XCTAssertTrue(harness.makeState().history.isEmpty)
    }

    /// The lock also stays blank where nobody talked, and then nobody was refused. Neither
    /// History nor the line on the screen may say so.
    func testATakeWithoutAVoiceOnlySaysThatNothingWasRecognized() async throws {
        let state = try await takeOfAnotherVoice(sound: [Float](repeating: 0.1, count: 32_000))
        for _ in 0..<12_000 where state.lastNotice == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.lastNotice?.topic, .nothingRecognized)
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertNil(entry.isVoiceRefused)
        XCTAssertEqual(entry.wordlessTitle, "Nothing recognized")
        XCTAssertNotNil(entry.voiceLockDeviceKey, "recognized again, it still belongs to the same voice")
    }

    /// Quitting takes nothing from a History that is kept.
    func testQuittingLeavesAKeptHistoryAlone() async throws {
        let state = try await takeOfAnotherVoice()
        state.forgetWhatStaysUntilQuit()
        XCTAssertNotNil(state.historyAudioURL(for: try XCTUnwrap(state.history.first)))
    }

    /// Headphones can go away before the words are ready. The take belongs to
    /// the microphone it was recorded on, and is checked again against that one.
    func testATakeOfAnotherVoiceRemembersTheMicrophoneItWasRecordedOn() async throws {
        let current = OSAllocatedUnfairLock(initialState: "headphones")
        harness.activeInputDeviceUIDOverride = { _ in current.withLock { $0 } }
        harness.defaults.set(true, forKey: "voiceLockEnabled")
        let state = try await takeOfAnotherVoice { current.withLock { $0 = "built-in" } }
        XCTAssertEqual(state.history.map(\.voiceLockDeviceKey), ["headphones"])
    }

    private func recordings(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".wav") }
    }

    /// Default retries respect the lock even after a relaunch or a settings
    /// change. Only the explicit action on the blank entry may bypass it.
    func testATakeOfAnotherVoiceHasNoWordsUntilThePersonAsks() async throws {
        let state = try await takeOfAnotherVoice()
        let entry = try XCTUnwrap(state.history.first)
        XCTAssertNotNil(entry.voiceLockDeviceKey)
        XCTAssertEqual(entry.wordlessTitle, "Your voice wasn’t heard")
        for _ in 0..<12_000 where state.lastNotice == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.lastNotice?.topic, .notYou)
        XCTAssertNotNil(state.historyAudioURL(for: entry))

        for app in [state, harness.makeState()] {
            app.voiceLockEnabled = false
            for _ in 0..<12_000 where !app.isEngineReady { try await Task.sleep(for: .milliseconds(5)) }
            let recognizer = try XCTUnwrap(harness.recognizer as? ReadinessControlledRecognizer)
            await recognizer.setFileResult(ASRResult(text: "see you on friday", audioDuration: 2, processingDuration: 0))
            let decodes = await recognizer.fileDecodes
            app.retranscribeHistoryEntry(entry)
            for _ in 0..<12_000 where app.isRetranscribing || app.lastNotice?.message != "Still nothing recognized." {
                try await Task.sleep(for: .milliseconds(5))
            }
            let after = await recognizer.fileDecodes
            XCTAssertEqual(after, decodes + 1, "it really was recognized again")
            XCTAssertEqual(app.lastNotice?.message, "Still nothing recognized.")
            XCTAssertEqual(app.history, [entry])
        }

        let relaunched = harness.makeState()
        relaunched.voiceLockEnabled = false
        for _ in 0..<12_000 where !relaunched.isEngineReady { try await Task.sleep(for: .milliseconds(5)) }
        let saved = try XCTUnwrap(relaunched.history.first)
        XCTAssertEqual(saved, entry)
        XCTAssertTrue(DictationPage.retranscribesWithoutLock(saved))
        relaunched.retranscribeHistoryEntry(saved, withoutVoiceLock: DictationPage.retranscribesWithoutLock(saved))
        for _ in 0..<12_000 where relaunched.isRetranscribing { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(relaunched.history.first?.id, entry.id)
        XCTAssertEqual(relaunched.history.first?.text, "See you on friday")
        XCTAssertNil(relaunched.history.first?.voiceLockDeviceKey)
    }

    // MARK: Auto-copy when paste cannot land

    func testNoTextFieldAutoCopiesToClipboardAndShowsCopiedCard() async throws {
        let state = try await takeThatCannotLand(.pasteNotRead)

        XCTAssertEqual(
            state.waitingWords,
            WaitingWords(words: "Ping test", cause: .noTextField, isCopied: true)
        )
        XCTAssertEqual(block.shown.last, state.waitingWords)
        XCTAssertEqual(harness.copied, ["Ping test"], "auto-copied straight to this Mac's clipboard")
        XCTAssertEqual(state.lastTakeText, "Ping test")
        XCTAssertEqual(state.history.first?.text, "Ping test", "and already in History")
    }

    /// The key tried out in Ramble's own window. The words are kept and copied
    /// as ever; only Home, where the person is, says something about them.
    func testAFirstTryInRambleSaysHowToGoOn() async throws {
        let state = try await takeThatCannotLand(.pasteNotRead, inRamble: true)

        XCTAssertEqual(
            state.waitingWords,
            WaitingWords(words: "Ping test", cause: .triedInRamble, isCopied: true)
        )
        XCTAssertEqual(block.shown.last, state.waitingWords)
        XCTAssertEqual(harness.copied, ["Ping test"])
        XCTAssertEqual(state.history.first?.text, "Ping test")
    }

    func testProtectedTypingAutoCopiesToClipboardImmediately() async throws {
        harness.typingProtection = TypingProtection(isOn: true, holder: "Terminal")
        let state = try await takeThatCannotLand(.secureInputActive)

        XCTAssertEqual(
            state.waitingWords,
            WaitingWords(words: "Ping test", cause: .typingProtected(by: "Terminal"), isCopied: true)
        )
        XCTAssertEqual(block.shown.last, state.waitingWords)
        XCTAssertEqual(block.key, .rightCommand)
        XCTAssertEqual(harness.copied, ["Ping test"])
        XCTAssertEqual(state.lastTakeText, "Ping test")
        XCTAssertEqual(state.history.first?.text, "Ping test")
    }

    func testAutoCopiedCardDismissesQuietlyOnEscapeOrClose() async throws {
        let state = try await takeThatCannotLand(.pasteNotRead)
        XCTAssertEqual(state.waitingWords?.isCopied, true)

        harness.monitor.onEscape?()

        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.outcomes, [], "no redundant Kept toast when already copied")
        XCTAssertEqual(harness.copied, ["Ping test"])
        XCTAssertEqual(state.lastTakeText, "Ping test")
    }

    func testAutoCopiedCardFadesAutomaticallyAndPausesWhileHovered() async throws {
        harness.copiedDismissDelay = .milliseconds(80)
        harness.copiedHoverResumeDelay = .milliseconds(80)
        let state = try await takeThatCannotLand(.pasteNotRead)
        XCTAssertEqual(state.waitingWords?.isCopied, true)

        // Hover pauses auto-dismiss past the initial delay.
        block.onWaitingHoverChange?(true)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertNotNil(state.waitingWords, "hover keeps the preview visible while reading")

        // Leaving hover resumes dismissal cleanly.
        block.onWaitingHoverChange?(false)
        for _ in 0..<12_000 where state.waitingWords != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.outcomes, [])
    }

    func testAfterAutoCopyTheKeyDictatesAgainImmediately() async throws {
        let state = try await takeThatCannotLand(.pasteNotRead)
        XCTAssertEqual(state.waitingWords?.isCopied, true)
        await harness.inserter.setError(nil)

        harness.monitor.onPress?()
        await settle()

        XCTAssertNil(state.waitingWords)
        let takes = await harness.capture.startCount
        XCTAssertEqual(takes, 2, "no half-second hold delay: starts dictating at once")
        harness.monitor.onRelease?()
        await settle()
    }

    func testClipboardWriteFailureFallsBackToUncopiedWaitingWords() async throws {
        let state = try await takeThatCannotLand(.clipboardWriteFailed)
        XCTAssertEqual(state.waitingWords?.cause, .notPasted)
        XCTAssertEqual(state.waitingWords?.isCopied, false)
        XCTAssertEqual(harness.copied, [])
    }

    func testDeleteAllBeforeRetryDispatchNeverCallsTheInserter() async throws {
        let state = try await takeThatWaitsUncopied(.targetChanged)
        await harness.inserter.setError(nil)
        state.retryRecoveredText()
        state.clearHistory()
        await settle()
        let sent = await harness.inserter.insertedTexts
        XCTAssertTrue(sent.isEmpty)
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertNil(state.lastTakeText)
        XCTAssertTrue(block.outcomes.isEmpty)
        XCTAssertEqual(state.dictationState, .idle)
    }

    func testDeleteAllBeforeRetryDispatchEndsThePasteAtOnce() async throws {
        let state = try await takeThatWaitsUncopied(.targetChanged)
        await harness.inserter.setError(nil)
        state.retryRecoveredText()
        state.clearHistory()
        XCTAssertFalse(state.isRecoveryOperationActive)
        XCTAssertEqual(state.dictationState, .idle)
        await settle()
        let sent = await harness.inserter.insertedTexts
        XCTAssertTrue(sent.isEmpty)
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertNil(state.lastTakeText)
        XCTAssertTrue(block.outcomes.isEmpty)
        XCTAssertEqual(state.dictationState, .idle)
    }

    func testDeleteAllDuringRetryTimeoutCannotRecopyOrShowWords() async throws {
        harness.recoveryInsertionDeadline = .milliseconds(100)
        let state = try await takeThatWaitsUncopied(.targetChanged)
        await harness.inserter.holdInsertions()
        state.pasteLastTake()
        await settle(2)
        XCTAssertTrue(state.isRecoveryOperationActive)
        state.clearHistory()
        let shown = block.shown.count
        await settle()
        await harness.inserter.releaseInsertions()
        await settle()
        XCTAssertTrue(harness.copied.isEmpty)
        XCTAssertEqual(block.shown.count, shown)
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertNil(state.recoveredText)
        XCTAssertTrue(state.menuTakes.isEmpty)
        XCTAssertFalse(state.isRecoveryOperationActive)
        XCTAssertEqual(state.dictationState, .idle)
    }

    func testDeletingRetriedEntryInvalidatesEvenAfterUndo() async throws {
        let state = try await takeThatWaitsUncopied(.targetChanged)
        let entry = try XCTUnwrap(state.history.first)
        await harness.inserter.setError(.clipboardRestoreFailed)
        await harness.inserter.holdInsertions()
        state.retryRecoveredText()
        await settle(3)
        state.deleteHistoryEntry(entry)
        XCTAssertTrue(state.putBackDeleted().contains(entry.id))
        await harness.inserter.releaseInsertions()
        await settle()
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertNil(state.recoveredText)
        XCTAssertNil(state.waitingWords)
        XCTAssertTrue(harness.copied.isEmpty)
    }

    func testHistoryOffInvalidatesPendingSuccessAndItsDeferredKeyPress() async throws {
        let state = try await takeThatWaitsUncopied(.targetChanged)
        await harness.inserter.setError(nil)
        await harness.inserter.holdInsertions()
        state.retryRecoveredText()
        await settle(3)
        harness.monitor.onPress?()
        state.historyRetention = .never
        state.historyRetention = .forever
        await harness.inserter.releaseInsertions()
        await settle()
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 1)
        XCTAssertTrue(block.outcomes.isEmpty)
        XCTAssertNil(state.lastTakeText)
        XCTAssertEqual(state.dictationState, .idle)
    }

    func testDeleteAllPendingPasteRetryDoesNotAutoCopyAndClearsEveryReferenceOnSuccess() async throws {
        try harness.installModelMarker()
        harness.transcription.text = "Secret before delete"
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.holdInsertions()
        defer { Task { await harness.inserter.releaseInsertions() } }

        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.dictationState != .inserting {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .inserting)

        state.clearHistory()
        await harness.inserter.setError(.pasteNotRead)
        await harness.inserter.releaseInsertions()
        for _ in 0..<12_000 where state.dictationState != .idle || state.waitingWords == nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(state.history.isEmpty)
        XCTAssertEqual(state.waitingWords?.words, "Secret before delete")
        XCTAssertEqual(state.waitingWords?.isCopied, false)
        XCTAssertTrue(harness.copied.isEmpty, "a deleted take must not auto-copy on first failure")

        // A failed second attempt must not trigger automatic clipboard copying either.
        await harness.inserter.setError(.targetChanged)
        state.performWaitingAction()
        for _ in 0..<12_000 where state.dictationState != .idle || state.waitingWords?.cause != .targetChanged {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.waitingWords?.cause, .targetChanged)
        XCTAssertEqual(state.waitingWords?.isCopied, false)
        XCTAssertTrue(harness.copied.isEmpty, "a failed retry of a deleted take must not auto-copy")

        // Once delivery succeeds, every in-memory reference must be cleared.
        await harness.inserter.setError(nil)
        state.performWaitingAction()
        for _ in 0..<12_000 where state.dictationState != .idle || state.waitingWords != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Secret before delete"])
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)
        XCTAssertNil(state.lastTakeText)
        XCTAssertTrue(state.menuTakes.isEmpty)
        XCTAssertNil(state.lastNotice?.recoverableText)
        XCTAssertTrue(state.history.isEmpty)

        // Paste Last must not deliver the deleted take a second time.
        state.pasteLastTake()
        await settle()
        let insertedAfter = await harness.inserter.insertedTexts
        XCTAssertEqual(insertedAfter, ["Secret before delete"])
    }

    func testDeleteAllPendingPasteCopyClearsPasteLastAndMenu() async throws {
        try harness.installModelMarker()
        harness.transcription.text = "Copied once"
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.holdInsertions()
        defer { Task { await harness.inserter.releaseInsertions() } }

        harness.monitor.onPress?()
        await settle()
        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.dictationState != .inserting {
            try await Task.sleep(for: .milliseconds(5))
        }

        state.clearHistory()
        await harness.inserter.setError(.secureInputActive)
        await harness.inserter.releaseInsertions()
        for _ in 0..<12_000 where state.dictationState != .idle || state.waitingWords == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(harness.copied.isEmpty)

        state.copyWaitingWords()
        XCTAssertEqual(harness.copied, ["Copied once"])
        XCTAssertEqual(state.waitingWords?.isCopied, true)
        XCTAssertNil(state.recoveredText)
        XCTAssertNil(state.lastTakeText)
        XCTAssertTrue(state.menuTakes.isEmpty)
    }

    // MARK: Uncopied fallback when clipboard write fails

    /// What the paste reported is the reason. Protected typing alone decides
    /// nothing: a paste lands while it is on, so the key tries the paste again
    /// unless the paste itself was sent and went unread.
    func testProtectedTypingAloneDoesNotTurnTheKeyIntoACopy() async throws {
        harness.typingProtection = TypingProtection(isOn: true, holder: "Terminal")
        let state = try await takeThatWaitsUncopied(.targetChanged)
        XCTAssertEqual(state.waitingWords?.cause, .targetChanged)
        XCTAssertEqual(state.waitingWords?.action, .paste)

        await harness.inserter.setError(nil)
        await tap()

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"], "the tap pasted, protected or not")
        XCTAssertEqual(harness.copied, [])
        XCTAssertNil(state.waitingWords)
    }

    /// Change the dictation key while words wait, and the block names the
    /// key that works now.
    func testTheBlockNamesTheKeyInUse() async throws {
        let state = try await takeThatCannotLand(.pasteNotRead)
        state.hotkey = .rightOption
        XCTAssertEqual(block.key, .rightOption)
        XCTAssertEqual(block.shown.last, state.waitingWords)
    }

    /// "It did not paste" has several causes, and the journal names the one
    /// this take met. A case name only: never the words, never the message.
    func testAPasteThatDidNotLandIsJournaledByKind() async throws {
        let state = try await takeThatCannotLand(.targetChanged)

        let warnings = state.diagnostics.snapshot().data.split(separator: 10).compactMap { line -> String? in
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  entry["event"] as? String == "dictationWarning" else { return nil }
            return entry["failureReason"] as? String ?? "none"
        }
        XCTAssertEqual(warnings, ["pasteTargetChanged"])
        let journal = String(decoding: state.diagnostics.snapshot().data, as: UTF8.self)
        XCTAssertFalse(journal.contains("Ping"), "the words stay out of the journal")
    }

    // MARK: A tap (uncopied fallback)

    func testATapPastesOnceThereIsAField() async throws {
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        XCTAssertEqual(state.waitingWords?.cause, .noTextField)

        await harness.inserter.setError(nil)
        await tap()

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.outcomes, [.pasted(into: "Notes")])
        let takes = await harness.capture.startCount
        XCTAssertEqual(takes, 1, "the tap opened no microphone")
        XCTAssertEqual(harness.copied, [], "the paste borrows the clipboard and gives it back")
        XCTAssertEqual(state.lastTakeText, "Ping test", "still the last take")
    }

    func testATapCopiesWhileTypingIsProtected() async throws {
        harness.typingProtection = TypingProtection(isOn: true, holder: "Terminal")
        let state = try await takeThatWaitsUncopied(.secureInputActive)

        await tap()

        XCTAssertEqual(harness.copied, ["Ping test"])
        XCTAssertEqual(state.waitingWords?.isCopied, true, "the block says what to press next")
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, [], "a paste of ours could not have landed")
        XCTAssertEqual(block.outcomes, [])
    }

    /// The drawn key answers the real one.
    func testTheKeyCapGoesDownWithTheKey() async throws {
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        await harness.inserter.setError(nil)

        harness.monitor.onPress?()
        await settle(2)
        XCTAssertEqual(block.keyDown, [true])
        harness.monitor.onRelease?()
        await settle()
        XCTAssertEqual(block.keyDown, [true, false])
        XCTAssertNil(state.waitingWords)
    }

    /// The moment typing works again, the same key pastes.
    func testTypingThatWorksAgainTurnsCopyIntoPaste() async throws {
        harness.typingProtection = TypingProtection(isOn: true, holder: "Terminal")
        let state = try await takeThatWaitsUncopied(.secureInputActive)

        harness.typingProtection = .off
        for _ in 0..<12_000 where state.waitingWords?.cause != .typingWorksAgain {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.waitingWords?.cause, .typingWorksAgain)
        XCTAssertEqual(state.waitingWords?.action, .paste)

        await harness.inserter.setError(nil)
        await tap()

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertEqual(harness.copied, [])
        XCTAssertNil(state.waitingWords)
    }

    /// A tap that fails again leaves the words where they are, with the
    /// reason that is true now.
    func testATapThatFailsKeepsTheWordsWithTheNewReason() async throws {
        let state = try await takeThatWaitsUncopied(.accessibilityPermissionDenied)
        XCTAssertEqual(state.waitingWords?.cause, .notPasted)

        harness.copyFailure = TextInsertionError.clipboardWriteFailed
        await harness.inserter.setError(.pasteNotRead)
        await tap()

        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertEqual(state.waitingWords?.cause, .noTextField)
        XCTAssertEqual(block.outcomes, [])
        XCTAssertEqual(state.dictationState, .idle)
    }

    /// The monitor swallows a first tap's release when a second follows. That
    /// second tap is the tap: hands-free never starts while words wait, and
    /// no hold is left running to open a microphone with the key up.
    func testADoubleTapIsATapAndNeverHandsFree() async throws {
        harness.waitingTapLimit = .milliseconds(100)
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        await harness.inserter.setError(nil)

        // Nothing suspends between the press and the second tap, so the hold
        // cannot begin first. The wait is longer than the limit: a hold left
        // running would start a take inside it.
        harness.monitor.onPress?()
        harness.monitor.onDoubleTap?()
        await settle()
        try await Task.sleep(for: .milliseconds(250))

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertFalse(state.isHandsFreeActive)
        let takes = await harness.capture.startCount
        XCTAssertEqual(takes, 1, "no take started")
        XCTAssertEqual(state.dictationState, .idle)
    }

    // MARK: A hold

    /// Holding the key is dictating again. The waiting words are already in
    /// History; the new take is the news.
    func testAHoldStartsANewTake() async throws {
        harness.waitingTapLimit = .milliseconds(50)
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        await harness.inserter.setError(nil)

        let pressedIn = TargetApplication(bundleIdentifier: "test.intended", processIdentifier: 48, localizedName: "Intended")
        harness.inserter.frontmost = pressedIn
        harness.monitor.onPress?()
        harness.inserter.frontmost = TargetApplication(bundleIdentifier: "test.later", processIdentifier: 49, localizedName: "Later")
        for _ in 0..<12_000 where state.waitingWords != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        await settle()

        XCTAssertNil(state.waitingWords)
        let takes = await harness.capture.startCount
        XCTAssertEqual(takes, 2, "the microphone is open")
        XCTAssertEqual(block.outcomes, [], "filed quietly")

        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.dictationState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"], "the new take landed; the old one stayed in History")
        XCTAssertEqual(state.history.count, 2)
        let targets = await harness.inserter.destinations
        XCTAssertEqual(targets.last ?? nil, pressedIn)
    }

    /// A chord over the held key is a shortcut, not a tap and not a take.
    func testAChordOverWaitingWordsDoesNothing() async throws {
        harness.waitingTapLimit = .milliseconds(100)
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        await harness.inserter.setError(nil)

        // Nothing suspends between the press and the chord, so the hold cannot
        // begin first. The wait is longer than the limit: a hold the chord
        // did not end would start a take inside it.
        harness.monitor.onPress?()
        harness.monitor.onAbortShortcut?()
        try await Task.sleep(for: .milliseconds(250))
        await settle()

        XCTAssertNotNil(state.waitingWords, "the words still wait")
        let takes = await harness.capture.startCount
        XCTAssertEqual(takes, 1)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(block.keyDown.last, false)
    }

    /// Copied words have nothing left to press: the key dictates at once.
    func testAfterACopyTheKeyDictatesAgain() async throws {
        harness.typingProtection = TypingProtection(isOn: true, holder: "Terminal")
        let state = try await takeThatWaitsUncopied(.secureInputActive)
        await tap()
        XCTAssertEqual(state.waitingWords?.isCopied, true)

        harness.monitor.onPress?()
        await settle()

        XCTAssertNil(state.waitingWords)
        let takes = await harness.capture.startCount
        XCTAssertEqual(takes, 2, "no half-second wait: the first word is in the start")
        harness.monitor.onRelease?()
        await settle()
    }

    // MARK: Later

    func testLaterKeepsTheWordsOneChordAway() async throws {
        let state = try await takeThatWaitsUncopied(.pasteNotRead)

        block.onWaitingLater?()

        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.outcomes, [.kept(chord: "⌃⌘V")])
        XCTAssertEqual(state.lastTakeText, "Ping test")

        await harness.inserter.setError(nil)
        harness.copyMonitor.onPress?()
        await settle()
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"], "⌃⌘V pastes it")
        XCTAssertEqual(block.outcomes, [.kept(chord: "⌃⌘V")], "a paste that was not waited for lands in silence")
    }

    /// Escape is Later on uncopied waiting words.
    func testEscapeIsLater() async throws {
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        harness.monitor.onEscape?()
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.outcomes, [.kept(chord: "⌃⌘V")])
        XCTAssertNil(state.lastNotice.flatMap { $0.message.contains("cancelled") ? $0 : nil }, "nothing was cancelled")
    }

    /// With the chord cleared, Later does not promise one.
    func testLaterWithoutAChordDoesNotNameOne() async throws {
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        state.lastTakeShortcut = nil
        state.keepWaitingWordsForLater()
        XCTAssertEqual(block.outcomes, [.kept(chord: nil)])
    }

    /// The click on the block's first button is the tap.
    func testClickingTheBlockIsTheTap() async throws {
        let state = try await takeThatWaitsUncopied(.pasteNotRead)
        await harness.inserter.setError(nil)

        block.onWaitingAction?()
        await settle()

        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.outcomes, [.pasted(into: "Notes")])
    }

    // MARK: The chord

    /// ⌃⌘V is always a paste, even after the words were auto-copied.
    func testTheChordPastesEvenOverProtectedWords() async throws {
        harness.typingProtection = TypingProtection(isOn: true, holder: "Terminal")
        let state = try await takeThatCannotLand(.secureInputActive)
        XCTAssertEqual(harness.copied, ["Ping test"])
        await harness.inserter.setError(nil)

        harness.copyMonitor.onPress?()
        for _ in 0..<12_000 where state.waitingWords != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ping test"])
        XCTAssertNil(state.waitingWords)
        XCTAssertEqual(block.outcomes, [.pasted(into: "Notes")])
    }

    // MARK: Leaving

    /// A take that lands is the newest take. Nothing older waits.
    func testANewTakeThatLandsTakesTheBlockAway() async throws {
        harness.waitingTapLimit = .milliseconds(50)
        let state = try await takeThatCannotLand(.pasteNotRead)
        await harness.inserter.setError(nil)
        harness.transcription.text = "Second take"

        harness.monitor.onPress?()
        for _ in 0..<12_000 where state.waitingWords != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        await settle()
        harness.monitor.onRelease?()
        for _ in 0..<12_000 where state.lastDictation == nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.recoveredText)
        XCTAssertEqual(state.lastTakeText, "Second take")
    }

    /// The rare take History could not keep: the block says so, and Later
    /// does not claim the words are in History.
    func testATakeHistoryCouldNotKeepSaysSoOnTheBlock() async throws {
        let support = try AppPaths(root: harness.root).support()
        FileManager.default.createFile(atPath: support.appending(path: "History").path, contents: Data())
        let state = try await takeThatWaitsUncopied(.pasteNotRead)

        XCTAssertEqual(state.waitingWords?.isKeptNowhereElse, true)
        XCTAssertEqual(state.waitingWords?.note, "This dictation couldn’t be saved.")

        state.keepWaitingWordsForLater()
        XCTAssertEqual(block.outcomes, [.kept(inHistory: false, chord: "⌃⌘V")])
        XCTAssertEqual(state.lastTakeText, "Ping test", "one chord away, for as long as the app runs")
    }

    /// Delete all arriving after paste failed while archiveTake waits for a
    /// slow WAV must still publish the failed take's words in the memory-only block.
    func testDeleteAllDuringSlowArchiveWaitStillShowsWaitingBlockInMemoryOnly() async throws {
        try harness.installModelMarker()
        let takesDir = try AppPaths(root: harness.root).takes()
        let slowCapture = SlowArchiveWaitingCapture(
            directory: takesDir,
            samples: [Float](repeating: 0.1, count: 32_000)
        )
        harness.makeCaptureOverride = { _, _, _, _, _ in slowCapture }
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Waiting words.")
        harness.recognizer = recognizer
        await harness.inserter.setError(.pasteNotRead)

        let state = harness.makeState()
        await state.refreshModelState()
        for _ in 0..<12_000 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(state.isEngineReady)

        harness.monitor.onPress?()
        for _ in 0..<12_000 where state.dictationState != .listening {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .listening)

        harness.monitor.onRelease?()
        for _ in 0..<12_000 where !slowCapture.enteredArchive {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(slowCapture.enteredArchive)

        state.clearHistory()
        await slowCapture.resumeArchive()
        for _ in 0..<12_000 where state.dictationState != .idle || state.isClearingHistory {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertTrue(state.history.isEmpty)
        XCTAssertNil(state.lastDictation)
        XCTAssertEqual(state.waitingWords?.words, "Waiting words.")
        XCTAssertEqual(state.waitingWords?.omittedFromHistory, true)
        XCTAssertEqual(state.waitingWords?.isCopied, false)
        XCTAssertTrue(harness.copied.isEmpty)
    }
}

private actor SlowArchiveWaitingCapture: AudioCapturing {
    private let url: URL
    private let rebuiltURL: URL
    private let samples: [Float]
    private let entered = OSAllocatedUnfairLock(initialState: false)
    private var archiveWaiter: CheckedContinuation<Void, Never>?
    private var archiveResumed = false

    nonisolated var enteredArchive: Bool { entered.withLock { $0 } }

    init(directory: URL, samples: [Float]) {
        url = directory.appending(path: "take-slow-archive-\(UUID().uuidString).wav")
        rebuiltURL = directory.appending(path: "memory-recovery-slow-\(UUID().uuidString).wav")
        self.samples = samples
    }

    func startRecording() async throws -> URL { url }
    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
    func abortRecording() async {}

    func waitForArchiveResume() async {
        entered.withLock { $0 = true }
        guard !archiveResumed else { return }
        await withCheckedContinuation { archiveWaiter = $0 }
    }

    func resumeArchive() {
        archiveResumed = true
        archiveWaiter?.resume()
        archiveWaiter = nil
    }

    func freezeRecording() async throws -> CapturedRecording {
        let failed = Task<URL, Error> { throw AudioCaptureError.writeFailed("slow rebuild") }
        let rebuilt = rebuiltURL
        return CapturedRecording(
            url: url,
            duration: Double(samples.count) / 16_000,
            samples: samples,
            readableTask: failed,
            durableTask: failed,
            materializeRecovery: {
                await self.waitForArchiveResume()
                return rebuilt
            }
        )
    }
}

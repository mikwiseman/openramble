import DictationCore
import XCTest

/// Where a take went shapes its text: paragraphs in prose apps, "Send it." as
/// Return in terminals and nowhere else. The two paths that reuse a finished
/// take — "Recognize again" in History and "Insert Last Dictation" — keep to
/// that: the first reproduces what the take produced and presses nothing, the
/// second never hands a terminal a paragraph break.
@MainActor
final class AppStateTakeDestinationTests: XCTestCase {
    private var harness: AppHarness!
    private var recognizer: ReadinessControlledRecognizer!

    private static let mail = TargetApplication(
        bundleIdentifier: "com.apple.mail", processIdentifier: 42, localizedName: "Mail"
    )
    private static let notes = TargetApplication(
        bundleIdentifier: "com.apple.Notes", processIdentifier: 43, localizedName: "Notes"
    )
    private static let terminal = TargetApplication(
        bundleIdentifier: "com.apple.Terminal", processIdentifier: 44, localizedName: "Terminal"
    )
    private static let console = TargetApplication(
        bundleIdentifier: "com.apple.Console", processIdentifier: 45, localizedName: "Console"
    )

    override func setUp() async throws {
        harness = try AppHarness()
        harness.permissions.microphoneGranted = true
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        try harness.installModelMarker()
        recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () async -> Bool,
        timeout: Duration = .seconds(60),
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) {
            if ContinuousClock.now > deadline {
                XCTFail("timed out waiting", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func readyState() async throws -> AppState {
        let state = harness.makeState()
        try await waitUntil { state.isEngineReady }
        return state
    }

    private func heard(_ text: String, words: [ASRResult.Word] = []) -> ASRResult {
        ASRResult(text: text, words: words, audioDuration: 4, processingDuration: 0.05)
    }

    /// One take into `target`. The engine hears `heard` live, and hears it
    /// again when the kept audio is recognized a second time.
    private func dictate(
        _ heard: ASRResult,
        into target: TargetApplication,
        _ state: AppState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        harness.inserter.frontmost = target
        harness.transcription.text = heard.text
        harness.transcription.words = heard.words
        await recognizer.setFileResult(heard)
        let taken = state.history.count
        harness.monitor.onPress?()
        try await waitUntil({ state.dictationState == .listening }, file: file, line: line)
        harness.monitor.onRelease?()
        try await waitUntil(
            { state.history.count > taken && state.dictationState == .idle },
            file: file, line: line
        )
    }

    private func recognizeAgain(
        _ state: AppState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let entry = try XCTUnwrap(state.history.first, file: file, line: line)
        let decodes = await recognizer.fileDecodes
        state.retranscribeHistoryEntry(entry)
        try await waitUntil({ !state.isRetranscribing }, file: file, line: line)
        let decodedAgain = await recognizer.fileDecodes
        XCTAssertEqual(decodedAgain, decodes + 1, "the recording was recognized again", file: file, line: line)
    }

    // MARK: - Recognize again

    func testRecognizeAgainKeepsASpokenParagraphInAProseTake() async throws {
        let state = try await readyState()
        try await dictate(heard("Dear John. New paragraph. Thanks for the notes."), into: Self.mail, state)
        XCTAssertEqual(state.history.first?.text, "Dear John.\n\nThanks for the notes.")

        try await recognizeAgain(state)

        XCTAssertEqual(state.history.first?.text, "Dear John.\n\nThanks for the notes.")
    }

    func testRecognizeAgainKeepsAParagraphMadeByAPause() async throws {
        let state = try await readyState()
        let pause = heard("The tests are green. Next, we ship.", words: [
            .init(text: "The", start: 0.0, end: 0.2), .init(text: "tests", start: 0.2, end: 0.5),
            .init(text: "are", start: 0.5, end: 0.8), .init(text: "green.", start: 0.8, end: 2.96),
            .init(text: "Next,", start: 2.96, end: 3.4), .init(text: "we", start: 3.4, end: 3.6),
            .init(text: "ship.", start: 3.6, end: 4.0),
        ])
        try await dictate(pause, into: Self.mail, state)
        XCTAssertEqual(state.history.first?.text, "The tests are green.\n\nNext, we ship.")

        try await recognizeAgain(state)

        XCTAssertEqual(state.history.first?.text, "The tests are green.\n\nNext, we ship.")
    }

    func testRecognizeAgainLeavesATerminalTakesSendItOffAndPressesNothing() async throws {
        let state = try await readyState()
        try await dictate(heard("Git status. Send it."), into: Self.terminal, state)
        let pressedLive = await harness.inserter.returnPresses
        XCTAssertEqual(pressedLive, 1)
        XCTAssertEqual(state.history.first?.text, "Git status.")

        try await recognizeAgain(state)

        XCTAssertEqual(state.history.first?.text, "Git status.")
        let pressed = await harness.inserter.returnPresses
        XCTAssertEqual(pressed, 1, "recognizing a take again never presses anything")
    }

    // MARK: - Insert Last Dictation

    private func failedProseTake(_ state: AppState) async throws {
        await harness.inserter.setError(.accessibilityPermissionDenied)
        try await dictate(heard("Para one. New paragraph. Para two."), into: Self.mail, state)
        XCTAssertEqual(state.recoveredText, "Para one.\n\nPara two.")
        await harness.inserter.setError(nil)
    }

    func testInsertLastDictationFoldsAProseTakesParagraphsForATerminal() async throws {
        let state = try await readyState()
        try await failedProseTake(state)

        harness.inserter.frontmost = Self.terminal
        state.retryRecoveredText()
        try await waitUntil { state.waitingWords == nil }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Para one. Para two."])
    }

    func testInsertLastDictationKeepsTheParagraphsForAProseApp() async throws {
        let state = try await readyState()
        try await failedProseTake(state)

        harness.inserter.frontmost = Self.notes
        state.retryRecoveredText()
        try await waitUntil { state.waitingWords == nil }

        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Para one.\n\nPara two."])
    }

    // MARK: - Return

    func testSavedTextWinsOverReturnInChatAndTerminal() async throws {
        let state = try await readyState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 46, localizedName: "Claude")
        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        state.appendsTrailingSpace = false
        state.addSnippet(trigger: "Send it", expansion: "Leave unsent")
        state.addSnippet(trigger: "отправь", expansion: "Оставь в черновиках")
        state.addReplacement(spoken: "press enter", written: "the Return key")
        for (target, text, retained) in [
            (chat, "Draft ready. Send it.", "Leave unsent"),
            (chat, "План готов. Отправь.", "Оставь в черновиках"),
            (Self.terminal, "Draft. Press enter.", "the Return key"),
            (Self.terminal, "Замечания. Отправь.", "Оставь в черновиках"),
        ] {
            let path = state.makePipeline(for: target)
            let plain = path.run(text)
            let timed = text.split(separator: " ").enumerated().map { index, word in
                let start = Int64(index) * 200
                return TimedWordSpan(text: String(word), startMs: start, endMs: start + 180)
            }
            for run in [plain, path.run(text, timedWords: timed, scoreSpan: { _, _, _ in nil })] {
                XCTAssertNil(run.output.command, text)
                XCTAssertTrue(run.output.text.localizedCaseInsensitiveContains(retained), text)
                XCTAssertEqual(run.provenance.finalText, run.output.text, text)
            }
            try await dictate(heard(text), into: target, state)
            let inserted = await harness.inserter.insertedTexts
            let pressed = await harness.inserter.returnPresses
            XCTAssertEqual(pressed, 0, text)
            XCTAssertEqual(inserted.last, plain.output.text, text)
            XCTAssertEqual(state.history.first?.text, plain.output.text, text)
        }
    }

    func testEnabledChatRespectsSavedEndingsAfterSpellingAndHyphens() async throws {
        let state = try await readyState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 46, localizedName: "Claude")
        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        state.appendsTrailingSpace = false
        state.addReplacement(spoken: "draft. Send it", written: "hold this")
        state.addReplacement(spoken: "akme", written: "Acme")
        state.addSnippet(trigger: "Acme. Send it", expansion: "Leave in drafts")
        state.addReplacement(spoken: "personal computer", written: "PC")
        state.addReplacement(spoken: "PC. Send it", written: "Keep this private")
        state.addSnippet(trigger: "It's ready. Отправь", expansion: "Keep this private")
        state.addSnippet(trigger: "He wrote \"ready\". Send it", expansion: "Keep this private. Send it.")
        state.addSnippet(trigger: "We should ship it. Send it", expansion: "Leave in drafts")
        state.addSnippet(trigger: "Я не уверен. Отправь", expansion: "Оставь в черновиках")
        state.addSnippet(trigger: "She agreed. Send it", expansion: "Do not send. Send it.")
        let path = state.makePipeline(for: chat)
        let examples: [(String, String?)] = [
            ("Unsent-draft. Send it.", "hold this"), ("Akme. Send it.", "Leave in drafts"),
            ("Personal computer. Send it.", "Keep this private"),
            ("It’s ready. Отправь.", "Keep this private"),
            ("He wrote “ready”. Send it.", "Keep this private. Send it."),
            ("We should, um, ship it. Send it.", "Leave in drafts"),
            ("Я, э, не уверен. Отправь.", "Оставь в черновиках"),
            ("She, um, agreed. Send it.", "Do not send. Send it."),
            ("We should, um, ship it tomorrow. Send it.", nil),
            ("Personal computer is ready. Send it.", nil),
            ("Overdraft. Send it.", nil), ("Akme is ready. Send it.", nil)
        ]
        for (said, kept) in examples {
            let timed = said.split(separator: " ").enumerated().map { index, word in
                let start = Int64(index) * 200
                return TimedWordSpan(text: String(word), startMs: start, endMs: start + 180)
            }
            let draft = path.withoutReturn.run(said).output.text
            let plain = path.run(said)
            for run in [plain, path.run(said, timedWords: timed, scoreSpan: { _, _, _ in nil })] {
                if let kept {
                    XCTAssertTrue(draft.localizedCaseInsensitiveContains(kept), said)
                    XCTAssertNil(run.output.command, said)
                    XCTAssertEqual(run.output.text, draft, said)
                } else {
                    XCTAssertEqual(run.output.command, .pressReturn, said)
                }
                XCTAssertEqual(run.provenance.finalText, run.output.text, said)
            }
            let before = await harness.inserter.returnPresses
            try await dictate(heard(said), into: chat, state)
            let pressed = await harness.inserter.returnPresses
            let inserted = await harness.inserter.insertedTexts
            XCTAssertEqual(pressed - before, kept == nil ? 1 : 0, said)
            XCTAssertEqual(inserted.last, plain.output.text, said)
            XCTAssertEqual(state.history.first?.text, plain.output.text, said)
        }
    }

    func testEnabledChatAndTerminalKeepAnUnfinishedQuotationInTheDraft() async throws {
        let state = try await readyState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 46, localizedName: "Claude")
        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        state.appendsTrailingSpace = false
        for (target, said, sends) in [
            (chat, "She asked, “Send it?”", false),
            (chat, "Quote this. Send it.", false),
            (chat, "Plan ready. Send it?", false),
            (chat, "Quote this: “Plan. Send it.", false),
            (Self.terminal, "Запиши дословно: «План. Отправь.", false),
            (chat, "She wrote “Plan. Um, send it.", false),
            (Self.terminal, "Quote this. Send it.", false),
            (chat, "Она написала «Готово». Отправь.", true),
            (Self.terminal, "It’s ready. Send it.", true)
        ] {
            let path = state.makePipeline(for: target)
            let timed = said.split(separator: " ").enumerated().map { index, word in
                let start = Int64(index) * 200
                return TimedWordSpan(text: String(word), startMs: start, endMs: start + 180)
            }
            let plain = path.run(said)
            let draft = path.withoutReturn.run(said).output.text
            for run in [plain, path.run(said, timedWords: timed, scoreSpan: { _, _, _ in nil })] {
                XCTAssertEqual(run.output.command, sends ? .pressReturn : nil, said)
                if !sends { XCTAssertEqual(run.output.text, draft, said) }
                XCTAssertEqual(run.provenance.finalText, run.output.text, said)
            }
            let before = await harness.inserter.returnPresses
            try await dictate(heard(said), into: target, state)
            let pressed = await harness.inserter.returnPresses
            let inserted = await harness.inserter.insertedTexts
            XCTAssertEqual(pressed - before, sends ? 1 : 0, said)
            XCTAssertEqual(inserted.last, plain.output.text, said)
            XCTAssertEqual(state.history.first?.text, plain.output.text, said)
        }
    }

    func testAnEnabledChatKeepsTheWordsAndFormattingAfterASpeakerCut() async throws {
        let state = try await readyState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 46, localizedName: "Claude")
        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        state.appendsTrailingSpace = true
        state.addReplacement(spoken: "acme", written: "Acme")
        let controller = try XCTUnwrap(state.controller)
        controller.filterVoiceLockWords = { words, _ in
            XCTAssertEqual(words.map(\.text), ["Ask", "acme.", "Send", "it", "now?"])
            return .keepSubset(keptIndices: [0, 1, 2, 3])
        }
        let take = heard("Ask acme. Send it now?", words: [
            .init(text: "Ask", start: 0.0, end: 0.3), .init(text: "acme.", start: 0.3, end: 0.7),
            .init(text: "Send", start: 0.8, end: 1.2), .init(text: "it", start: 1.2, end: 1.4),
            .init(text: "now?", start: 1.4, end: 1.8),
        ])
        try await dictate(take, into: chat, state)
        let inserted = await harness.inserter.insertedTexts
        let pressed = await harness.inserter.returnPresses
        XCTAssertEqual(inserted, ["Ask Acme. Send it "])
        XCTAssertEqual(pressed, 0)
    }

    func testAnEnabledChatKeepsARetractedCommandInTheDraft() async throws {
        let state = try await readyState()
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 46, localizedName: "Claude")
        state.setSendItEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        state.appendsTrailingSpace = false
        try await dictate(heard("Fix the failing test. Send it. Stop, scratch that."), into: chat, state)
        let inserted = await harness.inserter.insertedTexts
        let pressed = await harness.inserter.returnPresses
        // The default chat tone omits the last full stop, even in a withdrawn command.
        XCTAssertEqual(inserted, ["Fix the failing test. Send it"])
        XCTAssertEqual(pressed, 0)
    }

    /// Apple's Console is named like a terminal and is a log viewer.
    func testAnAppNamedLikeATerminalGetsNoReturn() async throws {
        let state = try await readyState()
        try await dictate(heard("Kernel errors only. Send it."), into: Self.console, state)

        let inserted = await harness.inserter.insertedTexts
        let pressed = await harness.inserter.returnPresses
        XCTAssertEqual(inserted, ["Kernel errors only. Send it."])
        XCTAssertEqual(pressed, 0)
    }
}

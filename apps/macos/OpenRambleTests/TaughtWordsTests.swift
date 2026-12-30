import DictationCore
import XCTest

/// The words a person taught the dictionary reach the recognizers, which lean
/// toward those spellings while they decode.
@MainActor
final class TaughtWordsTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func wait(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        until done: () async -> Bool
    ) async throws {
        for _ in 0..<12_000 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("never happened: \(what)", file: file, line: line)
    }

    func testOnlyTaughtWordsThatMayBoostReachTheDecoderOnce() {
        let terms = AppState.vocabularyTerms(from: [
            DictionaryReplacement(spoken: "кубернетис", written: "Kubernetes"),
            DictionaryReplacement(spoken: "кубер", written: "Kubernetes"),
            DictionaryReplacement(spoken: "коммит", written: "commit", noAcousticBoost: true),
            DictionaryReplacement(spoken: "опен рэмбл", written: "OpenRamble"),
        ])
        XCTAssertEqual(terms, ["Kubernetes", "OpenRamble"])
    }

    func testANewWordReachesTheRecognizersAndARemovedOneLeaves() async throws {
        let state = harness.makeState()
        try await wait("the launch list") { await !self.harness.importEngine.vocabularies.isEmpty }
        let atLaunch = await harness.importEngine.vocabularies.last
        XCTAssertEqual(atLaunch, [], "nobody has taught a word yet")

        state.addReplacement(spoken: "open ramble", written: "OpenRamble")
        try await wait("the taught word") { await self.harness.importEngine.vocabularies.last == ["OpenRamble"] }

        state.removeReplacements(at: IndexSet(integer: 0))
        try await wait("the word gone") { await self.harness.importEngine.vocabularies.last == [] }
    }

    func testWordsTaughtBeforeThisLaunchAreHandedOverAtLaunch() async throws {
        let first = harness.makeState()
        first.addReplacement(spoken: "tori", written: "Tauri")
        XCTAssertEqual(first.replacements.map(\.written), ["Tauri"])

        _ = harness.makeState()
        try await wait("the stored word") { await self.harness.importEngine.vocabularies.contains(["Tauri"]) }
    }

    /// A dictionary as it lies in the settings, with the rule that once turned every
    /// "I" into "AI". A take goes the whole way: the rule stays, and works only where
    /// "I" can't be the word.
    func testALearnedRuleForAnOrdinaryWordWorksOnlyWhereItFits() async throws {
        try harness.installModelMarker()
        harness.defaults.set(Data("""
        {"version":1,"items":[{"id":"\(UUID().uuidString)","spoken":"I","written":"AI","inflects":true}]}
        """.utf8), forKey: "replacements")
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertEqual(state.replacements.map(\.written), ["AI"])
        for (said, written) in [
            ("I think I should ask an I model", "I think I should ask an AI model"),
            ("Yes, I am sure I can. Do I need it?", "Yes, I am sure I can. Do I need it?"),
        ] {
            harness.transcription.text = said
            let before = await harness.inserter.insertedTexts.count
            harness.monitor.onPress?()
            try await wait("listening") { state.dictationState == .listening }
            harness.monitor.onRelease?()
            try await wait("the text") { await self.harness.inserter.insertedTexts.count > before && state.dictationState == .idle }
            let inserted = await harness.inserter.insertedTexts.last
            XCTAssertEqual(inserted?.trimmingCharacters(in: CharacterSet(charactersIn: " .")), written.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }
    }

    /// Copy a message, answer by voice: the recognizer listens for its names during that one dictation, and files hear
    /// nothing of them. Not before the first dictation, when macOS may ask about the clipboard.
    func testTheRecognizerListensForTheNamesOfACopiedMessageOnlyInTheAnswer() async throws {
        try harness.installModelMarker()
        let recognizer = ScriptedImportRecognizer()
        harness.recognizer = recognizer
        harness.transcription.text = "I asked them this morning"
        harness.copiedText.copy("Could you ask Xiomara Quintero to look at it?")
        let state = harness.makeState()
        state.addReplacement(spoken: "open ramble", written: "OpenRamble")
        await state.refreshModelState()
        try await wait("the recognizer") { state.isEngineReady }

        for (heard, isRead) in [(["OpenRamble"], false), (["OpenRamble", "Quintero"], true)] {
            let before = await harness.inserter.insertedTexts.count
            harness.monitor.onPress?()
            try await wait("listening") { state.dictationState == .listening }
            try await wait("the list") { await recognizer.vocabularies.last == heard }
            harness.monitor.onRelease?()
            try await wait("the text") { await self.harness.inserter.insertedTexts.count > before && state.dictationState == .idle }
            XCTAssertEqual(harness.copiedText.reads > 0, isRead)
        }

        try await wait("the name gone") { await recognizer.vocabularies.last == ["OpenRamble"] }
        let forFiles = await harness.importEngine.vocabularies
        XCTAssertFalse(forFiles.contains { $0.contains("Quintero") })
    }

    /// Nobody is asked for their languages: the keyboards say them, and a
    /// keyboard added later says one more. A file can hold anybody's voice, so
    /// the recognizer for files hears nothing about them.
    func testTheKeyboardsSayWhichLanguagesDictationExpects() async throws {
        let recognizer = ScriptedImportRecognizer()
        harness.recognizer = recognizer
        harness.keyboardLanguages = KeyboardLanguages(current: "en", enabled: ["en", "ru"], preferred: ["en-GB"])
        let state = harness.makeState()
        try await wait("the languages at launch") { await recognizer.languages == ["en", "ru"] }

        harness.keyboardLanguages.enabled.append("uk")
        harness.keyboardNotifications.post(name: KeyboardLanguages.changes[1], object: nil)
        try await wait("the new keyboard") { await recognizer.languages == ["en", "ru", "uk"] }

        let forFiles = await harness.importEngine.languages
        XCTAssertNil(forFiles)
        withExtendedLifetime(state) {}
    }
}

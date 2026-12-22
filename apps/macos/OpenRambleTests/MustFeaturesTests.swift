import AppKit
import DictationCore
import SwiftUI
import XCTest

@MainActor
final class MustFeaturesTests: XCTestCase {
    /// Every app gets its style by itself. Of what an earlier version stored
    /// about single apps only "Literal" still counts: that was a wish for no
    /// changes at all.
    func testEachAppGetsItsStyleWithoutASetting() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.defaults.set(["com.apple.mail": "casual", "com.apple.Notes": "literal"], forKey: "appToneOverrides")
        harness.defaults.set("prose", forKey: "defaultToneProfile")
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()

        func written(_ bundleID: String, _ words: String) async throws -> String {
            harness.inserter.frontmost = TargetApplication(bundleIdentifier: bundleID, processIdentifier: 7, localizedName: "App")
            harness.transcription.text = words
            harness.monitor.onPress?()
            for _ in 0..<30 { await Task.yield() }
            harness.monitor.onRelease?()
            for _ in 0..<400 where state.dictationState != .idle { try await Task.sleep(for: .milliseconds(5)) }
            let last = await harness.inserter.insertedTexts.last
            return try XCTUnwrap(last)
        }
        let chat = try await written("ru.keepcoder.Telegram", "Sounds good.")
        XCTAssertEqual(chat, "Sounds good")
        let mail = try await written("com.apple.mail", "Sounds good.")
        XCTAssertEqual(mail, "Sounds good.")
        let notes = try await written("com.apple.Notes", "so um the the plan is ready")
        XCTAssertEqual(notes, "so um the the plan is ready")
        let terminal = try await written("com.apple.Terminal", "Run git push force with lease dash dash dry run.")
        XCTAssertTrue(terminal.contains("--force-with-lease"), "got: \(terminal)")
        XCTAssertTrue(terminal.contains("--dry-run"), "got: \(terminal)")
        XCTAssertNotNil(harness.defaults.dictionary(forKey: "appToneOverrides"), "nothing a person chose is deleted")
    }

    func testHistoryEntryDecodesLegacyWithoutWordsAndPersistsWordTimestamps() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openramble-wordfix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DictationHistoryStore(directory: dir)
        let words = [
            WordTimestamp(text: "hello", start: 0.0, end: 0.3),
            WordTimestamp(text: "rambel", start: 0.4, end: 0.8),
        ]
        let saved = try store.record(
            text: "hello rambel",
            audio: nil,
            limit: 10,
            words: words
        )
        XCTAssertEqual(saved.first?.words, words)

        let entry = try XCTUnwrap(saved.first)
        let updated = try store.replaceText("hello OpenRamble", for: entry)
        XCTAssertEqual(updated.first?.text, "hello OpenRamble")
        XCTAssertEqual(updated.first?.words, words, "rewriting text keeps stored word timings")

        // Legacy JSON missing `words` still decodes cleanly.
        let legacyJSON = """
        [{"id":"11111111-1111-1111-1111-111111111111","date":800000000,"text":"legacy take","isKept":false}]
        """
        let decoded = try JSONDecoder().decode([HistoryEntry].self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.first?.text, "legacy take")
        XCTAssertNil(decoded.first?.words)
    }

    func testFixWordInHistoryAndRecordingTeachesDictionaryAndRewrites() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()

        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        let entries = try store.record(text: "Try rambel and RAMBEL.", audio: nil, limit: 10)
        let entry = try XCTUnwrap(entries.first)
        state.fixWordInHistory(entry: entry, WordCorrection(
            wordIndex: 1, spoken: "rambel", written: "OpenRamble", replaceAll: true, always: true
        ))
        XCTAssertTrue(state.replacements.contains { $0.spoken == "rambel" && $0.written == "OpenRamble" })
        XCTAssertEqual(store.load().first?.text, "Try OpenRamble and OpenRamble.")

        let meetingStore = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        let recordingID = UUID()
        let meta = MeetingRecordingMetadata(
            id: recordingID,
            startedAt: Date(),
            systemAudio: SystemAudioSummary(wasRequested: false)
        )
        let utterance = MeetingUtterance(
            id: UUID(),
            channel: .microphone,
            start: 1.0,
            end: 3.0,
            text: "Use rambel here."
        )
        try meetingStore.write(meta)
        try meetingStore.write(MeetingTranscript(utterances: [utterance]), for: recordingID)
        state.loadTranscript(recordingID)
        state.fixWordInRecording(recordingID: recordingID, utteranceID: utterance.id, WordCorrection(
            wordIndex: 1, spoken: "rambel", written: "OpenRamble", replaceAll: false, always: true
        ))
        XCTAssertEqual(state.transcript(for: recordingID).first?.text, "Use OpenRamble here.")
    }

    /// Putting one word right in one take taught the dictionary the pair, and
    /// every "their" dictated from then on came out as "there".
    func testAFixStaysInItsTakeUnlessThePersonSaysAlways() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let historyDir = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: historyDir)
        let entry = try XCTUnwrap(try store.record(text: "Leave it their. It is their house.", audio: nil, limit: 0).first)
        state.fixWordInHistory(entry: entry, WordCorrection(
            wordIndex: 2, spoken: "their", written: "there", replaceAll: false, always: false
        ))
        XCTAssertEqual(store.load().first?.text, "Leave it there. It is their house.")
        XCTAssertTrue(state.replacements.isEmpty)
    }

    func testAnOrdinaryWordIsToldFromAMishearing() async throws {
        let languages = OrdinaryWord.languages(of: "Leave it over there by the door, please.", or: ["en"])
        XCTAssertTrue(languages.contains("en"))
        XCTAssertTrue(OrdinaryWord.isOne("their", in: languages))
        // The Mac's spelling service starts when it is first asked, and on a
        // busy Mac it lets a word pass until it is there.
        for _ in 0..<100 where OrdinaryWord.isOne("githab", in: languages) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(OrdinaryWord.isOne("githab", in: languages))
        XCTAssertTrue(OrdinaryWord.isOne("githab", in: []), "with no dictionary to ask, nothing becomes a rule")
    }

    func testWordFixVisualSnapshotsRenderCleanly() throws {
        guard let outDir = ProcessInfo.processInfo.environment["OPENRAMBLE_RENDER_MUST_SHOTS"] else { return }
        let dir = URL(fileURLWithPath: outDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let clickable = ClickableWordText(
            text: "Ship OpenRamble's new Bauspiel tone profiles today without adding a single network call.",
            role: Bauspiel.Typography.wordsLarge,
            hasAudio: true,
            onPlaySlice: { _ in },
            onCommit: { _ in }
        )
        .padding(32)
        .frame(width: 680, alignment: .leading)
        .background(Bauspiel.Palette.page)

        try renderSnapshot(clickable, width: 680, height: 220, to: dir.appending(path: "mac-word-fix.png"))

        for (name, heard, written, ordinary) in [
            ("term", "githab", "GitHub", false), ("ordinary", "their", "there", true),
        ] {
            let form = WordFixForm(
                spoken: heard, written: written, occurrenceCount: 3, heardIsOrdinary: ordinary,
                onReplay: {}, onCancel: {}, onSave: { _, _, _ in }
            ).background(Bauspiel.Palette.page)
            try renderSnapshot(form, width: 268, height: 220, to: dir.appending(path: "mac-word-fix-\(name).png"))
        }

        let cliView = CommandLineToolSettings()
            .padding(24)
            .frame(width: 680)
            .background(Color(nsColor: .windowBackgroundColor))
        let cliSize = NSHostingView(rootView: cliView).fittingSize
        try renderSnapshot(cliView, width: 680, height: max(cliSize.height, 180), to: dir.appending(path: "mac-cli-settings.png"))

        let aiView = AIWorkflowSettings(
            snapshot: AIWorkflowBridge.BridgeSnapshot(
                detectedApps: [.antigravity, .claude, .codex],
                connectedApps: [.antigravity, .claude, .codex],
                isCLILinked: true,
                autoPublishEnabled: false,
                isPluginBundled: true
            ),
            refreshOnAppear: false
        )
        .padding(24)
        .frame(width: 680)
        .background(Color(nsColor: .windowBackgroundColor))
        let aiSize = NSHostingView(rootView: aiView).fittingSize
        try renderSnapshot(aiView, width: 680, height: max(aiSize.height, 260), to: dir.appending(path: "mac-ai-settings.png"))

        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let settingsView = SettingsView(state: state)
            .frame(width: 720, height: 1120)
        try renderSnapshot(settingsView, width: 720, height: 1120, to: dir.appending(path: "mac-tone-settings.png"))
    }

    private func renderSnapshot<V: View>(_ view: V, width: CGFloat, height: CGFloat, to url: URL) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: url)
            }
        }
    }
}
